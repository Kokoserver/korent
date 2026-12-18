//! Pure-Zig MySQL / MariaDB wire-protocol v10 driver (`MysqlDriver`) implementing
//! Korent's unified `Database` interface (`Dialect.mysql`) with connection pooling and TLS.
//!
//! Supports Handshake v10, `SSLRequest` TLS upgrade (`std.crypto.tls.Client`),
//! `mysql_native_password` & `caching_sha2_password` authentication, `COM_QUERY`
//! with safe client-side parameter escaping, result-set decoding, and pooled transactions.
//!
//! Assumptions & invariants:
//! - Maintains a thread-safe connection pool up to `cfg.pool_size` connections (`>= 1`).
//!   One connection is established eagerly on `connect()` to fail fast; additional
//!   connections are opened lazily under concurrent load.
//! - Broken connections are discarded on I/O errors so the next checkout reconnects cleanly.
//! - Parameter interpolation (`formatMysqlQuery`) escapes `'`, `\`, `\0`, `\n`, `\r`, and
//!   `\x1a` inside string literals and encodes blobs/UUIDs as hex literals (`X'...'`).

const std = @import("std");
const db_iface = @import("database.zig");
const encoding = @import("../core/encoding.zig");
const DatabaseConfig = @import("../core/config.zig").DatabaseConfig;

pub const Database = db_iface.Database;
pub const Dialect = db_iface.Dialect;
pub const Value = db_iface.Value;
pub const Row = db_iface.Row;

const TlsClient = std.crypto.tls.Client;
const tls_buf_len = TlsClient.min_buffer_len;

const CLIENT_LONG_PASSWORD: u32 = 0x00000001;
const CLIENT_LONG_FLAG: u32 = 0x00000004;
const CLIENT_CONNECT_WITH_DB: u32 = 0x00000008;
const CLIENT_PROTOCOL_41: u32 = 0x00000200;
const CLIENT_SSL: u32 = 0x00000800;
const CLIENT_TRANSACTIONS: u32 = 0x00002000;
const CLIENT_SECURE_CONNECTION: u32 = 0x00008000;
const CLIENT_PLUGIN_AUTH: u32 = 0x00080000;

const COM_QUIT: u8 = 0x01;
const COM_QUERY: u8 = 0x03;

const MYSQL_TYPE_TINY: u8 = 0x01;
const MYSQL_TYPE_SHORT: u8 = 0x02;
const MYSQL_TYPE_LONG: u8 = 0x03;
const MYSQL_TYPE_FLOAT: u8 = 0x04;
const MYSQL_TYPE_DOUBLE: u8 = 0x05;
const MYSQL_TYPE_LONGLONG: u8 = 0x08;
const MYSQL_TYPE_INT24: u8 = 0x09;
const MYSQL_TYPE_TINY_BLOB: u8 = 0xf9;
const MYSQL_TYPE_MEDIUM_BLOB: u8 = 0xfa;
const MYSQL_TYPE_LONG_BLOB: u8 = 0xfb;
const MYSQL_TYPE_BLOB: u8 = 0xfc;

const max_packet_bytes: usize = 16 * 1024 * 1024;

pub const Error = error{
    MysqlProtocolError,
    MysqlAuthFailed,
    MysqlServerError,
    MysqlPacketTooLarge,
    MysqlDisconnected,
    MysqlTlsUnsupported,
};

/// Computes the 20-byte `mysql_native_password` SHA-1 authentication response:
/// `SHA1(password) XOR SHA1(scramble || SHA1(SHA1(password)))`.
pub fn mysqlNativePasswordAuth(password: []const u8, scramble: []const u8) [20]u8 {
    const Sha1 = std.crypto.hash.Sha1;
    var stage1: [20]u8 = undefined;
    Sha1.hash(password, &stage1, .{});

    var stage2: [20]u8 = undefined;
    Sha1.hash(&stage1, &stage2, .{});

    var h = Sha1.init(.{});
    h.update(scramble);
    h.update(&stage2);
    var stage3: [20]u8 = undefined;
    h.final(&stage3);

    var out: [20]u8 = undefined;
    for (0..20) |i| {
        out[i] = stage1[i] ^ stage3[i];
    }
    return out;
}

/// Computes the 32-byte `caching_sha2_password` SHA-256 authentication response:
/// `SHA256(password) XOR SHA256(SHA256(SHA256(password)) || scramble)`.
pub fn cachingSha2PasswordAuth(password: []const u8, scramble: []const u8) [32]u8 {
    const Sha256 = std.crypto.hash.sha2.Sha256;
    var stage1: [32]u8 = undefined;
    Sha256.hash(password, &stage1, .{});

    var stage2: [32]u8 = undefined;
    Sha256.hash(&stage1, &stage2, .{});

    var h = Sha256.init(.{});
    h.update(&stage2);
    h.update(scramble);
    var stage3: [32]u8 = undefined;
    h.final(&stage3);

    var out: [32]u8 = undefined;
    for (0..32) |i| {
        out[i] = stage1[i] ^ stage3[i];
    }
    return out;
}

/// Safely interpolates `?` placeholders in `sql` with escaped MySQL literals from `params`.
pub fn formatMysqlQuery(allocator: std.mem.Allocator, sql: []const u8, params: []const Value) ![]u8 {
    if (params.len == 0) return allocator.dupe(u8, sql);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, sql.len + params.len * 16);

    var param_idx: usize = 0;
    var in_quote = false;
    var i: usize = 0;
    while (i < sql.len) : (i += 1) {
        const c = sql[i];
        if (c == '\'' and (i == 0 or sql[i - 1] != '\\')) {
            in_quote = !in_quote;
            try out.append(allocator, c);
            continue;
        }
        if (!in_quote and c == '?' and param_idx < params.len) {
            try appendMysqlValue(allocator, &out, params[param_idx]);
            param_idx += 1;
        } else {
            try out.append(allocator, c);
        }
    }
    return out.toOwnedSlice(allocator);
}

fn appendMysqlValue(allocator: std.mem.Allocator, out: *std.ArrayList(u8), val: Value) !void {
    switch (val) {
        .null => try out.appendSlice(allocator, "NULL"),
        .bool => |b| try out.append(allocator, if (b) '1' else '0'),
        .int => |n| {
            var buf: [24]u8 = undefined;
            const s = std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable;
            try out.appendSlice(allocator, s);
        },
        .float => |f| {
            var buf: [64]u8 = undefined;
            const s = std.fmt.bufPrint(&buf, "{d}", .{f}) catch unreachable;
            try out.appendSlice(allocator, s);
        },
        .text => |s| {
            try out.append(allocator, '\'');
            for (s) |ch| {
                switch (ch) {
                    '\'' => try out.appendSlice(allocator, "\\'"),
                    '\\' => try out.appendSlice(allocator, "\\\\"),
                    0 => try out.appendSlice(allocator, "\\0"),
                    '\n' => try out.appendSlice(allocator, "\\n"),
                    '\r' => try out.appendSlice(allocator, "\\r"),
                    0x1a => try out.appendSlice(allocator, "\\Z"),
                    else => try out.append(allocator, ch),
                }
            }
            try out.append(allocator, '\'');
        },
        .blob => |b| {
            try out.appendSlice(allocator, "X'");
            for (b) |byte| {
                const pair = encoding.hex_pairs_lower[byte];
                try out.appendSlice(allocator, &pair);
            }
            try out.append(allocator, '\'');
        },
        .uuid => |u| {
            try out.appendSlice(allocator, "X'");
            for (u) |byte| {
                const pair = encoding.hex_pairs_lower[byte];
                try out.appendSlice(allocator, &pair);
            }
            try out.append(allocator, '\'');
        },
    }
}

const LenEncInt = struct { value: u64, next_pos: usize };

fn readLenEncInt(buf: []const u8, pos: usize) !LenEncInt {
    if (pos >= buf.len) return error.MysqlProtocolError;
    const first = buf[pos];
    if (first < 0xfb) return .{ .value = first, .next_pos = pos + 1 };
    if (first == 0xfc) {
        if (pos + 3 > buf.len) return error.MysqlProtocolError;
        return .{ .value = std.mem.readInt(u16, buf[pos + 1 ..][0..2], .little), .next_pos = pos + 3 };
    }
    if (first == 0xfd) {
        if (pos + 4 > buf.len) return error.MysqlProtocolError;
        const v: u64 = @as(u64, buf[pos + 1]) | (@as(u64, buf[pos + 2]) << 8) | (@as(u64, buf[pos + 3]) << 16);
        return .{ .value = v, .next_pos = pos + 4 };
    }
    if (first == 0xfe) {
        if (pos + 9 > buf.len) return error.MysqlProtocolError;
        return .{ .value = std.mem.readInt(u64, buf[pos + 1 ..][0..8], .little), .next_pos = pos + 9 };
    }
    return error.MysqlProtocolError;
}

const Packet = struct {
    seq_id: u8,
    payload: []u8,
};

const TlsState = struct {
    roots: std.crypto.Certificate.Bundle = .empty,
    lock: std.Io.RwLock = .init,
    buffers: []u8,
    client: TlsClient = undefined,

    fn deinit(self: *TlsState, allocator: std.mem.Allocator) void {
        self.client.end() catch {};
        self.roots.deinit(allocator);
        allocator.free(self.buffers);
        allocator.destroy(self);
    }
};

/// A single MySQL/MariaDB wire-protocol connection (optionally upgraded to TLS).
const MysqlConn = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    stream: ?std.Io.net.Stream,
    read_buf: [4096]u8 = undefined,
    write_buf: [4096]u8 = undefined,
    stream_reader: ?std.Io.net.Stream.Reader = null,
    stream_writer: ?std.Io.net.Stream.Writer = null,
    tls: ?*TlsState = null,
    in_tx: bool = false,
    healthy: bool = true,

    fn open(io: std.Io, allocator: std.mem.Allocator, cfg: DatabaseConfig) !*MysqlConn {
        const stream = if (std.Io.net.IpAddress.parse(cfg.host, cfg.port)) |addr|
            try addr.connect(io, .{ .mode = .stream })
        else |_| blk: {
            const host = try std.Io.net.HostName.init(cfg.host);
            break :blk try host.connect(io, cfg.port, .{ .mode = .stream });
        };

        const self = try allocator.create(MysqlConn);
        self.* = .{
            .io = io,
            .allocator = allocator,
            .stream = stream,
        };
        self.stream_reader = self.stream.?.reader(io, &self.read_buf);
        self.stream_writer = self.stream.?.writer(io, &self.write_buf);
        errdefer self.close();

        try self.handshake(cfg);
        return self;
    }

    fn close(self: *MysqlConn) void {
        if (self.stream) |*s| {
            if (self.healthy) {
                self.writePacket(&.{COM_QUIT}, 0) catch {};
            }
            if (self.tls) |tls_state| {
                tls_state.deinit(self.allocator);
                if (self.stream_writer) |*sw| sw.interface.flush() catch {};
                self.tls = null;
            }
            self.stream_reader = null;
            self.stream_writer = null;
            s.close(self.io);
            self.stream = null;
        }
        self.allocator.destroy(self);
    }

    fn activeReader(self: *MysqlConn) !*std.Io.Reader {
        if (self.tls) |tls_state| return &tls_state.client.reader;
        const sr = &(self.stream_reader orelse return error.MysqlDisconnected);
        return &sr.interface;
    }

    fn activeWriter(self: *MysqlConn) !*std.Io.Writer {
        if (self.tls) |tls_state| return &tls_state.client.writer;
        const sw = &(self.stream_writer orelse return error.MysqlDisconnected);
        return &sw.interface;
    }

    fn flushWriters(self: *MysqlConn) !void {
        if (self.tls) |tls_state| {
            try tls_state.client.writer.flush();
        }
        if (self.stream_writer) |*sw| {
            try sw.interface.flush();
        }
    }

    fn readPacket(self: *MysqlConn, allocator: std.mem.Allocator) !Packet {
        const reader = try self.activeReader();

        var hdr: [4]u8 = undefined;
        reader.readSliceAll(&hdr) catch |err| {
            self.healthy = false;
            return err;
        };
        const len: usize = @as(usize, hdr[0]) | (@as(usize, hdr[1]) << 8) | (@as(usize, hdr[2]) << 16);
        const seq_id = hdr[3];
        if (len > max_packet_bytes) {
            self.healthy = false;
            return error.MysqlPacketTooLarge;
        }

        const payload = try allocator.alloc(u8, len);
        errdefer allocator.free(payload);
        if (len > 0) {
            reader.readSliceAll(payload) catch |err| {
                self.healthy = false;
                return err;
            };
        }
        return .{ .seq_id = seq_id, .payload = payload };
    }

    fn writePacket(self: *MysqlConn, payload: []const u8, seq_id: u8) !void {
        const writer = try self.activeWriter();

        const len: u32 = @intCast(payload.len);
        const hdr = [4]u8{
            @truncate(len),
            @truncate(len >> 8),
            @truncate(len >> 16),
            seq_id,
        };
        writer.writeAll(&hdr) catch |err| {
            self.healthy = false;
            return err;
        };
        writer.writeAll(payload) catch |err| {
            self.healthy = false;
            return err;
        };
        self.flushWriters() catch |err| {
            self.healthy = false;
            return err;
        };
    }

    fn upgradeToTls(self: *MysqlConn, host: []const u8) !void {
        const tls_state = try self.allocator.create(TlsState);
        errdefer self.allocator.destroy(tls_state);

        const buffers = try self.allocator.alloc(u8, tls_buf_len * 2);
        errdefer self.allocator.free(buffers);

        tls_state.* = .{
            .buffers = buffers,
        };
        errdefer tls_state.roots.deinit(self.allocator);

        const now = std.Io.Clock.real.now(self.io);
        try tls_state.roots.rescan(self.allocator, self.io, now);

        var entropy: [TlsClient.Options.entropy_len]u8 = undefined;
        self.io.random(&entropy);

        const sr = &(self.stream_reader orelse return error.MysqlDisconnected);
        const sw = &(self.stream_writer orelse return error.MysqlDisconnected);

        tls_state.client = try TlsClient.init(&sr.interface, &sw.interface, .{
            .host = .{ .explicit = host },
            .ca = .{ .bundle = .{
                .gpa = self.allocator,
                .io = self.io,
                .lock = &tls_state.lock,
                .bundle = &tls_state.roots,
            } },
            .entropy = &entropy,
            .realtime_now = now,
            .read_buffer = buffers[0..tls_buf_len],
            .write_buffer = buffers[tls_buf_len..],
        });
        self.tls = tls_state;
    }

    fn handshake(self: *MysqlConn, cfg: DatabaseConfig) !void {
        const init_pkt = try self.readPacket(self.allocator);
        defer self.allocator.free(init_pkt.payload);
        const p = init_pkt.payload;
        if (p.len < 20 or p[0] != 10) return error.MysqlProtocolError;

        // Skip NUL-terminated server version string
        const ver_end = std.mem.indexOfScalarPos(u8, p, 1, 0) orelse return error.MysqlProtocolError;
        var pos = ver_end + 1;
        if (pos + 4 + 8 + 1 + 2 + 1 + 2 + 2 + 1 + 10 > p.len) return error.MysqlProtocolError;

        pos += 4; // connection_id
        var scramble: [20]u8 = @splat(0);
        @memcpy(scramble[0..8], p[pos .. pos + 8]);
        pos += 8 + 1; // auth-plugin-data-part-1 + filler

        const caps_lo: u32 = std.mem.readInt(u16, p[pos .. pos + 2][0..2], .little);
        pos += 2 + 1 + 2; // caps_lo + charset + status
        const caps_hi: u32 = std.mem.readInt(u16, p[pos .. pos + 2][0..2], .little);
        const server_caps: u32 = caps_lo | (caps_hi << 16);
        pos += 2 + 1 + 10; // caps_hi + auth_len + reserved

        const rem: usize = if (p.len > pos) p.len - pos else 0;
        const part2_len: usize = if (rem > 12) 12 else rem;
        @memcpy(scramble[8 .. 8 + part2_len], p[pos .. pos + part2_len]);

        // Detect server's advertised auth plugin if present after scramble part 2
        var use_sha2 = false;
        if (pos + 13 < p.len) {
            const plugin_slice = p[pos + 13 ..];
            if (std.mem.startsWith(u8, plugin_slice, "caching_sha2_password")) {
                use_sha2 = true;
            }
        }

        var caps: u32 = CLIENT_LONG_PASSWORD | CLIENT_LONG_FLAG | CLIENT_PROTOCOL_41 |
            CLIENT_TRANSACTIONS | CLIENT_SECURE_CONNECTION | CLIENT_PLUGIN_AUTH;
        if (cfg.database.len > 0) caps |= CLIENT_CONNECT_WITH_DB;

        var next_seq = init_pkt.seq_id +% 1;

        // Optional TLS upgrade via MySQL SSLRequest packet
        if (cfg.tls) {
            if ((server_caps & CLIENT_SSL) == 0) return error.MysqlTlsUnsupported;
            caps |= CLIENT_SSL;
            var ssl_req: [32]u8 = @splat(0);
            std.mem.writeInt(u32, ssl_req[0..4], caps, .little);
            std.mem.writeInt(u32, ssl_req[4..8], @intCast(max_packet_bytes), .little);
            ssl_req[8] = 45; // utf8mb4_general_ci
            try self.writePacket(&ssl_req, next_seq);
            next_seq +%= 1;
            try self.upgradeToTls(cfg.host);
        }

        // Build HandshakeResponse41
        var resp: std.ArrayList(u8) = .empty;
        defer resp.deinit(self.allocator);

        var fixed_hdr: [32]u8 = @splat(0);
        std.mem.writeInt(u32, fixed_hdr[0..4], caps, .little);
        std.mem.writeInt(u32, fixed_hdr[4..8], @intCast(max_packet_bytes), .little);
        fixed_hdr[8] = 45; // utf8mb4_general_ci
        try resp.appendSlice(self.allocator, &fixed_hdr);

        try resp.appendSlice(self.allocator, cfg.username);
        try resp.append(self.allocator, 0);

        if (cfg.password.len == 0) {
            try resp.append(self.allocator, 0);
        } else if (use_sha2) {
            const auth_hash = cachingSha2PasswordAuth(cfg.password, &scramble);
            try resp.append(self.allocator, 32);
            try resp.appendSlice(self.allocator, &auth_hash);
        } else {
            const auth_hash = mysqlNativePasswordAuth(cfg.password, &scramble);
            try resp.append(self.allocator, 20);
            try resp.appendSlice(self.allocator, &auth_hash);
        }

        if (cfg.database.len > 0) {
            try resp.appendSlice(self.allocator, cfg.database);
            try resp.append(self.allocator, 0);
        }
        if (use_sha2) {
            try resp.appendSlice(self.allocator, "caching_sha2_password\x00");
        } else {
            try resp.appendSlice(self.allocator, "mysql_native_password\x00");
        }

        try self.writePacket(resp.items, next_seq);

        // Process auth response (handles OK, ERR, AuthSwitchRequest 0xFE, and caching_sha2_password 0x01)
        for (0..4) |_| {
            const auth_reply = try self.readPacket(self.allocator);
            defer self.allocator.free(auth_reply.payload);
            const ap = auth_reply.payload;
            if (ap.len == 0 or ap[0] == 0xff) return error.MysqlAuthFailed;
            if (ap[0] == 0x00) return; // Auth OK

            // AuthMoreData for caching_sha2_password: 0x01 0x03 = fast auth OK (followed by OK packet),
            // 0x01 0x04 = full auth required (cleartext password over TLS).
            if (ap[0] == 0x01 and ap.len >= 2) {
                if (ap[1] == 0x03) continue; // Read final OK packet
                if (ap[1] == 0x04 and self.tls != null) {
                    var pw_buf = try self.allocator.alloc(u8, cfg.password.len + 1);
                    defer self.allocator.free(pw_buf);
                    @memcpy(pw_buf[0..cfg.password.len], cfg.password);
                    pw_buf[cfg.password.len] = 0;
                    try self.writePacket(pw_buf, auth_reply.seq_id +% 1);
                    continue;
                }
                return error.MysqlAuthFailed;
            }

            // AuthSwitchRequest (0xFE)
            if (ap[0] == 0xfe and ap.len > 1) {
                const name_end = std.mem.indexOfScalarPos(u8, ap, 1, 0) orelse return error.MysqlAuthFailed;
                const plugin_name = ap[1..name_end];
                const new_scramble_raw = ap[name_end + 1 ..];
                const new_scramble = if (new_scramble_raw.len >= 20) new_scramble_raw[0..20] else new_scramble_raw;

                if (std.mem.eql(u8, plugin_name, "mysql_native_password")) {
                    const hash = mysqlNativePasswordAuth(cfg.password, new_scramble);
                    try self.writePacket(&hash, auth_reply.seq_id +% 1);
                    continue;
                } else if (std.mem.eql(u8, plugin_name, "caching_sha2_password")) {
                    const hash = cachingSha2PasswordAuth(cfg.password, new_scramble);
                    try self.writePacket(&hash, auth_reply.seq_id +% 1);
                    continue;
                }
                return error.MysqlAuthFailed;
            }

            return error.MysqlAuthFailed;
        }
        return error.MysqlAuthFailed;
    }

    fn sendQuery(self: *MysqlConn, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) !void {
        const formatted = try formatMysqlQuery(allocator, sql, params);
        defer allocator.free(formatted);

        const pkt = try allocator.alloc(u8, 1 + formatted.len);
        defer allocator.free(pkt);
        pkt[0] = COM_QUERY;
        @memcpy(pkt[1..], formatted);
        try self.writePacket(pkt, 0);
    }

    fn exec(self: *MysqlConn, sql: []const u8, params: []const Value) !usize {
        try self.sendQuery(self.allocator, sql, params);
        const reply = try self.readPacket(self.allocator);
        defer self.allocator.free(reply.payload);
        if (reply.payload.len == 0) return error.MysqlProtocolError;
        if (reply.payload[0] == 0xff) return error.MysqlServerError;
        if (reply.payload[0] == 0x00) {
            const aff = try readLenEncInt(reply.payload, 1);
            return @intCast(aff.value);
        }
        return 0;
    }

    fn queryAll(self: *MysqlConn, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) ![]Row {
        try self.sendQuery(allocator, sql, params);
        const first = try self.readPacket(allocator);
        defer allocator.free(first.payload);
        if (first.payload.len == 0) return error.MysqlProtocolError;
        if (first.payload[0] == 0xff) return error.MysqlServerError;
        if (first.payload[0] == 0x00) return try allocator.alloc(Row, 0);

        const col_count_res = try readLenEncInt(first.payload, 0);
        const col_count: usize = @intCast(col_count_res.value);

        const col_types = try allocator.alloc(u8, col_count);
        defer allocator.free(col_types);

        for (0..col_count) |i| {
            const col_pkt = try self.readPacket(allocator);
            defer allocator.free(col_pkt.payload);
            col_types[i] = parseColumnDefType(col_pkt.payload);
        }

        var rows: std.ArrayList(Row) = .empty;
        var saw_eof_after_cols = false;
        while (true) {
            const pkt = try self.readPacket(allocator);
            defer allocator.free(pkt.payload);
            if (pkt.payload.len == 0) return error.MysqlProtocolError;
            if (pkt.payload[0] == 0xff) return error.MysqlServerError;
            if (pkt.payload[0] == 0xfe and pkt.payload.len < 9) {
                if (!saw_eof_after_cols and rows.items.len == 0) {
                    saw_eof_after_cols = true;
                    continue;
                }
                break;
            }
            saw_eof_after_cols = true;
            try rows.append(allocator, try parseTextRow(allocator, pkt.payload, col_types));
        }
        return rows.toOwnedSlice(allocator);
    }

    fn parseColumnDefType(payload: []const u8) u8 {
        var pos: usize = 0;
        for (0..6) |_| {
            const str_len = readLenEncInt(payload, pos) catch return 0xfd;
            pos = str_len.next_pos + @as(usize, @intCast(str_len.value));
            if (pos > payload.len) return 0xfd;
        }
        if (pos + 1 + 2 + 4 + 1 > payload.len) return 0xfd;
        return payload[pos + 1 + 2 + 4];
    }

    fn parseTextRow(allocator: std.mem.Allocator, payload: []const u8, col_types: []const u8) !Row {
        const values = try allocator.alloc(Value, col_types.len);
        var pos: usize = 0;
        for (col_types, 0..) |ctype, i| {
            if (pos >= payload.len) return error.MysqlProtocolError;
            if (payload[pos] == 0xfb) {
                values[i] = .null;
                pos += 1;
                continue;
            }
            const len_res = try readLenEncInt(payload, pos);
            const str_len: usize = @intCast(len_res.value);
            if (len_res.next_pos + str_len > payload.len) return error.MysqlProtocolError;
            const raw = payload[len_res.next_pos .. len_res.next_pos + str_len];
            pos = len_res.next_pos + str_len;

            values[i] = switch (ctype) {
                MYSQL_TYPE_TINY, MYSQL_TYPE_SHORT, MYSQL_TYPE_LONG, MYSQL_TYPE_LONGLONG, MYSQL_TYPE_INT24 => .{
                    .int = std.fmt.parseInt(i64, raw, 10) catch 0,
                },
                MYSQL_TYPE_FLOAT, MYSQL_TYPE_DOUBLE => .{
                    .float = std.fmt.parseFloat(f64, raw) catch 0.0,
                },
                MYSQL_TYPE_TINY_BLOB, MYSQL_TYPE_MEDIUM_BLOB, MYSQL_TYPE_LONG_BLOB, MYSQL_TYPE_BLOB => .{
                    .blob = try allocator.dupe(u8, raw),
                },
                else => .{ .text = try allocator.dupe(u8, raw) },
            };
        }
        return .{ .values = values };
    }
};

const PoolSlot = struct {
    conn: ?*MysqlConn = null,
    in_use: bool = false,
};

const TxHandle = struct {
    pool: *MysqlDriver,
    slot_idx: usize,
    conn: *MysqlConn,
};

/// Pooled pure-Zig MySQL/MariaDB database driver implementing `korent.Db` (`Dialect.mysql`).
pub const MysqlDriver = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    cfg: DatabaseConfig,
    slots: []PoolSlot,
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,

    /// Connects to a MySQL/MariaDB server (verifying connectivity with 1 initial pooled connection)
    /// and configures a pool of up to `cfg.pool_size` concurrent connections.
    pub fn connect(io: std.Io, allocator: std.mem.Allocator, cfg: DatabaseConfig) !*MysqlDriver {
        const pool_size: usize = @max(@as(usize, cfg.pool_size), 1);
        const slots = try allocator.alloc(PoolSlot, pool_size);
        errdefer allocator.free(slots);
        @memset(slots, .{});

        // Open one connection eagerly to validate host, TLS, and credentials immediately.
        const initial = try MysqlConn.open(io, allocator, cfg);
        errdefer initial.close();
        slots[0] = .{ .conn = initial, .in_use = false };

        const self = try allocator.create(MysqlDriver);
        self.* = .{
            .io = io,
            .allocator = allocator,
            .cfg = cfg,
            .slots = slots,
        };
        return self;
    }

    /// Returns the configured maximum pool size.
    pub fn poolSize(self: *const MysqlDriver) usize {
        return self.slots.len;
    }

    /// Returns a `korent.Db` handle backed by this pooled `MysqlDriver` (`.dialect = .mysql`).
    pub fn database(self: *MysqlDriver) Database {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &driver_vtable,
            .dialect = .mysql,
        };
    }

    pub fn deinit(self: *MysqlDriver) void {
        self.mutex.lockUncancelable(self.io);
        for (self.slots) |*slot| {
            if (slot.conn) |c| {
                c.close();
                slot.conn = null;
            }
            slot.in_use = false;
        }
        self.mutex.unlock(self.io);
        self.allocator.free(self.slots);
        self.allocator.destroy(self);
    }

    const Lease = struct {
        slot_idx: usize,
        conn: *MysqlConn,
    };

    fn acquireSlot(self: *MysqlDriver) !Lease {
        self.mutex.lockUncancelable(self.io);
        while (true) {
            // Prefer an already-open idle healthy connection.
            for (self.slots, 0..) |*slot, idx| {
                if (!slot.in_use and slot.conn != null) {
                    const c = slot.conn.?;
                    if (c.healthy) {
                        slot.in_use = true;
                        self.mutex.unlock(self.io);
                        return .{ .slot_idx = idx, .conn = c };
                    } else {
                        c.close();
                        slot.conn = null;
                    }
                }
            }

            // Otherwise claim an empty slot and dial outside the pool lock.
            for (self.slots, 0..) |*slot, idx| {
                if (!slot.in_use and slot.conn == null) {
                    slot.in_use = true;
                    self.mutex.unlock(self.io);
                    const c = MysqlConn.open(self.io, self.allocator, self.cfg) catch |err| {
                        self.releaseSlot(idx, null);
                        return err;
                    };
                    return .{ .slot_idx = idx, .conn = c };
                }
            }

            // All pool slots are currently busy; wait for one to be returned.
            self.cond.waitUncancelable(self.io, &self.mutex);
        }
    }

    fn releaseSlot(self: *MysqlDriver, slot_idx: usize, conn: ?*MysqlConn) void {
        var to_close: ?*MysqlConn = null;
        self.mutex.lockUncancelable(self.io);
        if (conn) |c| {
            if (c.healthy) {
                self.slots[slot_idx].conn = c;
            } else {
                self.slots[slot_idx].conn = null;
                to_close = c;
            }
        } else {
            self.slots[slot_idx].conn = null;
        }
        self.slots[slot_idx].in_use = false;
        self.cond.signal(self.io);
        self.mutex.unlock(self.io);

        if (to_close) |dead| dead.close();
    }

    // ---- Top-level vtable ----

    fn vExec(ptr: *anyopaque, sql: []const u8, params: []const Value) anyerror!usize {
        const self: *MysqlDriver = @ptrCast(@alignCast(ptr));
        const lease = try self.acquireSlot();
        defer self.releaseSlot(lease.slot_idx, lease.conn);
        return lease.conn.exec(sql, params);
    }

    fn vQueryOne(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror!?Row {
        const self: *MysqlDriver = @ptrCast(@alignCast(ptr));
        const lease = try self.acquireSlot();
        defer self.releaseSlot(lease.slot_idx, lease.conn);
        const rows = try lease.conn.queryAll(allocator, sql, params);
        if (rows.len == 0) return null;
        return rows[0];
    }

    fn vQueryAll(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror![]Row {
        const self: *MysqlDriver = @ptrCast(@alignCast(ptr));
        const lease = try self.acquireSlot();
        defer self.releaseSlot(lease.slot_idx, lease.conn);
        return lease.conn.queryAll(allocator, sql, params);
    }

    fn vBegin(ptr: *anyopaque) anyerror!Database {
        const self: *MysqlDriver = @ptrCast(@alignCast(ptr));
        const lease = try self.acquireSlot();
        errdefer self.releaseSlot(lease.slot_idx, lease.conn);

        _ = try lease.conn.exec("START TRANSACTION", &.{});
        lease.conn.in_tx = true;

        const tx = try self.allocator.create(TxHandle);
        tx.* = .{
            .pool = self,
            .slot_idx = lease.slot_idx,
            .conn = lease.conn,
        };
        return .{ .ptr = @ptrCast(tx), .vtable = &tx_vtable, .dialect = .mysql };
    }

    fn vNoopErr(_: *anyopaque) anyerror!void {}
    fn vNoopVoid(_: *anyopaque) void {}
    fn vDeinit(ptr: *anyopaque) void {
        const self: *MysqlDriver = @ptrCast(@alignCast(ptr));
        self.deinit();
    }

    // ---- Transaction vtable ----

    fn txExec(ptr: *anyopaque, sql: []const u8, params: []const Value) anyerror!usize {
        const tx: *TxHandle = @ptrCast(@alignCast(ptr));
        return tx.conn.exec(sql, params);
    }

    fn txQueryOne(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror!?Row {
        const tx: *TxHandle = @ptrCast(@alignCast(ptr));
        const rows = try tx.conn.queryAll(allocator, sql, params);
        if (rows.len == 0) return null;
        return rows[0];
    }

    fn txQueryAll(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror![]Row {
        const tx: *TxHandle = @ptrCast(@alignCast(ptr));
        return tx.conn.queryAll(allocator, sql, params);
    }

    fn txBegin(ptr: *anyopaque) anyerror!Database {
        return .{ .ptr = ptr, .vtable = &tx_vtable, .dialect = .mysql };
    }

    fn txCommit(ptr: *anyopaque) anyerror!void {
        const tx: *TxHandle = @ptrCast(@alignCast(ptr));
        if (tx.conn.in_tx) {
            _ = try tx.conn.exec("COMMIT", &.{});
            tx.conn.in_tx = false;
        }
    }

    fn txRollback(ptr: *anyopaque) anyerror!void {
        const tx: *TxHandle = @ptrCast(@alignCast(ptr));
        if (tx.conn.in_tx) {
            _ = try tx.conn.exec("ROLLBACK", &.{});
            tx.conn.in_tx = false;
        }
    }

    fn txRelease(ptr: *anyopaque) void {
        const tx: *TxHandle = @ptrCast(@alignCast(ptr));
        if (tx.conn.in_tx) {
            _ = tx.conn.exec("ROLLBACK", &.{}) catch {};
            tx.conn.in_tx = false;
        }
        const pool = tx.pool;
        const slot_idx = tx.slot_idx;
        const conn = tx.conn;
        pool.allocator.destroy(tx);
        pool.releaseSlot(slot_idx, conn);
    }

    const driver_vtable = Database.VTable{
        .exec = vExec,
        .queryOne = vQueryOne,
        .queryAll = vQueryAll,
        .begin = vBegin,
        .commit = vNoopErr,
        .rollback = vNoopErr,
        .release = vNoopVoid,
        .deinit = vDeinit,
    };

    const tx_vtable = Database.VTable{
        .exec = txExec,
        .queryOne = txQueryOne,
        .queryAll = txQueryAll,
        .begin = txBegin,
        .commit = txCommit,
        .rollback = txRollback,
        .release = txRelease,
        .deinit = vNoopVoid,
    };
};

/// Connects to MySQL/MariaDB and returns a pooled unified `korent.Db` handle (`.dialect = .mysql`).
pub fn connect(io: std.Io, allocator: std.mem.Allocator, cfg: DatabaseConfig) !Database {
    const drv = try MysqlDriver.connect(io, allocator, cfg);
    return drv.database();
}

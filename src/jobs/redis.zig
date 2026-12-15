//! Thread-safe pure-Zig RESP2 Redis client over `std.Io.net.Stream`.
//! Supports `get`, `setEx`, `incr`, `expire`, `incrWithExpiry`, `lpush`, and blocking `brpop`.
//!
//! Zig 0.17.0 learning references:
//! - `std.Io.net.Stream` & buffered readers/writers:
//!   https://ziglang.org/documentation/0.17.0/std/#std.Io.net.Stream
//! - `std.Io.Mutex`: https://ziglang.org/documentation/0.17.0/std/#std.Io.Mutex
//!
//! Assumptions & invariants:
//! - All socket operations serialize on `self.mutex`; callers may share one `*Client`
//!   across HTTP worker threads safely.
//! - `stream: ?std.Io.net.Stream` is set to `null` before reconnecting or after any
//!   mid-frame parse/OOM error so an unconsumed RESP frame never desynchronizes future
//!   commands and file descriptors are never double-closed.
//! - Commands whose reply is only an acknowledgment (`SET`, `DEL`, `EXPIRE`, `LPUSH`, `AUTH`,
//!   `SELECT`) or an integer (`INCR`) consume RESP replies with zero heap allocations.

const std = @import("std");
const encoding = @import("../core/encoding.zig");
const RedisConfig = @import("../core/config.zig").RedisConfig;

const max_bulk_bytes: usize = 64 * 1024 * 1024;

pub const Client = struct {
    io: std.Io,
    cfg: RedisConfig,
    stream: ?std.Io.net.Stream,
    mutex: std.Io.Mutex = .init,

    pub const PoppedJob = struct {
        queue: []u8,
        payload: []u8,
    };

    fn openStream(io: std.Io, cfg: RedisConfig) !std.Io.net.Stream {
        if (cfg.tls) return error.RedisTlsNotSupported;
        if (std.Io.net.IpAddress.parse(cfg.host, cfg.port)) |addr| {
            return addr.connect(io, .{ .mode = .stream });
        } else |_| {
            const hostname = try std.Io.net.HostName.init(cfg.host);
            return hostname.connect(io, cfg.port, .{ .mode = .stream });
        }
    }

    fn closeStreamLocked(self: *Client) void {
        if (self.stream) |*s| {
            s.close(self.io);
            self.stream = null;
        }
    }

    fn handshakeLocked(self: *Client) !void {
        if (self.cfg.password) |pass| {
            try self.commandDiscardOnceLocked(&.{ "AUTH", pass });
        }
        if (self.cfg.db > 0) {
            var db_buf: [20]u8 = undefined;
            const db_str = encoding.formatUintBuf(&db_buf, self.cfg.db);
            try self.commandDiscardOnceLocked(&.{ "SELECT", db_str });
        }
    }

    fn reconnectLocked(self: *Client) !void {
        self.closeStreamLocked();
        self.stream = try openStream(self.io, self.cfg);
        errdefer self.closeStreamLocked();
        try self.handshakeLocked();
    }

    pub fn connect(io: std.Io, cfg: RedisConfig) !Client {
        const stream = try openStream(io, cfg);
        var client = Client{
            .io = io,
            .cfg = cfg,
            .stream = stream,
        };
        errdefer client.closeStreamLocked();
        try client.handshakeLocked();
        return client;
    }

    pub fn deinit(self: *Client) void {
        self.closeStreamLocked();
    }

    /// Sends `PING` and returns `true` when Redis replies with `PONG`.
    pub fn ping(self: *Client, allocator: std.mem.Allocator) !bool {
        const reply = (try self.commandOpt(allocator, &.{"PING"})) orelse return false;
        defer allocator.free(reply);
        return std.ascii.eqlIgnoreCase(reply, "PONG");
    }

    pub fn set(self: *Client, allocator: std.mem.Allocator, key: []const u8, value: []const u8) !void {
        _ = allocator;
        try self.commandDiscard(&.{ "SET", key, value });
    }

    pub fn del(self: *Client, allocator: std.mem.Allocator, key: []const u8) !void {
        _ = allocator;
        try self.commandDiscard(&.{ "DEL", key });
    }

    pub fn setEx(self: *Client, allocator: std.mem.Allocator, key: []const u8, ttl_secs: u64, value: []const u8) !void {
        _ = allocator;
        var ttl_buf: [20]u8 = undefined;
        const ttl = encoding.formatUintBuf(&ttl_buf, ttl_secs);
        try self.commandDiscard(&.{ "SET", key, value, "EX", ttl });
    }

    pub fn get(self: *Client, allocator: std.mem.Allocator, key: []const u8) !?[]u8 {
        return self.commandOpt(allocator, &.{ "GET", key });
    }

    pub fn incr(self: *Client, allocator: std.mem.Allocator, key: []const u8) !i64 {
        _ = allocator;
        return self.commandInt(&.{ "INCR", key });
    }

    pub fn expire(self: *Client, allocator: std.mem.Allocator, key: []const u8, ttl_secs: u64) !void {
        _ = allocator;
        var ttl_buf: [20]u8 = undefined;
        const ttl = encoding.formatUintBuf(&ttl_buf, ttl_secs);
        try self.commandDiscard(&.{ "EXPIRE", key, ttl });
    }

    pub fn incrWithExpiry(self: *Client, allocator: std.mem.Allocator, key: []const u8, ttl_secs: u64) !u64 {
        _ = allocator;
        const count_signed = try self.commandInt(&.{ "INCR", key });
        const count = std.math.cast(u64, count_signed) orelse return error.InvalidRedisReply;
        if (count == 1) {
            var ttl_buf: [20]u8 = undefined;
            const ttl = encoding.formatUintBuf(&ttl_buf, ttl_secs);
            try self.commandDiscard(&.{ "EXPIRE", key, ttl });
        }
        return count;
    }

    pub fn lpush(self: *Client, allocator: std.mem.Allocator, queue: []const u8, payload: []const u8) !void {
        _ = allocator;
        try self.commandDiscard(&.{ "LPUSH", queue, payload });
    }

    /// Pops and returns the oldest item from the right end of `queue`, or `null` if empty.
    pub fn rpop(self: *Client, allocator: std.mem.Allocator, queue: []const u8) !?[]u8 {
        return self.commandOpt(allocator, &.{ "RPOP", queue });
    }

    /// Returns the number of elements in the list stored at `key`.
    pub fn llen(self: *Client, allocator: std.mem.Allocator, key: []const u8) !i64 {
        _ = allocator;
        return self.commandInt(&.{ "LLEN", key });
    }

    /// Returns elements in `[start, stop]` from the list stored at `key`. Caller owns the returned slice and strings.
    pub fn lrange(self: *Client, allocator: std.mem.Allocator, key: []const u8, start: i64, stop: i64) ![][]u8 {
        var start_buf: [24]u8 = undefined;
        var stop_buf: [24]u8 = undefined;
        const start_str = std.fmt.bufPrint(&start_buf, "{d}", .{start}) catch unreachable;
        const stop_str = std.fmt.bufPrint(&stop_buf, "{d}", .{stop}) catch unreachable;
        return self.commandArray(allocator, &.{ "LRANGE", key, start_str, stop_str });
    }

    /// Adds `member` with integer `score` to the sorted set at `key`.
    pub fn zadd(self: *Client, allocator: std.mem.Allocator, key: []const u8, score: i64, member: []const u8) !void {
        _ = allocator;
        var score_buf: [24]u8 = undefined;
        const score_str = std.fmt.bufPrint(&score_buf, "{d}", .{score}) catch unreachable;
        try self.commandDiscard(&.{ "ZADD", key, score_str, member });
    }

    /// Removes `member` from the sorted set at `key` and returns the number of removed members (`0` or `1`).
    pub fn zrem(self: *Client, allocator: std.mem.Allocator, key: []const u8, member: []const u8) !i64 {
        _ = allocator;
        return self.commandInt(&.{ "ZREM", key, member });
    }

    /// Returns up to `limit` members from sorted set `key` with scores in `[min_score, max_score]`.
    pub fn zrangeByScore(self: *Client, allocator: std.mem.Allocator, key: []const u8, min_score: i64, max_score: i64, limit: usize) ![][]u8 {
        var min_buf: [24]u8 = undefined;
        var max_buf: [24]u8 = undefined;
        var lim_buf: [20]u8 = undefined;
        const min_str = std.fmt.bufPrint(&min_buf, "{d}", .{min_score}) catch unreachable;
        const max_str = std.fmt.bufPrint(&max_buf, "{d}", .{max_score}) catch unreachable;
        const lim_str = encoding.formatUintBuf(&lim_buf, limit);
        return self.commandArray(allocator, &.{ "ZRANGEBYSCORE", key, min_str, max_str, "LIMIT", "0", lim_str });
    }

    /// Blocks until a job arrives on `queue` and returns the JSON payload.
    pub fn brpop(self: *Client, allocator: std.mem.Allocator, queue: []const u8) ![]u8 {
        const popped = try self.brpopQueues(allocator, &.{queue});
        allocator.free(popped.queue);
        return popped.payload;
    }

    /// Blocks until a job arrives on any queue and returns both its queue and JSON payload.
    pub fn brpopQueues(self: *Client, allocator: std.mem.Allocator, queues: []const []const u8) !PoppedJob {
        return (try self.brpopQueuesTimeout(allocator, queues, 0)) orelse error.EmptyReply;
    }

    /// Blocks up to `timeout_secs` seconds (0 = indefinite) for a job on any queue in `queues`.
    /// Returns `null` when the timeout elapses without a job arriving.
    pub fn brpopQueuesTimeout(self: *Client, allocator: std.mem.Allocator, queues: []const []const u8, timeout_secs: u64) !?PoppedJob {
        if (queues.len == 0) return error.NoQueuesProvided;

        var stack_args: [16][]const u8 = undefined;
        const heap_args = if (queues.len + 2 > stack_args.len) try allocator.alloc([]const u8, queues.len + 2) else null;
        defer if (heap_args) |buf| allocator.free(buf);
        const args = if (heap_args) |buf| buf else stack_args[0 .. queues.len + 2];

        var timeout_buf: [20]u8 = undefined;
        const timeout_str = encoding.formatUintBuf(&timeout_buf, timeout_secs);

        args[0] = "BRPOP";
        @memcpy(args[1 .. 1 + queues.len], queues);
        args[args.len - 1] = timeout_str;

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        return self.brpopOnceLocked(allocator, args) catch |err| switch (err) {
            error.InvalidRedisReply,
            error.RedisReplyTooLarge,
            error.EmptyReply,
            error.OutOfMemory,
            => return err,
            else => {
                try self.reconnectLocked();
                return self.brpopOnceLocked(allocator, args);
            },
        };
    }

    fn brpopOnceLocked(self: *Client, allocator: std.mem.Allocator, args: []const []const u8) !?PoppedJob {
        var stream = &(self.stream orelse return error.RedisDisconnected);
        self.writeRespLocked(stream, args) catch |err| {
            self.closeStreamLocked();
            return err;
        };

        // RESP2 Array reply: *2\r\n$<qlen>\r\n<queue>\r\n$<plen>\r\n<payload>\r\n, or *-1\r\n on timeout.
        var r_buf: [4096]u8 = undefined;
        var stream_reader = stream.reader(self.io, &r_buf);
        const reader = &stream_reader.interface;

        const array_line = readLine(reader) catch |err| {
            self.closeStreamLocked();
            return err;
        };
        if (std.mem.eql(u8, array_line, "*-1") or std.mem.eql(u8, array_line, "$-1")) {
            return null;
        }
        if (!std.mem.eql(u8, array_line, "*2")) {
            self.closeStreamLocked();
            return error.InvalidRedisReply;
        }
        const queue = (readBulkString(allocator, reader, false) catch |err| {
            self.closeStreamLocked();
            return err;
        }) orelse return error.EmptyReply;
        errdefer allocator.free(queue);
        const payload = (readBulkString(allocator, reader, false) catch |err| {
            self.closeStreamLocked();
            return err;
        }) orelse return error.EmptyReply;
        return .{ .queue = queue, .payload = payload };
    }

    fn commandArray(self: *Client, allocator: std.mem.Allocator, args: []const []const u8) ![][]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        return self.commandArrayOnceLocked(allocator, args) catch |err| switch (err) {
            error.RedisError,
            error.InvalidRedisReply,
            error.RedisReplyTooLarge,
            error.OutOfMemory,
            => return err,
            else => {
                try self.reconnectLocked();
                return self.commandArrayOnceLocked(allocator, args);
            },
        };
    }

    fn commandArrayOnceLocked(self: *Client, allocator: std.mem.Allocator, args: []const []const u8) ![][]u8 {
        var stream = &(self.stream orelse return error.RedisDisconnected);
        self.writeRespLocked(stream, args) catch |err| {
            self.closeStreamLocked();
            return err;
        };

        var r_buf: [4096]u8 = undefined;
        var stream_reader = stream.reader(self.io, &r_buf);
        return readBulkArray(allocator, &stream_reader.interface) catch |err| {
            if (err != error.RedisError) self.closeStreamLocked();
            return err;
        };
    }

    fn command(self: *Client, allocator: std.mem.Allocator, args: []const []const u8) ![]u8 {
        return (try self.commandOpt(allocator, args)) orelse allocator.dupe(u8, "");
    }

    fn commandOpt(self: *Client, allocator: std.mem.Allocator, args: []const []const u8) !?[]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        return self.commandOnceLocked(allocator, args) catch |err| switch (err) {
            error.RedisError,
            error.InvalidRedisReply,
            error.UnsupportedRedisReply,
            error.RedisReplyTooLarge,
            error.OutOfMemory,
            => return err,
            else => {
                // Reconnect once on dropped/idle TCP connections and retry the command.
                try self.reconnectLocked();
                return self.commandOnceLocked(allocator, args);
            },
        };
    }

    fn commandDiscard(self: *Client, args: []const []const u8) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        self.commandDiscardOnceLocked(args) catch |err| switch (err) {
            error.RedisError,
            error.InvalidRedisReply,
            error.UnsupportedRedisReply,
            error.RedisReplyTooLarge,
            => return err,
            else => {
                try self.reconnectLocked();
                return self.commandDiscardOnceLocked(args);
            },
        };
    }

    fn commandInt(self: *Client, args: []const []const u8) !i64 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        return self.commandIntOnceLocked(args) catch |err| switch (err) {
            error.RedisError,
            error.InvalidRedisReply,
            error.UnsupportedRedisReply,
            => return err,
            else => {
                try self.reconnectLocked();
                return self.commandIntOnceLocked(args);
            },
        };
    }

    fn commandOnceLocked(self: *Client, allocator: std.mem.Allocator, args: []const []const u8) !?[]u8 {
        var stream = &(self.stream orelse return error.RedisDisconnected);
        self.writeRespLocked(stream, args) catch |err| {
            self.closeStreamLocked();
            return err;
        };

        var r_buf: [4096]u8 = undefined;
        var stream_reader = stream.reader(self.io, &r_buf);
        return readReply(allocator, &stream_reader.interface) catch |err| {
            // `-ERR ...` consumes its full line cleanly; all other errors may leave partial frame bytes.
            if (err != error.RedisError) self.closeStreamLocked();
            return err;
        };
    }

    fn commandDiscardOnceLocked(self: *Client, args: []const []const u8) !void {
        var stream = &(self.stream orelse return error.RedisDisconnected);
        self.writeRespLocked(stream, args) catch |err| {
            self.closeStreamLocked();
            return err;
        };

        var r_buf: [1024]u8 = undefined;
        var stream_reader = stream.reader(self.io, &r_buf);
        readReplyDiscard(&stream_reader.interface) catch |err| {
            if (err != error.RedisError) self.closeStreamLocked();
            return err;
        };
    }

    fn commandIntOnceLocked(self: *Client, args: []const []const u8) !i64 {
        var stream = &(self.stream orelse return error.RedisDisconnected);
        self.writeRespLocked(stream, args) catch |err| {
            self.closeStreamLocked();
            return err;
        };

        var r_buf: [1024]u8 = undefined;
        var stream_reader = stream.reader(self.io, &r_buf);
        return readReplyInt(&stream_reader.interface) catch |err| {
            if (err != error.RedisError) self.closeStreamLocked();
            return err;
        };
    }

    fn writeRespLocked(self: *Client, stream: *std.Io.net.Stream, args: []const []const u8) !void {
        var w_buf: [4096]u8 = undefined;
        var stream_writer = stream.writer(self.io, &w_buf);
        const writer = &stream_writer.interface;
        try encodeResp(writer, args);
        try writer.flush();
    }
};

fn readReplyDiscard(reader: *std.Io.Reader) !void {
    const trimmed = try readLine(reader);
    if (trimmed.len == 0) return error.InvalidRedisReply;
    switch (trimmed[0]) {
        '+', ':' => return,
        '-' => return error.RedisError,
        '$' => {
            const len = try std.fmt.parseInt(isize, trimmed[1..], 10);
            if (len < 0) return;
            const ulen: usize = @intCast(len);
            if (ulen > max_bulk_bytes) return error.RedisReplyTooLarge;
            try reader.discardAll(ulen + 2);
        },
        else => return error.UnsupportedRedisReply,
    }
}

fn readReplyInt(reader: *std.Io.Reader) !i64 {
    const trimmed = try readLine(reader);
    if (trimmed.len == 0) return error.InvalidRedisReply;
    switch (trimmed[0]) {
        '+', ':' => return std.fmt.parseInt(i64, trimmed[1..], 10) catch return error.InvalidRedisReply,
        '-' => return error.RedisError,
        '$' => {
            const len = try std.fmt.parseInt(isize, trimmed[1..], 10);
            if (len <= 0) return error.InvalidRedisReply;
            const ulen: usize = @intCast(len);
            if (ulen > 64) return error.InvalidRedisReply;
            var stack_buf: [64]u8 = undefined;
            try reader.readSliceAll(stack_buf[0..ulen]);
            try reader.discardAll(2);
            return std.fmt.parseInt(i64, stack_buf[0..ulen], 10) catch return error.InvalidRedisReply;
        },
        else => return error.UnsupportedRedisReply,
    }
}

/// Parses a single RESP2 reply (`+`, `:`, `-`, `$`). Returns `null` only for RESP2 null bulk strings (`$-1`).
pub fn readReply(allocator: std.mem.Allocator, reader: *std.Io.Reader) !?[]u8 {
    const trimmed = try readLine(reader);
    if (trimmed.len == 0) return error.InvalidRedisReply;
    switch (trimmed[0]) {
        '+', ':' => return try allocator.dupe(u8, trimmed[1..]),
        '-' => return error.RedisError,
        '$' => {
            const len = try std.fmt.parseInt(isize, trimmed[1..], 10);
            if (len < 0) return null;
            const ulen: usize = @intCast(len);
            if (ulen > max_bulk_bytes) return error.RedisReplyTooLarge;
            const out = try allocator.alloc(u8, ulen);
            errdefer allocator.free(out);
            if (ulen > 0) try reader.readSliceAll(out);
            try reader.discardAll(2); // trailing \r\n
            return out;
        },
        else => return error.UnsupportedRedisReply,
    }
}

/// Parses a RESP2 array of bulk strings (`*N\r\n$len\r\n...`). Returns an empty slice for `*0` or `*-1`.
pub fn readBulkArray(allocator: std.mem.Allocator, reader: *std.Io.Reader) ![][]u8 {
    const trimmed = try readLine(reader);
    if (trimmed.len == 0) return error.InvalidRedisReply;
    if (trimmed[0] == '-') return error.RedisError;
    if (trimmed[0] != '*') return error.InvalidRedisReply;

    const count_signed = std.fmt.parseInt(isize, trimmed[1..], 10) catch return error.InvalidRedisReply;
    if (count_signed <= 0) return try allocator.alloc([]u8, 0);
    const count: usize = @intCast(count_signed);
    if (count > 100_000) return error.RedisReplyTooLarge;

    var items = try allocator.alloc([]u8, count);
    var filled: usize = 0;
    errdefer {
        for (items[0..filled]) |item| allocator.free(item);
        allocator.free(items);
    }

    for (0..count) |i| {
        items[i] = (try readBulkString(allocator, reader, false)) orelse try allocator.dupe(u8, "");
        filled += 1;
    }
    return items;
}

pub fn encodeResp(writer: *std.Io.Writer, args: []const []const u8) !void {
    try writer.print("*{d}\r\n", .{args.len});
    for (args) |arg| {
        try writer.print("${d}\r\n{s}\r\n", .{ arg.len, arg });
    }
}

fn readLine(reader: *std.Io.Reader) ![]const u8 {
    const line = try reader.takeDelimiterExclusive('\n');
    reader.toss(1); // consume '\n'
    return std.mem.trimEnd(u8, line, "\r");
}

fn readBulkString(allocator: std.mem.Allocator, reader: *std.Io.Reader, discard: bool) !?[]u8 {
    const trimmed = try readLine(reader);
    if (trimmed.len == 0 or trimmed[0] != '$') return error.InvalidRedisReply;
    const len = try std.fmt.parseInt(isize, trimmed[1..], 10);
    if (len < 0) return null;

    const ulen: usize = @intCast(len);
    if (ulen > max_bulk_bytes) return error.RedisReplyTooLarge;
    if (discard) {
        try reader.discardAll(ulen + 2);
        return null;
    }
    const out = try allocator.alloc(u8, ulen);
    errdefer allocator.free(out);
    try reader.readSliceAll(out);
    try reader.discardAll(2);
    return out;
}

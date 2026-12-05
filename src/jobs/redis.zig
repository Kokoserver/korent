//! Thread-safe pure-Zig RESP2 Redis client over `std.Io.net.Stream`.
//! Supports `get`, `setEx`, `incr`, `expire`, `incrWithExpiry`, `lpush`, and blocking `brpop`.

const std = @import("std");
const RedisConfig = @import("../core/config.zig").RedisConfig;

const max_bulk_bytes: usize = 64 * 1024 * 1024;

pub const Client = struct {
    io: std.Io,
    stream: std.Io.net.Stream,
    mutex: std.Io.Mutex = .init,

    pub const PoppedJob = struct {
        queue: []u8,
        payload: []u8,
    };

    pub fn connect(io: std.Io, cfg: RedisConfig) !Client {
        const addr = try std.Io.net.IpAddress.parse(cfg.host, cfg.port);
        const stream = try addr.connect(io, .{ .mode = .stream });
        var client = Client{
            .io = io,
            .stream = stream,
        };

        if (cfg.password) |pass| {
            var buf: [256]u8 = undefined;
            var fba = std.heap.FixedBufferAllocator.init(&buf);
            _ = try client.command(fba.allocator(), &.{ "AUTH", pass });
        }
        if (cfg.db > 0) {
            var buf: [256]u8 = undefined;
            var fba = std.heap.FixedBufferAllocator.init(&buf);
            var db_buf: [8]u8 = undefined;
            const db_str = std.fmt.bufPrint(&db_buf, "{d}", .{cfg.db}) catch unreachable;
            _ = try client.command(fba.allocator(), &.{ "SELECT", db_str });
        }
        return client;
    }

    pub fn deinit(self: *Client) void {
        self.stream.close(self.io);
    }

    pub fn set(self: *Client, allocator: std.mem.Allocator, key: []const u8, value: []const u8) !void {
        const reply = try self.command(allocator, &.{ "SET", key, value });
        allocator.free(reply);
    }

    pub fn del(self: *Client, allocator: std.mem.Allocator, key: []const u8) !void {
        const reply = try self.command(allocator, &.{ "DEL", key });
        allocator.free(reply);
    }

    pub fn setEx(self: *Client, allocator: std.mem.Allocator, key: []const u8, ttl_secs: u64, value: []const u8) !void {
        var ttl_buf: [20]u8 = undefined;
        const ttl = std.fmt.bufPrint(&ttl_buf, "{d}", .{ttl_secs}) catch unreachable;
        const reply = try self.command(allocator, &.{ "SET", key, value, "EX", ttl });
        allocator.free(reply);
    }

    pub fn get(self: *Client, allocator: std.mem.Allocator, key: []const u8) !?[]u8 {
        const reply = try self.command(allocator, &.{ "GET", key });
        if (reply.len == 0) {
            allocator.free(reply);
            return null;
        }
        return reply;
    }

    pub fn incr(self: *Client, allocator: std.mem.Allocator, key: []const u8) !i64 {
        const reply = try self.command(allocator, &.{ "INCR", key });
        defer allocator.free(reply);
        return std.fmt.parseInt(i64, reply, 10);
    }

    pub fn expire(self: *Client, allocator: std.mem.Allocator, key: []const u8, ttl_secs: u64) !void {
        var ttl_buf: [20]u8 = undefined;
        const ttl = std.fmt.bufPrint(&ttl_buf, "{d}", .{ttl_secs}) catch unreachable;
        const reply = try self.command(allocator, &.{ "EXPIRE", key, ttl });
        allocator.free(reply);
    }

    pub fn incrWithExpiry(self: *Client, allocator: std.mem.Allocator, key: []const u8, ttl_secs: u64) !u64 {
        const count_str = try self.command(allocator, &.{ "INCR", key });
        defer allocator.free(count_str);

        const count = try std.fmt.parseInt(u64, count_str, 10);
        if (count == 1) {
            var ttl_buf: [20]u8 = undefined;
            const ttl = std.fmt.bufPrint(&ttl_buf, "{d}", .{ttl_secs}) catch unreachable;
            const reply = try self.command(allocator, &.{ "EXPIRE", key, ttl });
            allocator.free(reply);
        }
        return count;
    }

    pub fn lpush(self: *Client, allocator: std.mem.Allocator, queue: []const u8, payload: []const u8) !void {
        const reply = try self.command(allocator, &.{ "LPUSH", queue, payload });
        allocator.free(reply);
    }

    /// Blocks until a job arrives on `queue` and returns the JSON payload.
    pub fn brpop(self: *Client, allocator: std.mem.Allocator, queue: []const u8) ![]u8 {
        const popped = try self.brpopQueues(allocator, &.{queue});
        allocator.free(popped.queue);
        return popped.payload;
    }

    /// Blocks until a job arrives on any queue and returns both its queue and JSON payload.
    pub fn brpopQueues(self: *Client, allocator: std.mem.Allocator, queues: []const []const u8) !PoppedJob {
        if (queues.len == 0) return error.NoQueuesProvided;

        const args = try allocator.alloc([]const u8, queues.len + 2);
        defer allocator.free(args);
        args[0] = "BRPOP";
        for (queues, 0..) |queue, i| args[i + 1] = queue;
        args[args.len - 1] = "0";

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        try self.writeResp(args);

        // RESP2 Array reply: *2\r\n$<qlen>\r\n<queue>\r\n$<plen>\r\n<payload>\r\n
        var r_buf: [4096]u8 = undefined;
        var stream_reader = self.stream.reader(self.io, &r_buf);
        const reader = &stream_reader.interface;

        const array_line = try readLine(reader);
        if (!std.mem.eql(u8, array_line, "*2")) return error.InvalidRedisReply;
        const queue = (try readBulkString(allocator, reader, false)) orelse return error.EmptyReply;
        errdefer allocator.free(queue);
        const payload = (try readBulkString(allocator, reader, false)) orelse return error.EmptyReply;
        return .{ .queue = queue, .payload = payload };
    }

    fn command(self: *Client, allocator: std.mem.Allocator, args: []const []const u8) ![]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        try self.writeResp(args);

        var r_buf: [4096]u8 = undefined;
        var stream_reader = self.stream.reader(self.io, &r_buf);
        const reader = &stream_reader.interface;

        const trimmed = try readLine(reader);
        if (trimmed.len == 0) return error.InvalidRedisReply;
        switch (trimmed[0]) {
            '+', ':' => return allocator.dupe(u8, trimmed[1..]),
            '-' => return error.RedisError,
            '$' => {
                const len = try std.fmt.parseInt(isize, trimmed[1..], 10);
                if (len < 0) return allocator.dupe(u8, "");
                const ulen: usize = @intCast(len);
                if (ulen > max_bulk_bytes) return error.RedisReplyTooLarge;
                const out = try allocator.alloc(u8, ulen);
                errdefer allocator.free(out);
                try reader.readSliceAll(out);
                try reader.discardAll(2); // trailing \r\n
                return out;
            },
            else => return error.UnsupportedRedisReply,
        }
    }

    fn writeResp(self: *Client, args: []const []const u8) !void {
        var w_buf: [4096]u8 = undefined;
        var stream_writer = self.stream.writer(self.io, &w_buf);
        const writer = &stream_writer.interface;
        try encodeResp(writer, args);
        try writer.flush();
    }
};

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

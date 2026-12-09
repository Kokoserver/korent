const std = @import("std");
const korent = @import("korent");

test "encodeResp formats RESP2 array" {
    const allocator = std.testing.allocator;
    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();

    try korent.redis.encodeResp(&aw.writer, &.{ "SET", "k", "v" });
    try std.testing.expectEqualStrings("*3\r\n$3\r\nSET\r\n$1\r\nk\r\n$1\r\nv\r\n", aw.written());
}

test "encodeResp formats BRPOP across multiple queues" {
    const allocator = std.testing.allocator;
    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();

    try korent.redis.encodeResp(&aw.writer, &.{ "BRPOP", "emails", "notifications", "0" });
    try std.testing.expectEqualStrings(
        "*4\r\n$5\r\nBRPOP\r\n$6\r\nemails\r\n$13\r\nnotifications\r\n$1\r\n0\r\n",
        aw.written(),
    );
}

test "readReply distinguishes RESP2 null bulk string from empty string" {
    const allocator = std.testing.allocator;

    var null_reader = std.Io.Reader.fixed("$-1\r\n");
    const null_val = try korent.redis.readReply(allocator, &null_reader);
    try std.testing.expect(null_val == null);

    var empty_reader = std.Io.Reader.fixed("$0\r\n\r\n");
    const empty_val = (try korent.redis.readReply(allocator, &empty_reader)) orelse return error.TestUnexpectedResult;
    defer allocator.free(empty_val);
    try std.testing.expectEqualStrings("", empty_val);

    var pong_reader = std.Io.Reader.fixed("+PONG\r\n");
    const pong_val = (try korent.redis.readReply(allocator, &pong_reader)) orelse return error.TestUnexpectedResult;
    defer allocator.free(pong_val);
    try std.testing.expectEqualStrings("PONG", pong_val);
}

test "Redis config detects rediss:// and rejects plaintext downgrade" {
    const cfg = korent.Redis(.{ .url = "rediss://:secret@redis.example.com:6380/2" });
    try std.testing.expect(cfg.tls);
    try std.testing.expectEqualStrings("redis.example.com", cfg.host);
    try std.testing.expectEqual(@as(u16, 6380), cfg.port);
    try std.testing.expectEqual(@as(u8, 2), cfg.db);
    try std.testing.expectError(error.RedisTlsNotSupported, korent.RedisClient.connect(std.testing.io, cfg));
}

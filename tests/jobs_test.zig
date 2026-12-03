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

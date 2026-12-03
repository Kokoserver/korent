const std = @import("std");
const korent = @import("korent");

test "Hub join and leave tracks room membership" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var hub = korent.WsHub.init(io, allocator);
    defer hub.deinit();

    var dummy1: korent.WsConn = undefined;
    var dummy2: korent.WsConn = undefined;

    try hub.join("lobby", &dummy1);
    try hub.join("lobby", &dummy2);
    try std.testing.expectEqual(@as(usize, 2), hub.roomCount("lobby"));

    hub.leave("lobby", &dummy1);
    try std.testing.expectEqual(@as(usize, 1), hub.roomCount("lobby"));

    hub.leave("lobby", &dummy2);
    try std.testing.expectEqual(@as(usize, 0), hub.roomCount("lobby"));
}

test "SSE Stream formats multi-line events and sends text/event-stream" {
    const allocator = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();

    var stream = korent.sse.Stream.init(arena_state.allocator());
    try stream.send(.{ .id = "1", .event = "token", .data = "hello\nworld" });

    try std.testing.expectEqualStrings(
        "id: 1\nevent: token\ndata: hello\ndata: world\n\n",
        stream.bytes(),
    );
}

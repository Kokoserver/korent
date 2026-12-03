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

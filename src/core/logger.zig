const std = @import("std");

/// Structured one-line JSON logger compatible with `std.Options.logFn` in Zig 0.16.0.
pub fn jsonLogFn(
    comptime level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    const io = std.Options.debug_io;
    const prev = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(prev);

    const ts = std.Io.Clock.real.now(io).toSeconds();
    var buffer: [256]u8 = undefined;
    const w = std.debug.lockStderr(&buffer).terminal().writer;
    defer std.debug.unlockStderr();

    formatJsonLog(w, ts, level, scope, format, args) catch {};
}

pub fn formatJsonLog(
    w: *std.Io.Writer,
    ts: i64,
    comptime level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) std.Io.Writer.Error!void {
    try w.print(
        "{{\"ts\":{d},\"level\":\"{s}\",\"scope\":\"{s}\",\"msg\":\"",
        .{ ts, @tagName(level), @tagName(scope) },
    );
    try w.print(format, args);
    try w.writeAll("\"}\n");
}

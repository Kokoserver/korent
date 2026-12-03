//! Zero-allocation structured JSON logger for `std.Options.logFn`.
//! Emits properly JSON-escaped one-line records to stderr to prevent log injection.

const std = @import("std");

/// Drop-in `std.Options.logFn` that writes structured JSON lines to stderr.
pub fn jsonLogFn(
    comptime level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    // Step 1: Block cancellation while holding the global stderr lock.
    const io = std.Options.debug_io;
    const prev = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(prev);

    // Step 2: Capture current Unix timestamp and lock stderr with a stack buffer.
    const ts = std.Io.Clock.real.now(io).toSeconds();
    var buffer: [256]u8 = undefined;
    const w = std.debug.lockStderr(&buffer).terminal().writer;
    defer std.debug.unlockStderr();

    // Step 3: Format and emit the JSON-escaped log line.
    formatJsonLog(w, ts, level, scope, format, args) catch {};
}

/// Formats a single JSON log record into `w`, escaping special characters in the message.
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

    var msg_buf: [2048]u8 = undefined;
    var fbs = std.Io.Writer.fixed(&msg_buf);
    fbs.print(format, args) catch {};
    try writeJsonEscaped(w, fbs.buffered());

    try w.writeAll("\"}\n");
}

fn writeJsonEscaped(w: *std.Io.Writer, bytes: []const u8) std.Io.Writer.Error!void {
    for (bytes) |c| {
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => if (c < 0x20) {
                try w.print("\\u{x:0>4}", .{c});
            } else {
                try w.writeByte(c);
            },
        }
    }
}

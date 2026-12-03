//! Zero-allocation structured JSON logger for `std.Options.logFn`.
//! Emits one-line JSON records to stderr for log aggregators (Loki, Datadog, journalctl).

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

    // Step 3: Format and emit the JSON line.
    formatJsonLog(w, ts, level, scope, format, args) catch {};
}

/// Formats a single JSON log record into any `std.Io.Writer`.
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

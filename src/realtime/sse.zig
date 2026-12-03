//! Server-Sent Events (SSE) builder for `text/event-stream` responses.
//! Safely formats multi-line `data:` frames for AI token streaming and live updates.

const std = @import("std");

/// Single Server-Sent Event frame.
pub const Event = struct {
    event: ?[]const u8 = null,
    id: ?[]const u8 = null,
    retry_ms: ?u64 = null,
    data: []const u8,
};

/// Accumulates SSE frames into a valid `text/event-stream` payload.
pub const Stream = struct {
    allocator: std.mem.Allocator,
    buf: std.ArrayList(u8) = .empty,

    /// Initializes a new SSE buffer backed by `allocator` (typically `ctx.arena`).
    pub fn init(allocator: std.mem.Allocator) Stream {
        return .{ .allocator = allocator };
    }

    /// Appends one SSE event frame, splitting multi-line `data` across `data: ` lines.
    pub fn send(self: *Stream, ev: Event) !void {
        if (ev.id) |id| {
            try self.buf.appendSlice(self.allocator, "id: ");
            try self.buf.appendSlice(self.allocator, id);
            try self.buf.append(self.allocator, '\n');
        }
        if (ev.event) |name| {
            try self.buf.appendSlice(self.allocator, "event: ");
            try self.buf.appendSlice(self.allocator, name);
            try self.buf.append(self.allocator, '\n');
        }
        if (ev.retry_ms) |ms| {
            var tmp: [32]u8 = undefined;
            const line = std.fmt.bufPrint(&tmp, "retry: {d}\n", .{ms}) catch unreachable;
            try self.buf.appendSlice(self.allocator, line);
        }

        var lines = std.mem.splitScalar(u8, ev.data, '\n');
        while (lines.next()) |line| {
            const clean = std.mem.trimEnd(u8, line, "\r");
            try self.buf.appendSlice(self.allocator, "data: ");
            try self.buf.appendSlice(self.allocator, clean);
            try self.buf.append(self.allocator, '\n');
        }
        try self.buf.append(self.allocator, '\n');
    }

    /// Returns the accumulated `text/event-stream` bytes.
    pub fn bytes(self: *const Stream) []const u8 {
        return self.buf.items;
    }
};

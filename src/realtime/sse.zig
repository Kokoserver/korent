//! Server-Sent Events (SSE) builder for `text/event-stream` responses.
//! Safely formats multi-line `data:` frames for AI token streaming and live updates.
//!
//! Zig 0.16.0 learning references:
//! - `std.ArrayList.ensureUnusedCapacity`:
//!   https://ziglang.org/documentation/0.16.0/std/#std.array_list.ArrayList
//!
//! Assumptions & invariants:
//! - `id` and `event` header fields MUST NOT contain `\r` or `\n` (rejected with
//!   `error.InvalidSseField`) to prevent SSE frame-splitting injection attacks.
//! - Multi-line `data` payloads are split on `\n` (trimming trailing `\r`) and emitted as
//!   individual `data: ` lines inside a single event block.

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
            if (std.mem.indexOfAny(u8, id, "\r\n") != null) return error.InvalidSseField;
        }
        if (ev.event) |name| {
            if (std.mem.indexOfAny(u8, name, "\r\n") != null) return error.InvalidSseField;
        }

        const est_len = (if (ev.id) |id| id.len + 5 else 0) +
            (if (ev.event) |name| name.len + 8 else 0) +
            (if (ev.retry_ms != null) @as(usize, 28) else 0) +
            ev.data.len + 16;
        try self.buf.ensureUnusedCapacity(self.allocator, est_len);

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

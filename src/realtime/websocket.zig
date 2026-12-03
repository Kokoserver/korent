//! Realtime WebSocket room `Hub` and `http.zig` `WebsocketHandler` (`Client`).
//! Tracks room membership behind `std.Io.Mutex` and broadcasts messages to room subscribers.

const std = @import("std");
const httpz = @import("httpz");
const ws = httpz.websocket;

pub const OnMessageFn = *const fn (hub: *Hub, room: []const u8, conn: *ws.Conn, data: []const u8) anyerror!void;

pub const Hub = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    mutex: std.Io.Mutex = .init,
    rooms: std.StringHashMap(std.ArrayList(*ws.Conn)),

    pub fn init(io: std.Io, allocator: std.mem.Allocator) Hub {
        return .{
            .io = io,
            .allocator = allocator,
            .rooms = std.StringHashMap(std.ArrayList(*ws.Conn)).init(allocator),
        };
    }

    pub fn deinit(self: *Hub) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        var it = self.rooms.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            entry.value_ptr.deinit(self.allocator);
        }
        self.rooms.deinit();
    }

    pub fn join(self: *Hub, room: []const u8, conn: *ws.Conn) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const gop = try self.rooms.getOrPut(room);
        if (!gop.found_existing) {
            gop.key_ptr.* = try self.allocator.dupe(u8, room);
            gop.value_ptr.* = .empty;
        }
        try gop.value_ptr.append(self.allocator, conn);
    }

    pub fn leave(self: *Hub, room: []const u8, conn: *ws.Conn) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        if (self.rooms.getPtr(room)) |list| {
            for (list.items, 0..) |c, i| {
                if (c == conn) {
                    _ = list.swapRemove(i);
                    break;
                }
            }
            // Remove empty room entries to prevent unbounded memory growth from transient rooms.
            if (list.items.len == 0) {
                if (self.rooms.fetchRemove(room)) |removed| {
                    var rem_list = removed.value;
                    rem_list.deinit(self.allocator);
                    self.allocator.free(removed.key);
                }
            }
        }
    }

    /// Broadcasts a text message to every client in `room` (optionally skipping the sender).
    pub fn broadcast(self: *Hub, room: []const u8, message: []const u8, exclude: ?*ws.Conn) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const list = self.rooms.get(room) orelse return;
        for (list.items) |conn| {
            if (exclude != null and conn == exclude.?) continue;
            conn.write(message) catch {};
        }
    }

    pub fn roomCount(self: *Hub, room: []const u8) usize {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const list = self.rooms.get(room) orelse return 0;
        return list.items.len;
    }
};

pub const Client = struct {
    conn: *ws.Conn,
    hub: *Hub,
    room: []const u8,
    on_message: OnMessageFn,

    pub const Context = struct {
        hub: *Hub,
        room: []const u8,
        on_message: OnMessageFn,
    };

    pub fn init(conn: *ws.Conn, ctx: *const Context) !Client {
        const room_copy = try ctx.hub.allocator.dupe(u8, ctx.room);
        errdefer ctx.hub.allocator.free(room_copy);

        try ctx.hub.join(room_copy, conn);
        return .{
            .conn = conn,
            .hub = ctx.hub,
            .room = room_copy,
            .on_message = ctx.on_message,
        };
    }

    pub fn clientMessage(self: *Client, data: []const u8) !void {
        try self.on_message(self.hub, self.room, self.conn, data);
    }

    pub fn close(self: *Client) void {
        self.hub.leave(self.room, self.conn);
        self.hub.allocator.free(self.room);
    }
};

//! Realtime WebSocket room `Hub` and `http.zig` `WebsocketHandler` (`Client`).
//! Tracks room membership behind `std.Io.Mutex` and broadcasts messages to room subscribers.
//!
//! Zig 0.16.0 learning references:
//! - `std.Io.Mutex`: https://ziglang.org/documentation/0.16.0/std/#std.Io.Mutex
//! - `std.StringHashMap`: https://ziglang.org/documentation/0.16.0/std/#std.hash_map.StringHashMap
//!
//! Assumptions & invariants (Lock Ordering & Connection Lifetime):
//! - Lock order is strictly `Hub.mutex` (map + reference count) OR `Room.mutex` (connection list),
//!   never acquiring `Hub.mutex` while holding `Room.mutex`.
//! - `Room.refs` counts 1 for the `rooms` map entry plus 1 per active caller; `releaseRoom`
//!   reclaims an empty room once `refs == 1`.
//! - `broadcast` keeps `Room.mutex` locked while calling `conn.write(message)` because `leave`
//!   (and subsequently `Client.close` destroying `*ws.Conn`) blocks on `Room.mutex`, ensuring no
//!   `*ws.Conn` is closed or freed concurrently with an in-flight write.
//! - `join` deduplicates `*ws.Conn` pointers so repeated joins cannot cause a double entry or
//!   use-after-free when a single `leave` runs on disconnect.

const std = @import("std");
const httpz = @import("httpz");
const ws = httpz.websocket;

pub const OnMessageFn = *const fn (hub: *Hub, room: []const u8, conn: *ws.Conn, data: []const u8) anyerror!void;

const Room = struct {
    mutex: std.Io.Mutex = .init,
    /// Protected by `Hub.mutex`. 1 for the map entry + 1 per active borrower.
    refs: usize = 1,
    conns: std.ArrayList(*ws.Conn) = .empty,
};

pub const Hub = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    mutex: std.Io.Mutex = .init,
    rooms: std.StringHashMap(*Room),

    pub fn init(io: std.Io, allocator: std.mem.Allocator) Hub {
        return .{
            .io = io,
            .allocator = allocator,
            .rooms = std.StringHashMap(*Room).init(allocator),
        };
    }

    pub fn deinit(self: *Hub) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        var it = self.rooms.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            entry.value_ptr.*.conns.deinit(self.allocator);
            self.allocator.destroy(entry.value_ptr.*);
        }
        self.rooms.deinit();
    }

    fn acquireRoom(self: *Hub, room: []const u8) ?*Room {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const r = self.rooms.get(room) orelse return null;
        r.refs += 1;
        return r;
    }

    fn releaseRoom(self: *Hub, room_name: []const u8, r: *Room) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        r.refs -= 1;
        // When only the map holds a reference and the room is empty, reclaim it in a single lookup.
        // Because we held a reference until the decrement above, `r` cannot have been replaced.
        if (r.refs == 1 and r.conns.items.len == 0) {
            if (self.rooms.fetchRemove(room_name)) |removed| {
                std.debug.assert(removed.value == r);
                self.allocator.free(removed.key);
                r.refs = 0;
            }
        }
        if (r.refs == 0) {
            r.conns.deinit(self.allocator);
            self.allocator.destroy(r);
        }
    }

    pub fn join(self: *Hub, room: []const u8, conn: *ws.Conn) !void {
        const r = blk: {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);

            const gop = try self.rooms.getOrPut(room);
            if (!gop.found_existing) {
                errdefer _ = self.rooms.remove(room);
                const key_copy = try self.allocator.dupe(u8, room);
                errdefer self.allocator.free(key_copy);
                const new_room = try self.allocator.create(Room);
                new_room.* = .{};
                gop.key_ptr.* = key_copy;
                gop.value_ptr.* = new_room;
            }
            gop.value_ptr.*.refs += 1;
            break :blk gop.value_ptr.*;
        };
        defer self.releaseRoom(room, r);

        r.mutex.lockUncancelable(self.io);
        defer r.mutex.unlock(self.io);
        for (r.conns.items) |existing| {
            if (existing == conn) return;
        }
        try r.conns.append(self.allocator, conn);
    }

    pub fn leave(self: *Hub, room: []const u8, conn: *ws.Conn) void {
        const r = self.acquireRoom(room) orelse return;
        defer self.releaseRoom(room, r);

        r.mutex.lockUncancelable(self.io);
        defer r.mutex.unlock(self.io);

        for (r.conns.items, 0..) |c, i| {
            if (c == conn) {
                _ = r.conns.swapRemove(i);
                break;
            }
        }
    }

    /// Broadcasts a text message to every client in `room` (optionally skipping the sender).
    /// Acquires only the target room's mutex during network writes so other rooms never stall.
    pub fn broadcast(self: *Hub, room: []const u8, message: []const u8, exclude: ?*ws.Conn) void {
        const r = self.acquireRoom(room) orelse return;
        defer self.releaseRoom(room, r);

        r.mutex.lockUncancelable(self.io);
        defer r.mutex.unlock(self.io);

        for (r.conns.items) |conn| {
            if (exclude != null and conn == exclude.?) continue;
            conn.write(message) catch {};
        }
    }

    pub fn roomCount(self: *Hub, room: []const u8) usize {
        const r = self.acquireRoom(room) orelse return 0;
        defer self.releaseRoom(room, r);

        r.mutex.lockUncancelable(self.io);
        defer r.mutex.unlock(self.io);
        return r.conns.items.len;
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

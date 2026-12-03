//! Per-request context passed to route handlers.
//! Provides ergonomic JSON/error response helpers, access to configured services
//! (DB, Storage, Redis, Jobs, WebSocket Hub), and automatic `pub const hidden` field filtering.

const std = @import("std");
const httpz = @import("httpz");
const pg = @import("pg");
const Dict = @import("../types/dict.zig").Dict;
const config = @import("config.zig");
const status_mod = @import("status.zig");
const jwt = @import("../auth/jwt.zig");
const Storage = @import("../storage/storage.zig").Storage;
const redis_mod = @import("../jobs/redis.zig");
const JobQueue = @import("../jobs/queue.zig").JobQueue;
const ws = @import("../realtime/websocket.zig");

/// Request-scoped context injected into any handler accepting `*korent.Context`.
pub const Context = struct {
    req: *httpz.Request,
    res: *httpz.Response,
    arena: std.mem.Allocator,
    io: std.Io,
    auth: ?config.AuthConfig = null,
    db: ?*pg.Pool = null,
    storage: ?Storage = null,
    redis: ?*redis_mod.Client = null,
    jobs: ?JobQueue = null,
    hub: ?*ws.Hub = null,

    /// Creates a new `Dict` backed by the per-request arena.
    pub fn dict(self: *Context) Dict {
        return Dict.init(self.arena);
    }

    /// Returns a URL path parameter by name (e.g. `:id`).
    pub fn param(self: *Context, name: []const u8) ?[]const u8 {
        return self.req.param(name);
    }

    /// Returns a request header value by lowercase name.
    pub fn header(self: *Context, name: []const u8) ?[]const u8 {
        return self.req.header(name);
    }

    /// Signs a new HS256 JWT for `sub` and `role` using the configured `AuthConfig`.
    pub fn signToken(self: *Context, sub: []const u8, role: []const u8) ![]u8 {
        const auth_cfg = self.auth orelse return error.AuthNotConfigured;
        return jwt.signForUser(self.arena, self.io, auth_cfg, sub, role);
    }

    /// Sends a `200 OK` JSON response, automatically hiding any `pub const hidden` fields.
    pub fn ok(self: *Context, value: anytype) !void {
        self.res.status = 200;
        try self.res.json(wrapPublic(value), .{});
    }

    /// Sends a `201 Created` JSON response, automatically hiding any `pub const hidden` fields.
    pub fn created(self: *Context, value: anytype) !void {
        self.res.status = 201;
        try self.res.json(wrapPublic(value), .{});
    }

    /// Sets status `204 No Content` with an empty response body.
    pub fn noContent(self: *Context) void {
        self.res.status = 204;
    }

    /// Sends a JSON response with an explicit HTTP status `code`.
    pub fn status(self: *Context, code: u16, value: anytype) !void {
        self.res.status = code;
        try self.res.json(wrapPublic(value), .{});
    }

    /// Sends a `{ "detail": message }` JSON error response.
    /// Falls back to the standard HTTP reason phrase when `message` is `null`.
    pub fn err(self: *Context, code: u16, message: ?[]const u8) !void {
        self.res.status = code;
        try self.res.json(.{ .detail = message orelse status_mod.defaultMessage(code) }, .{});
    }

    /// Alias for `err(code, message)`.
    pub fn fail(self: *Context, code: u16, message: ?[]const u8) !void {
        return self.err(code, message);
    }

    /// Sends a `400 Bad Request` JSON error response.
    pub fn badRequest(self: *Context, message: ?[]const u8) !void {
        return self.err(400, message);
    }

    /// Sends a `401 Unauthorized` JSON error response.
    pub fn unauthorized(self: *Context, message: ?[]const u8) !void {
        return self.err(401, message);
    }

    /// Sends a `403 Forbidden` JSON error response.
    pub fn forbidden(self: *Context, message: ?[]const u8) !void {
        return self.err(403, message);
    }

    /// Sends a `404 Not Found` JSON error response.
    pub fn notFound(self: *Context, message: ?[]const u8) !void {
        return self.err(404, message);
    }

    /// Sends a `409 Conflict` JSON error response.
    pub fn conflict(self: *Context, message: ?[]const u8) !void {
        return self.err(409, message);
    }

    /// Sends a `500 Internal Server Error` JSON error response.
    pub fn serverError(self: *Context, message: ?[]const u8) !void {
        return self.err(500, message);
    }
};

/// Serializer wrapper that omits fields listed in `T.hidden` during JSON encoding.
pub fn PublicView(comptime T: type) type {
    return struct {
        inner: T,

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            switch (@typeInfo(T)) {
                .@"struct" => {
                    try jw.beginObject();
                    inline for (@typeInfo(T).@"struct".fields) |f| {
                        if (!comptime isHiddenField(T, f.name)) {
                            try jw.objectField(f.name);
                            try jw.write(wrapPublic(@field(self.inner, f.name)));
                        }
                    }
                    try jw.endObject();
                },
                .pointer => |ptr| {
                    if (ptr.size == .slice and ptr.child != u8) {
                        try jw.beginArray();
                        for (self.inner) |elem| {
                            try jw.write(wrapPublic(elem));
                        }
                        try jw.endArray();
                    } else {
                        try jw.write(self.inner);
                    }
                },
                else => try jw.write(self.inner),
            }
        }
    };
}

fn isHiddenField(comptime T: type, comptime name: []const u8) bool {
    if (!@hasDecl(T, "hidden")) return false;
    inline for (T.hidden) |h| {
        if (std.mem.eql(u8, h, name)) return true;
    }
    return false;
}

fn needsPublicWrap(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct" => @hasDecl(T, "hidden"),
        .pointer => |ptr| ptr.size == .slice and ptr.child != u8 and needsPublicWrap(ptr.child),
        else => false,
    };
}

/// Wraps `value` in `PublicView` when its type (or slice element type) declares `pub const hidden`.
pub fn wrapPublic(value: anytype) if (needsPublicWrap(@TypeOf(value))) PublicView(@TypeOf(value)) else @TypeOf(value) {
    if (comptime needsPublicWrap(@TypeOf(value))) {
        return .{ .inner = value };
    }
    return value;
}

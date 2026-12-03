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

    pub fn dict(self: *Context) Dict {
        return Dict.init(self.arena);
    }

    pub fn param(self: *Context, name: []const u8) ?[]const u8 {
        return self.req.param(name);
    }

    pub fn header(self: *Context, name: []const u8) ?[]const u8 {
        return self.req.header(name);
    }

    /// Sign a new JWT for the given subject and role using the configured `AuthConfig`.
    pub fn signToken(self: *Context, sub: []const u8, role: []const u8) ![]u8 {
        const auth_cfg = self.auth orelse return error.AuthNotConfigured;
        return jwt.signForUser(self.arena, self.io, auth_cfg, sub, role);
    }

    pub fn ok(self: *Context, value: anytype) !void {
        self.res.status = 200;
        try self.res.json(wrapPublic(value), .{});
    }

    pub fn created(self: *Context, value: anytype) !void {
        self.res.status = 201;
        try self.res.json(wrapPublic(value), .{});
    }

    pub fn noContent(self: *Context) void {
        self.res.status = 204;
    }

    pub fn status(self: *Context, code: u16, value: anytype) !void {
        self.res.status = code;
        try self.res.json(wrapPublic(value), .{});
    }

    /// Return a JSON error response `{ "detail": message }` with the given HTTP status code.
    /// When `message` is `null`, falls back to the standard HTTP reason phrase (e.g. `"Not Found"`).
    pub fn err(self: *Context, code: u16, message: ?[]const u8) !void {
        self.res.status = code;
        try self.res.json(.{ .detail = message orelse status_mod.defaultMessage(code) }, .{});
    }

    pub fn fail(self: *Context, code: u16, message: ?[]const u8) !void {
        return self.err(code, message);
    }

    pub fn badRequest(self: *Context, message: ?[]const u8) !void {
        return self.err(400, message);
    }

    pub fn unauthorized(self: *Context, message: ?[]const u8) !void {
        return self.err(401, message);
    }

    pub fn forbidden(self: *Context, message: ?[]const u8) !void {
        return self.err(403, message);
    }

    pub fn notFound(self: *Context, message: ?[]const u8) !void {
        return self.err(404, message);
    }

    pub fn conflict(self: *Context, message: ?[]const u8) !void {
        return self.err(409, message);
    }

    pub fn serverError(self: *Context, message: ?[]const u8) !void {
        return self.err(500, message);
    }
};

/// Wraps a value so any struct declaring `pub const hidden = &.{ "field1", ... };`
/// automatically omits those fields during JSON serialization (including slices of structs).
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

pub fn wrapPublic(value: anytype) if (needsPublicWrap(@TypeOf(value))) PublicView(@TypeOf(value)) else @TypeOf(value) {
    if (comptime needsPublicWrap(@TypeOf(value))) {
        return .{ .inner = value };
    }
    return value;
}

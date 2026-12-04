//! In-memory `TestClient` built on `httpz.testing` for zero-socket route, middleware,
//! validation, and JWT authentication tests under `zig build test`.

const std = @import("std");
const httpz = @import("httpz");
const server = @import("../core/server.zig");
const router_mod = @import("../core/router.zig");

pub const TestResponse = struct {
    status: u16,
    body: []const u8,
};

pub const TestClient = struct {
    allocator: std.mem.Allocator,
    handler: server.Handler,

    pub fn init(allocator: std.mem.Allocator, handler: server.Handler) TestClient {
        return .{ .allocator = allocator, .handler = handler };
    }

    pub fn call(
        self: *TestClient,
        route: router_mod.Route,
        opts: struct {
            body: ?[]const u8 = null,
            auth_bearer: ?[]const u8 = null,
            cookie: ?[]const u8 = null,
            headers: []const struct { []const u8, []const u8 } = &.{},
            param_name: ?[]const u8 = null,
            param_value: ?[]const u8 = null,
            params: []const struct { []const u8, []const u8 } = &.{},
            query: []const struct { []const u8, []const u8 } = &.{},
        },
    ) !TestResponse {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();

        if (opts.body) |b| ht.body(b);
        if (opts.cookie) |c| ht.header("cookie", c);
        for (opts.headers) |kv| {
            ht.header(kv[0], kv[1]);
        }
        var auth_header_buf: ?[]u8 = null;
        defer if (auth_header_buf) |buf| self.allocator.free(buf);
        if (opts.auth_bearer) |tok| {
            auth_header_buf = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{tok});
            ht.header("authorization", auth_header_buf.?);
        }
        if (opts.param_name) |k| {
            if (opts.param_value) |v| ht.param(k, v);
        }
        for (opts.params) |kv| {
            ht.param(kv[0], kv[1]);
        }
        for (opts.query) |kv| {
            ht.query(kv[0], kv[1]);
        }

        switch (route) {
            .path => |p| try self.handler.dispatch(p.action, ht.req, ht.res),
            .include => return error.PassSingleRouteToCall,
        }

        const body = try ht.getBody();
        return .{
            .status = ht.res.status,
            .body = try self.allocator.dupe(u8, body),
        };
    }
};

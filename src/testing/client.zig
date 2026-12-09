//! In-memory `TestClient` built on `httpz.testing` for zero-socket route, middleware,
//! validation, and JWT authentication tests under `zig build test`.
//!
//! Contributor notes:
//! - `call(route, opts)` invokes a single leaf `Route` directly and returns `TestResponse`
//!   (`{ status, body }`; caller frees `res.body`).
//! - `request(routes, method, path, opts)` performs full route-tree matching across `Include`
//!   prefixes, `:param` segments, `*wildcard` segments, and `?query` strings, invokes
//!   `handler.notFound` when no route matches, and returns `FullResponse` with response
//!   headers (caller frees via `res.deinit(allocator)`).

const std = @import("std");
const httpz = @import("httpz");
const server = @import("../core/server.zig");
const router_mod = @import("../core/router.zig");

pub const TestResponse = struct {
    status: u16,
    body: []const u8,
};

pub const HeaderEntry = struct {
    name: []const u8,
    value: []const u8,
};

/// Full response returned by `TestClient.request(...)`, including response headers.
pub const FullResponse = struct {
    status: u16,
    body: []const u8,
    headers: []const HeaderEntry,

    /// Case-insensitive response header lookup (returns first matching header value).
    pub fn header(self: FullResponse, name: []const u8) ?[]const u8 {
        for (self.headers) |h| {
            if (std.ascii.eqlIgnoreCase(h.name, name)) return h.value;
        }
        return null;
    }

    /// Frees `body` and all owned header strings.
    pub fn deinit(self: FullResponse, allocator: std.mem.Allocator) void {
        allocator.free(self.body);
        for (self.headers) |h| {
            allocator.free(h.name);
            allocator.free(h.value);
        }
        allocator.free(self.headers);
    }
};

pub const RequestOpts = struct {
    body: ?[]const u8 = null,
    auth_bearer: ?[]const u8 = null,
    cookie: ?[]const u8 = null,
    headers: []const struct { []const u8, []const u8 } = &.{},
    param_name: ?[]const u8 = null,
    param_value: ?[]const u8 = null,
    params: []const struct { []const u8, []const u8 } = &.{},
    query: []const struct { []const u8, []const u8 } = &.{},
};

pub const TestClient = struct {
    allocator: std.mem.Allocator,
    handler: server.Handler,

    pub fn init(allocator: std.mem.Allocator, handler: server.Handler) TestClient {
        return .{ .allocator = allocator, .handler = handler };
    }

    /// Invokes a single leaf `Route` directly (caller frees `res.body`).
    pub fn call(self: *TestClient, route: router_mod.Route, opts: RequestOpts) !TestResponse {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();

        var auth_header_buf: ?[]u8 = null;
        defer if (auth_header_buf) |buf| self.allocator.free(buf);
        try applyOpts(self.allocator, &ht, opts, &auth_header_buf);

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

    /// Dispatches `method` + `target` (e.g. `"/api/v1/users/42?tab=posts"`) against a full
    /// `Route` tree (including `Include` prefixes, `:param` segments, and `notFound` fallback).
    /// Caller must call `res.deinit(allocator)`.
    pub fn request(
        self: *TestClient,
        routes: []const router_mod.Route,
        method: httpz.Method,
        target: []const u8,
        opts: RequestOpts,
    ) !FullResponse {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();

        ht.req.method = method;
        const q_idx = std.mem.indexOfScalar(u8, target, '?');
        const path = if (q_idx) |idx| target[0..idx] else target;
        ht.url(target);
        if (q_idx) |idx| {
            const qs = target[idx + 1 ..];
            var pairs = std.mem.splitScalar(u8, qs, '&');
            while (pairs.next()) |pair| {
                if (pair.len == 0) continue;
                if (std.mem.indexOfScalar(u8, pair, '=')) |eq| {
                    ht.query(pair[0..eq], pair[eq + 1 ..]);
                } else {
                    ht.query(pair, "");
                }
            }
        }

        var auth_header_buf: ?[]u8 = null;
        defer if (auth_header_buf) |buf| self.allocator.free(buf);
        try applyOpts(self.allocator, &ht, opts, &auth_header_buf);

        var matched_params: std.ArrayList(HeaderEntry) = .empty;
        if (try matchRoutes(ht.arena, routes, "", method, path, &matched_params)) |action| {
            for (matched_params.items) |kv| {
                ht.param(kv.name, kv.value);
            }
            self.handler.dispatch(action, ht.req, ht.res) catch |err| {
                self.handler.uncaughtError(ht.req, ht.res, err);
            };
        } else {
            try self.handler.notFound(ht.req, ht.res);
        }

        const body = try ht.getBody();
        const body_copy = try self.allocator.dupe(u8, body);
        errdefer self.allocator.free(body_copy);

        const hdrs = try collectHeaders(self.allocator, &ht.res.headers);
        return .{
            .status = ht.res.status,
            .body = body_copy,
            .headers = hdrs,
        };
    }
};

fn applyOpts(
    allocator: std.mem.Allocator,
    ht: *httpz.testing.Testing,
    opts: RequestOpts,
    auth_header_buf: *?[]u8,
) !void {
    if (opts.body) |b| ht.body(b);
    if (opts.cookie) |c| ht.header("cookie", c);
    for (opts.headers) |kv| ht.header(kv[0], kv[1]);
    if (opts.auth_bearer) |tok| {
        auth_header_buf.* = try std.fmt.allocPrint(allocator, "Bearer {s}", .{tok});
        ht.header("authorization", auth_header_buf.*.?);
    }
    if (opts.param_name) |k| {
        if (opts.param_value) |v| ht.param(k, v);
    }
    for (opts.params) |kv| ht.param(kv[0], kv[1]);
    for (opts.query) |kv| ht.query(kv[0], kv[1]);
}

fn collectHeaders(allocator: std.mem.Allocator, headers: anytype) ![]const HeaderEntry {
    const count = headers.len;
    const out = try allocator.alloc(HeaderEntry, count);
    var initialized: usize = 0;
    errdefer {
        for (out[0..initialized]) |h| {
            allocator.free(h.name);
            allocator.free(h.value);
        }
        allocator.free(out);
    }
    for (0..count) |i| {
        const name = try allocator.dupe(u8, headers.keys[i]);
        errdefer allocator.free(name);
        const value = try allocator.dupe(u8, headers.values[i]);
        out[i] = .{ .name = name, .value = value };
        initialized += 1;
    }
    return out;
}

fn matchRoutes(
    arena: std.mem.Allocator,
    routes: []const router_mod.Route,
    prefix: []const u8,
    method: httpz.Method,
    path: []const u8,
    params_out: *std.ArrayList(HeaderEntry),
) !?router_mod.ActionFn {
    for (routes) |route| {
        switch (route) {
            .path => |p| {
                if (p.method != method) continue;
                const full = if (prefix.len == 0)
                    p.pattern
                else
                    try std.fmt.allocPrint(arena, "{s}{s}", .{ prefix, p.pattern });

                params_out.clearRetainingCapacity();
                if (try matchPattern(arena, full, path, params_out)) {
                    return p.action;
                }
            },
            .include => |inc| {
                const next = if (prefix.len == 0)
                    inc.prefix
                else
                    try std.fmt.allocPrint(arena, "{s}{s}", .{ prefix, inc.prefix });

                if (try matchRoutes(arena, inc.routes, next, method, path, params_out)) |action| {
                    return action;
                }
            },
        }
    }
    return null;
}

fn matchPattern(
    allocator: std.mem.Allocator,
    pattern: []const u8,
    path: []const u8,
    params_out: *std.ArrayList(HeaderEntry),
) !bool {
    var pat_it = std.mem.splitScalar(u8, std.mem.trim(u8, pattern, "/"), '/');
    var path_it = std.mem.splitScalar(u8, std.mem.trim(u8, path, "/"), '/');

    if (std.mem.eql(u8, pattern, "/") and std.mem.eql(u8, path, "/")) return true;

    while (true) {
        const p_seg = pat_it.next();
        const u_seg = path_it.next();

        if (p_seg == null and u_seg == null) return true;
        if (p_seg == null) return false;

        const ps = p_seg.?;
        if (ps.len > 1 and ps[0] == '*') {
            const rest = if (u_seg) |us| blk: {
                const start = @intFromPtr(us.ptr) - @intFromPtr(path.ptr);
                break :blk path[start..];
            } else "";
            try params_out.append(allocator, .{ .name = ps[1..], .value = rest });
            return true;
        }
        if (u_seg == null) return false;
        const us = u_seg.?;
        if (ps.len > 1 and ps[0] == ':') {
            try params_out.append(allocator, .{ .name = ps[1..], .value = us });
        } else if (!std.mem.eql(u8, ps, us)) {
            return false;
        }
    }
}

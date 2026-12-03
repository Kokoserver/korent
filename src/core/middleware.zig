//! Pre-handler HTTP middleware pipeline.
//! Attaches sanitized `X-Request-ID`, baseline security headers, optional CORS preflight,
//! and optional Redis-backed rate limiting before any route action runs.

const std = @import("std");
const httpz = @import("httpz");
const config = @import("config.zig");
const Context = @import("context.zig").Context;
const redis = @import("../jobs/redis.zig");
const Uuid = @import("../types/uuid.zig").Uuid;

/// Validates an incoming `X-Request-ID` header to prevent CRLF/header injection and oversized values.
pub fn isSafeRequestId(id: []const u8) bool {
    if (id.len == 0 or id.len > 128) return false;
    for (id) |c| {
        if (c < 0x21 or c > 0x7e) return false;
    }
    return true;
}

/// Executes built-in middleware before a route action.
/// Returns `false` if middleware already wrote a response (such as `204` CORS preflight or `429`).
pub fn beforeRequest(
    io: std.Io,
    req: *httpz.Request,
    res: *httpz.Response,
    cors_cfg: ?config.CorsConfig,
    rl_cfg: ?config.RateLimitConfig,
    redis_client: ?*redis.Client,
) !bool {
    // Step 1: Reuse incoming X-Request-ID only if safe; otherwise mint a fresh UUIDv4.
    const req_id = blk: {
        if (req.header("x-request-id")) |incoming| {
            if (isSafeRequestId(incoming)) break :blk incoming;
        }
        const uuid = Uuid.v4(io);
        var stack_buf: [36]u8 = undefined;
        break :blk try req.arena.dupe(u8, uuid.toString(&stack_buf));
    };
    res.header("X-Request-ID", req_id);

    // Step 2: Apply baseline OWASP security headers to every response.
    res.header("X-Content-Type-Options", "nosniff");
    res.header("X-Frame-Options", "DENY");
    res.header("Referrer-Policy", "no-referrer");

    // Step 3: Apply CORS headers and short-circuit OPTIONS preflight requests.
    if (cors_cfg) |c| {
        const resolved_origin: ?[]const u8 = blk: {
            if (c.allow_origins.len > 0) {
                const req_origin = req.header("origin") orelse break :blk null;
                for (c.allow_origins) |allowed| {
                    if (std.mem.eql(u8, req_origin, allowed)) break :blk req_origin;
                }
                break :blk null;
            }
            break :blk c.allow_origin;
        };

        if (resolved_origin) |orig| {
            res.header("Access-Control-Allow-Origin", orig);
            if (c.allow_origins.len > 0) {
                res.header("Vary", "Origin");
            }
            if (c.allow_credentials and !std.mem.eql(u8, orig, "*")) {
                res.header("Access-Control-Allow-Credentials", "true");
            }
        }
        res.header("Access-Control-Allow-Methods", c.allow_methods);
        res.header("Access-Control-Allow-Headers", c.allow_headers);
        res.header("Access-Control-Max-Age", c.max_age);

        if (req.method == .OPTIONS) {
            res.status = 204;
            return false;
        }
    }

    // Step 4: Enforce fixed-window Redis rate limiting per socket peer.
    if (rl_cfg) |rl| {
        const rc = redis_client orelse {
            res.status = 503;
            try res.json(.{ .detail = "Rate limiting is unavailable" }, .{});
            return false;
        };
        var client_address = req.address;
        client_address.setPort(0);
        const key = try std.fmt.allocPrint(req.arena, "rl:{f}", .{client_address});
        const count = rc.incrWithExpiry(req.arena, key, rl.window_seconds) catch {
            res.status = 503;
            try res.json(.{ .detail = "Rate limiting is unavailable" }, .{});
            return false;
        };

        if (count > rl.max_requests) {
            res.status = 429;
            try res.json(.{ .detail = "Too Many Requests" }, .{});
            return false;
        }
    }

    return true;
}

/// Origin-based CSRF protection middleware for cookie-authenticated SPAs (SvelteKit, Next.js, Vite).
/// Allows safe methods (`GET`, `HEAD`, `OPTIONS`) and verifies `Origin`/`Referer` on state-changing
/// requests (`POST`, `PUT`, `PATCH`, `DELETE`) against `allowed_origins`.
pub fn csrfProtect(comptime allowed_origins: []const []const u8) config.MiddlewareFn {
    return struct {
        fn run(ctx: *Context) anyerror!bool {
            switch (ctx.req.method) {
                .GET, .HEAD, .OPTIONS => return true,
                else => {},
            }

            if (ctx.header("origin")) |origin| {
                for (allowed_origins) |allowed| {
                    if (std.mem.eql(u8, origin, allowed)) return true;
                }
                try ctx.forbidden("CSRF origin check failed");
                return false;
            }

            if (ctx.header("referer")) |referer| {
                for (allowed_origins) |allowed| {
                    if (std.mem.eql(u8, referer, allowed)) return true;
                    if (std.mem.startsWith(u8, referer, allowed) and
                        referer.len > allowed.len and referer[allowed.len] == '/')
                    {
                        return true;
                    }
                }
                try ctx.forbidden("CSRF referer check failed");
                return false;
            }

            // If a browser sent a Cookie without Origin/Referer on a mutating request, block it.
            // Pure non-browser API clients (no Cookie header, e.g. curl with Bearer token) pass through.
            if (ctx.header("cookie") != null) {
                try ctx.forbidden("Missing Origin header on cookie-authenticated request");
                return false;
            }
            return true;
        }
    }.run;
}

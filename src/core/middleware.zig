//! Pre-handler HTTP middleware pipeline.
//! Attaches sanitized `X-Request-ID`, baseline security headers, optional CORS preflight,
//! and optional Redis-backed rate limiting before any route action runs.

const std = @import("std");
const httpz = @import("httpz");
const config = @import("config.zig");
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
        res.header("Access-Control-Allow-Origin", c.allow_origin);
        res.header("Access-Control-Allow-Methods", c.allow_methods);
        res.header("Access-Control-Allow-Headers", c.allow_headers);
        if (c.allow_credentials) {
            res.header("Access-Control-Allow-Credentials", "true");
        }
        res.header("Access-Control-Max-Age", c.max_age);

        if (req.method == .OPTIONS) {
            res.status = 204;
            return false;
        }
    }

    // Step 4: Enforce fixed-window Redis rate limiting per client IP and path.
    if (rl_cfg) |rl| {
        if (redis_client) |rc| {
            const raw_xff = req.header("x-forwarded-for") orelse "unknown";
            const first_ip = std.mem.trim(u8, std.mem.sliceTo(raw_xff, ','), " \t");
            const ip = first_ip[0..@min(first_ip.len, 64)];
            const key = try std.fmt.allocPrint(req.arena, "rl:{s}:{s}", .{ ip, req.url.path });
            const count = rc.incrWithExpiry(req.arena, key, rl.window_seconds) catch 0;

            if (count > rl.max_requests) {
                res.status = 429;
                try res.json(.{ .detail = "Too Many Requests" }, .{});
                return false;
            }
        }
    }

    return true;
}

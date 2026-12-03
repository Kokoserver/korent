const std = @import("std");
const httpz = @import("httpz");
const config = @import("config.zig");
const redis = @import("../jobs/redis.zig");
const Uuid = @import("../types/uuid.zig").Uuid;

/// Returns `false` if the middleware already wrote a response (e.g. OPTIONS preflight or 429).
pub fn beforeRequest(
    io: std.Io,
    req: *httpz.Request,
    res: *httpz.Response,
    cors_cfg: ?config.CorsConfig,
    rl_cfg: ?config.RateLimitConfig,
    redis_client: ?*redis.Client,
) !bool {
    // 1. Request ID (reuse incoming header or mint a new UUIDv4)
    const req_id = req.header("x-request-id") orelse blk: {
        var id_bytes: [16]u8 = undefined;
        io.random(&id_bytes);
        id_bytes[6] = (id_bytes[6] & 0x0f) | 0x40;
        id_bytes[8] = (id_bytes[8] & 0x3f) | 0x80;
        const uuid = Uuid{ .bytes = id_bytes };
        var stack_buf: [36]u8 = undefined;
        break :blk try req.arena.dupe(u8, uuid.toString(&stack_buf));
    };
    res.header("X-Request-ID", req_id);

    // 2. Default security headers
    res.header("X-Content-Type-Options", "nosniff");
    res.header("X-Frame-Options", "DENY");

    // 3. CORS + OPTIONS preflight
    if (cors_cfg) |c| {
        res.header("Access-Control-Allow-Origin", c.allow_origin);
        res.header("Access-Control-Allow-Methods", c.allow_methods);
        res.header("Access-Control-Allow-Headers", c.allow_headers);
        res.header("Access-Control-Max-Age", c.max_age);

        if (req.method == .OPTIONS) {
            res.status = 204;
            return false;
        }
    }

    // 4. Redis-backed Rate Limiting (by client IP)
    if (rl_cfg) |rl| {
        if (redis_client) |rc| {
            const ip = req.header("x-forwarded-for") orelse "unknown";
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

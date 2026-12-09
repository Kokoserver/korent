//! Pre-handler HTTP middleware pipeline.
//! Attaches sanitized `X-Request-ID`, baseline security headers, optional CORS preflight,
//! optional CSRF protection, and optional Redis-backed rate limiting before any route runs.
//!
//! Contributor notes:
//! - `beforeRequest` executes on EVERY request on the hot path, so avoid unnecessary
//!   allocations (prefer stack buffers and static JSON error slices).
//! - Middleware functions follow a simple short-circuit contract: return `true` to
//!   continue to the next middleware/handler, or write the response and return `false`.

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

/// Extracts `host[:port]` from an HTTP/HTTPS `Origin` or `Referer` URL and checks
/// whether it matches the request `Host` header (ASCII case-insensitive).
pub fn originMatchesHost(origin_or_referer: []const u8, host_hdr: []const u8) bool {
    const scheme_end = std.mem.indexOf(u8, origin_or_referer, "://") orelse return false;
    const after_scheme = origin_or_referer[scheme_end + 3 ..];
    const authority = if (std.mem.indexOfAny(u8, after_scheme, "/?#")) |idx|
        after_scheme[0..idx]
    else
        after_scheme;
    if (authority.len == 0 or host_hdr.len == 0) return false;
    return std.ascii.eqlIgnoreCase(authority, host_hdr);
}

/// Thread-safe, bounded in-memory fixed-window rate limiter.
/// Automatically used by `server.run` when `Config.rate_limit` is enabled without Redis.
pub const MemoryRateLimiter = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    max_keys: usize,
    mutex: std.Io.Mutex = .init,
    buckets: std.StringHashMapUnmanaged(Bucket) = .empty,

    const Bucket = struct {
        count: u64,
        window_start: i64,
    };

    pub fn init(io: std.Io, allocator: std.mem.Allocator, max_keys: usize) MemoryRateLimiter {
        return .{
            .io = io,
            .allocator = allocator,
            .max_keys = if (max_keys == 0) 8192 else max_keys,
        };
    }

    pub fn deinit(self: *MemoryRateLimiter) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        var it = self.buckets.iterator();
        while (it.next()) |kv| self.allocator.free(kv.key_ptr.*);
        self.buckets.deinit(self.allocator);
    }

    /// Increments the fixed-window counter for `key` and returns the new request count.
    pub fn hit(self: *MemoryRateLimiter, key: []const u8, window_seconds: u64) !u64 {
        const now = std.Io.Clock.awake.now(self.io).toSeconds();
        return self.hitAt(key, window_seconds, now);
    }

    /// Deterministic version of `hit` accepting an explicit monotonic timestamp `now_sec`.
    pub fn hitAt(self: *MemoryRateLimiter, key: []const u8, window_seconds: u64, now_sec: i64) !u64 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const win: i64 = @intCast(if (window_seconds == 0) 1 else window_seconds);
        if (self.buckets.getPtr(key)) |bucket| {
            if (now_sec - bucket.window_start >= win) {
                bucket.* = .{ .count = 1, .window_start = now_sec };
                return 1;
            }
            bucket.count += 1;
            return bucket.count;
        }

        // Enforce max_keys bound: sweep expired buckets first, then evict one if still full.
        if (self.buckets.count() >= self.max_keys) {
            var to_remove: [32][]const u8 = undefined;
            var n: usize = 0;
            var it = self.buckets.iterator();
            while (it.next()) |kv| {
                if (now_sec - kv.value_ptr.window_start >= win) {
                    to_remove[n] = kv.key_ptr.*;
                    n += 1;
                    if (n == to_remove.len) break;
                }
            }
            for (to_remove[0..n]) |k| {
                if (self.buckets.fetchRemove(k)) |removed| self.allocator.free(removed.key);
            }
            if (self.buckets.count() >= self.max_keys) {
                var vit = self.buckets.iterator();
                if (vit.next()) |victim| {
                    if (self.buckets.fetchRemove(victim.key_ptr.*)) |removed| {
                        self.allocator.free(removed.key);
                    }
                }
            }
        }

        const key_copy = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(key_copy);
        try self.buckets.put(self.allocator, key_copy, .{ .count = 1, .window_start = now_sec });
        return 1;
    }
};

/// Resolves the client IP key for rate limiting.
/// When `trust_proxy` is `true`, honors the first hop of `X-Forwarded-For` or `X-Real-IP`.
pub fn resolveClientIp(req: *httpz.Request, trust_proxy: bool, buf: *[64]u8) []const u8 {
    if (trust_proxy) {
        if (req.header("x-forwarded-for")) |xff| {
            const first = if (std.mem.indexOfScalar(u8, xff, ',')) |idx| xff[0..idx] else xff;
            const trimmed = std.mem.trim(u8, first, " \t");
            if (trimmed.len > 0 and trimmed.len <= 45 and isSafeRequestId(trimmed)) {
                return trimmed;
            }
        }
        if (req.header("x-real-ip")) |real_ip| {
            const trimmed = std.mem.trim(u8, real_ip, " \t");
            if (trimmed.len > 0 and trimmed.len <= 45 and isSafeRequestId(trimmed)) {
                return trimmed;
            }
        }
    }
    var client_address = req.address;
    client_address.setPort(0);
    return std.fmt.bufPrint(buf, "{f}", .{client_address}) catch "unknown";
}

/// Executes built-in middleware before a route action.
/// Returns `false` if middleware already wrote a response (such as `204` CORS preflight, `403` CSRF, or `429`).
pub fn beforeRequest(
    io: std.Io,
    req: *httpz.Request,
    res: *httpz.Response,
    cors_cfg: ?config.CorsConfig,
    csrf_cfg: ?config.CsrfConfig,
    rl_cfg: ?config.RateLimitConfig,
    redis_client: ?*redis.Client,
    debug: bool,
) !bool {
    return beforeRequestWithLimiter(io, req, res, cors_cfg, csrf_cfg, rl_cfg, redis_client, null, debug);
}

/// Executes built-in middleware with an optional in-memory fallback rate limiter.
pub fn beforeRequestWithLimiter(
    io: std.Io,
    req: *httpz.Request,
    res: *httpz.Response,
    cors_cfg: ?config.CorsConfig,
    csrf_cfg: ?config.CsrfConfig,
    rl_cfg: ?config.RateLimitConfig,
    redis_client: ?*redis.Client,
    mem_limiter: ?*MemoryRateLimiter,
    debug: bool,
) !bool {
    // Step 1: Reuse incoming X-Request-ID only if safe; otherwise mint a fresh UUIDv4
    // directly into a 36-byte arena buffer (no intermediate stack copy).
    const req_id = blk: {
        if (req.header("x-request-id")) |incoming| {
            if (isSafeRequestId(incoming)) break :blk incoming;
        }
        const uuid = Uuid.v4(io);
        const buf = try req.arena.create([36]u8);
        break :blk uuid.toString(buf);
    };
    res.header("X-Request-ID", req_id);

    // Step 2: Apply baseline OWASP security headers to every response.
    res.header("X-Content-Type-Options", "nosniff");
    res.header("X-Frame-Options", "DENY");
    res.header("Referrer-Policy", "strict-origin-when-cross-origin");
    if (!debug) {
        res.header("Strict-Transport-Security", "max-age=31536000; includeSubDomains");
    }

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

    // Step 3.5: Enforce runtime Origin/Referer CSRF protection when configured.
    if (csrf_cfg) |csrf| {
        if (csrf.enabled) {
            const is_safe_method = switch (req.method) {
                .GET, .HEAD, .OPTIONS => true,
                else => false,
            };
            if (!is_safe_method) {
                var is_exempt = false;
                for (csrf.exempt_prefixes) |prefix| {
                    if (prefix.len > 0 and std.mem.startsWith(u8, req.url.path, prefix)) {
                        is_exempt = true;
                        break;
                    }
                }
                if (!is_exempt) {
                    const allowed_origins: []const []const u8 = if (csrf.allowed_origins.len > 0)
                        csrf.allowed_origins
                    else if (cors_cfg) |cc|
                        cc.allow_origins
                    else
                        &.{};
                    const host_hdr = req.header("host");

                    if (req.header("origin")) |origin| {
                        var ok = false;
                        for (allowed_origins) |allowed| {
                            if (std.mem.eql(u8, origin, allowed)) {
                                ok = true;
                                break;
                            }
                        }
                        if (!ok and csrf.allow_same_host) {
                            if (host_hdr) |h| {
                                if (originMatchesHost(origin, h)) ok = true;
                            }
                        }
                        if (!ok) {
                            res.status = 403;
                            res.content_type = .JSON;
                            res.body = "{\"detail\":\"CSRF origin check failed\"}";
                            return false;
                        }
                    } else if (req.header("referer")) |referer| {
                        var ok = false;
                        for (allowed_origins) |allowed| {
                            if (std.mem.eql(u8, referer, allowed) or
                                (std.mem.startsWith(u8, referer, allowed) and
                                    referer.len > allowed.len and referer[allowed.len] == '/'))
                            {
                                ok = true;
                                break;
                            }
                        }
                        if (!ok and csrf.allow_same_host) {
                            if (host_hdr) |h| {
                                if (originMatchesHost(referer, h)) ok = true;
                            }
                        }
                        if (!ok) {
                            res.status = 403;
                            res.content_type = .JSON;
                            res.body = "{\"detail\":\"CSRF referer check failed\"}";
                            return false;
                        }
                    } else if (req.header("cookie") != null) {
                        res.status = 403;
                        res.content_type = .JSON;
                        res.body = "{\"detail\":\"Missing Origin header on cookie-authenticated request\"}";
                        return false;
                    }
                }
            }
        }
    }

    // Step 4: Enforce fixed-window rate limiting (Redis primary, in-memory fallback).
    // Formats the rate-limit key (`rl:<ip>`) on the stack to avoid per-request arena allocations.
    if (rl_cfg) |rl| {
        var ip_buf: [64]u8 = undefined;
        const client_ip = resolveClientIp(req, rl.trust_proxy, &ip_buf);
        var key_buf: [72]u8 = undefined;
        const key = std.fmt.bufPrint(&key_buf, "rl:{s}", .{client_ip}) catch
            try std.fmt.allocPrint(req.arena, "rl:{s}", .{client_ip});

        const count: u64 = if (redis_client) |rc|
            rc.incrWithExpiry(req.arena, key, rl.window_seconds) catch {
                res.status = 503;
                res.content_type = .JSON;
                res.body = "{\"detail\":\"Rate limiting is unavailable\"}";
                return false;
            }
        else if (mem_limiter) |ml|
            try ml.hit(key, rl.window_seconds)
        else {
            res.status = 503;
            res.content_type = .JSON;
            res.body = "{\"detail\":\"Rate limiting is unavailable\"}";
            return false;
        };

        if (count > rl.max_requests) {
            res.status = 429;
            res.content_type = .JSON;
            res.body = "{\"detail\":\"Too Many Requests\"}";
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

/// Customizable browser security headers for `korent.securityHeaders(...)`.
pub const SecurityHeadersOpts = struct {
    content_type_options: ?[]const u8 = "nosniff",
    frame_options: ?[]const u8 = "DENY",
    referrer_policy: ?[]const u8 = "strict-origin-when-cross-origin",
    /// Applied only when `!ctx.debug` (i.e. production). Set to `null` to omit HSTS.
    hsts: ?[]const u8 = "max-age=31536000; includeSubDomains",
    content_security_policy: ?[]const u8 = null,
    permissions_policy: ?[]const u8 = null,
};

/// Middleware that sets browser security headers (`X-Content-Type-Options`, `X-Frame-Options`,
/// `Referrer-Policy`, optional `Strict-Transport-Security` when `!debug`, CSP, and Permissions-Policy).
pub fn securityHeaders(comptime opts: SecurityHeadersOpts) config.MiddlewareFn {
    return struct {
        fn run(ctx: *Context) anyerror!bool {
            if (opts.content_type_options) |v| ctx.res.header("X-Content-Type-Options", v);
            if (opts.frame_options) |v| ctx.res.header("X-Frame-Options", v);
            if (opts.referrer_policy) |v| ctx.res.header("Referrer-Policy", v);
            if (opts.hsts) |v| {
                if (!ctx.debug) ctx.res.header("Strict-Transport-Security", v);
            }
            if (opts.content_security_policy) |v| ctx.res.header("Content-Security-Policy", v);
            if (opts.permissions_policy) |v| ctx.res.header("Permissions-Policy", v);
            return true;
        }
    }.run;
}

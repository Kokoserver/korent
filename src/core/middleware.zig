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
                            try res.json(.{ .detail = "CSRF origin check failed" }, .{});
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
                            try res.json(.{ .detail = "CSRF referer check failed" }, .{});
                            return false;
                        }
                    } else if (req.header("cookie") != null) {
                        res.status = 403;
                        try res.json(.{ .detail = "Missing Origin header on cookie-authenticated request" }, .{});
                        return false;
                    }
                }
            }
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

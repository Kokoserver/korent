//! Pre-handler HTTP middleware pipeline.
//! Attaches sanitized `X-Request-ID`, baseline security headers, optional CORS preflight,
//! optional CSRF protection, and optional Redis/in-memory rate limiting before any route runs.
//!
//! Zig 0.17.0 learning references:
//! - Mutual exclusion (`std.Io.Mutex`): https://ziglang.org/documentation/0.17.0/#toc-Concurrency
//! - Compile-time closures via `comptime`: https://ziglang.org/documentation/0.17.0/#comptime
//! - `errdefer` cleanup: https://ziglang.org/documentation/0.17.0/#errdefer
//!
//! Assumptions & invariants:
//! - `beforeRequestWithLimiter` executes on EVERY request on the hot path: fixed error
//!   payloads use static JSON literals, and rate-limit keys/IPs format onto stack buffers.
//! - When no valid `X-Request-ID` header is provided, a fresh UUIDv4 is generated using the
//!   OS CSPRNG (`Uuid.v4(io)`).
//! - Rate limiting uses a **fixed window** algorithm (allowing up to 2x `max_requests` across
//!   a window boundary). When `trust_proxy == false`, the socket peer IP is used; only enable
//!   `trust_proxy = true` behind a trusted reverse proxy that strips/overwrites `X-Forwarded-For`.
//! - `MemoryRateLimiter` protects its bucket map with a single `std.Io.Mutex`; use Redis for
//!   multi-instance deployments or high-concurrency rate limiting.
//! - Middleware functions follow a short-circuit contract: return `true` to continue to the
//!   next middleware/handler, or write the response and return `false`.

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

/// Shared Origin/Referer CSRF verification used by both `beforeRequestWithLimiter` and `csrfProtect`.
/// Returns `null` when allowed, or an error detail message when blocked.
fn checkCsrfOriginAndReferer(
    req: *httpz.Request,
    allowed_origins: []const []const u8,
    allow_same_host: bool,
) ?[]const u8 {
    const host_hdr = if (allow_same_host) req.header("host") else null;

    if (req.header("origin")) |origin| {
        for (allowed_origins) |allowed| {
            if (std.mem.eql(u8, origin, allowed)) return null;
        }
        if (host_hdr) |h| {
            if (originMatchesHost(origin, h)) return null;
        }
        return "CSRF origin check failed";
    }

    if (req.header("referer")) |referer| {
        for (allowed_origins) |allowed| {
            if (std.mem.eql(u8, referer, allowed) or
                (std.mem.startsWith(u8, referer, allowed) and
                    referer.len > allowed.len and referer[allowed.len] == '/'))
            {
                return null;
            }
        }
        if (host_hdr) |h| {
            if (originMatchesHost(referer, h)) return null;
        }
        return "CSRF referer check failed";
    }

    // If a browser sent a Cookie without Origin/Referer on a mutating request, block it.
    // Pure non-browser API clients (no Cookie header, e.g. curl with Bearer token) pass through.
    if (req.header("cookie") != null) {
        return "Missing Origin header on cookie-authenticated request";
    }
    return null;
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
                    const vkey = victim.key_ptr.*;
                    self.buckets.removeByPtr(victim.key_ptr);
                    self.allocator.free(vkey);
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

    // Step 4: Enforce runtime Origin/Referer CSRF protection when configured.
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

                    if (checkCsrfOriginAndReferer(req, allowed_origins, csrf.allow_same_host)) |err_detail| {
                        res.status = 403;
                        res.content_type = .JSON;
                        res.body = if (std.mem.eql(u8, err_detail, "CSRF origin check failed"))
                            "{\"detail\":\"CSRF origin check failed\"}"
                        else if (std.mem.eql(u8, err_detail, "CSRF referer check failed"))
                            "{\"detail\":\"CSRF referer check failed\"}"
                        else
                            "{\"detail\":\"Missing Origin header on cookie-authenticated request\"}";
                        return false;
                    }
                }
            }
        }
    }

    // Step 5: Enforce fixed-window rate limiting (Redis primary, in-memory fallback).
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

            if (checkCsrfOriginAndReferer(ctx.req, allowed_origins, false)) |err_detail| {
                try ctx.forbidden(err_detail);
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

// ============================================================================
// Response Compression (zstd / gzip / deflate / optional br)
// ============================================================================

pub const zstd_codec = @import("zstd.zig");

fn parseQuality(part: []const u8, semi: ?usize) f32 {
    const idx = semi orelse return 1.0;
    const params = part[idx + 1 ..];
    var q_it = std.mem.splitScalar(u8, params, ';');
    while (q_it.next()) |raw_param| {
        const param = std.mem.trim(u8, raw_param, " \t");
        if (param.len >= 2 and (param[0] == 'q' or param[0] == 'Q') and param[1] == '=') {
            const q_val = std.mem.trim(u8, param[2..], " \t");
            const parsed = std.fmt.parseFloat(f32, q_val) catch return 0.0;
            if (parsed < 0.0) return 0.0;
            if (parsed > 1.0) return 1.0;
            return parsed;
        }
    }
    return 1.0;
}

/// Returns `true` when the `Accept-Encoding` header advertises `gzip` with a non-zero quality factor.
pub fn acceptsGzip(accept_encoding: ?[]const u8) bool {
    return encodingQuality(accept_encoding, "gzip") > 0.0;
}

/// Returns the parsed `q` weight (`0.0..1.0`) for `target` in `Accept-Encoding` (or `0.0` if absent/rejected).
pub fn encodingQuality(accept_encoding: ?[]const u8, target: []const u8) f32 {
    const hdr = accept_encoding orelse return 0.0;
    var wildcard_q: ?f32 = null;
    var parts = std.mem.splitScalar(u8, hdr, ',');
    while (parts.next()) |raw_part| {
        const part = std.mem.trim(u8, raw_part, " \t");
        if (part.len == 0) continue;

        const semi = std.mem.indexOfScalar(u8, part, ';');
        const encoding_name = std.mem.trim(u8, if (semi) |i| part[0..i] else part, " \t");
        if (std.ascii.eqlIgnoreCase(encoding_name, target)) {
            return parseQuality(part, semi);
        }
        if (std.mem.eql(u8, encoding_name, "*")) {
            wildcard_q = parseQuality(part, semi);
        }
    }
    return wildcard_q orelse 0.0;
}

/// Selects the best enabled compression encoding for `Accept-Encoding` according to RFC 9110 `q` weights,
/// breaking ties in preference order: `br` (when `brotli_encoder` is configured) > `zstd` > `gzip` > `deflate`.
pub fn negotiateEncoding(accept_encoding: ?[]const u8, cfg: config.CompressionConfig) ?config.CompressionEncoding {
    if (accept_encoding == null) return null;

    const candidates = [_]struct {
        enc: config.CompressionEncoding,
        enabled: bool,
    }{
        .{ .enc = .br, .enabled = cfg.brotli_encoder != null },
        .{ .enc = .zstd, .enabled = cfg.zstd },
        .{ .enc = .gzip, .enabled = cfg.gzip },
        .{ .enc = .deflate, .enabled = cfg.deflate },
    };

    var best_enc: ?config.CompressionEncoding = null;
    var best_q: f32 = 0.0;
    for (candidates) |c| {
        if (!c.enabled) continue;
        const q = encodingQuality(accept_encoding, c.enc.headerValue());
        if (q > best_q) {
            best_q = q;
            best_enc = c.enc;
        }
    }
    return best_enc;
}

/// Returns `true` when `ct` or a custom `Content-Type` header represents a text/compressible payload.
pub fn isCompressibleContentType(ct: ?httpz.ContentType, content_type_header: ?[]const u8) bool {
    if (ct) |known| {
        return switch (known) {
            .JSON, .HTML, .TEXT, .CSS, .JS, .XML, .SVG, .CSV => true,
            else => false,
        };
    }
    const hdr = content_type_header orelse return false;
    const semi = std.mem.indexOfScalar(u8, hdr, ';');
    const mime = std.mem.trim(u8, if (semi) |i| hdr[0..i] else hdr, " \t");
    if (mime.len >= 5 and std.ascii.eqlIgnoreCase(mime[0..5], "text/")) return true;
    if (std.ascii.eqlIgnoreCase(mime, "application/json")) return true;
    if (std.ascii.eqlIgnoreCase(mime, "application/javascript")) return true;
    if (std.ascii.eqlIgnoreCase(mime, "application/xml")) return true;
    if (mime.len >= 5 and std.ascii.eqlIgnoreCase(mime[mime.len - 5 ..], "+json")) return true;
    if (mime.len >= 4 and std.ascii.eqlIgnoreCase(mime[mime.len - 4 ..], "+xml")) return true;
    return false;
}

fn flateCompress(
    allocator: std.mem.Allocator,
    input: []const u8,
    container: std.compress.flate.Container,
    level: config.CompressionLevel,
) ![]u8 {
    const flate = std.compress.flate;
    const opts: flate.Compress.Options = switch (level) {
        .fastest => .fastest,
        .default => .default,
        .best => .best,
    };

    const comp = try allocator.create(flate.Compress);
    defer allocator.destroy(comp);
    const window_buf = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window_buf);

    var aw = try std.Io.Writer.Allocating.initCapacity(allocator, @max(input.len / 2, 128));
    errdefer aw.deinit();

    comp.* = try flate.Compress.init(&aw.writer, window_buf, container, opts);
    try comp.writer.writeAll(input);
    try comp.finish();
    try aw.writer.flush();
    return aw.toOwnedSlice();
}

/// Compresses `input` into a gzip stream owned by `allocator`.
pub fn gzipCompress(
    allocator: std.mem.Allocator,
    input: []const u8,
    level: config.CompressionLevel,
) ![]u8 {
    return flateCompress(allocator, input, .gzip, level);
}

/// Compresses `input` into a zlib/deflate stream (`Content-Encoding: deflate`) owned by `allocator`.
pub fn deflateCompress(
    allocator: std.mem.Allocator,
    input: []const u8,
    level: config.CompressionLevel,
) ![]u8 {
    return flateCompress(allocator, input, .zlib, level);
}

/// Compresses `input` into an RFC 8878 Zstandard frame (`Content-Encoding: zstd`) owned by `allocator`.
pub fn zstdCompress(
    allocator: std.mem.Allocator,
    input: []const u8,
    level: config.CompressionLevel,
) ![]u8 {
    return zstd_codec.compress(allocator, input, level);
}

fn findResponseHeader(res: *const httpz.Response, name: []const u8) ?[]const u8 {
    for (0..res.headers.len) |i| {
        if (std.ascii.eqlIgnoreCase(res.headers.keys[i], name)) {
            return res.headers.values[i];
        }
    }
    return null;
}

/// Post-action response compression hook invoked by `Handler.dispatch`.
/// Negotiates `br` (when configured) / `zstd` / `gzip` / `deflate` for eligible text/JSON/HTML responses,
/// adds `Vary: Accept-Encoding`, and skips compression if the result is not smaller.
pub fn afterRequestCompress(
    req: *httpz.Request,
    res: *httpz.Response,
    compression_cfg: ?config.CompressionConfig,
) !void {
    const cfg = compression_cfg orelse return;
    if (res.written or res.chunked or res.head or req.method == .HEAD) return;
    if (res.status < 200 or res.status == 204 or res.status == 304) return;
    if (findResponseHeader(res, "content-encoding") != null) return;

    const from_buffer = res.buffer.written().len > 0;
    const raw_body = if (from_buffer) res.buffer.written() else res.body;
    if (raw_body.len < cfg.min_bytes) return;
    if (!isCompressibleContentType(res.content_type, findResponseHeader(res, "content-type"))) return;

    // Mark Vary: Accept-Encoding for caches whenever a response is eligible for compression.
    if (findResponseHeader(res, "vary")) |existing_vary| {
        if (std.mem.indexOf(u8, existing_vary, "Accept-Encoding") == null) {
            const combined = try std.fmt.allocPrint(req.arena, "{s}, Accept-Encoding", .{existing_vary});
            res.header("vary", combined);
        }
    } else {
        res.header("vary", "Accept-Encoding");
    }

    const encoding = negotiateEncoding(req.header("accept-encoding"), cfg) orelse return;

    const compressed = switch (encoding) {
        .br => try cfg.brotli_encoder.?(req.arena, raw_body, cfg.level),
        .zstd => try zstdCompress(req.arena, raw_body, cfg.level),
        .gzip => try gzipCompress(req.arena, raw_body, cfg.level),
        .deflate => try deflateCompress(req.arena, raw_body, cfg.level),
    };
    if (compressed.len >= raw_body.len) return;

    if (from_buffer) {
        res.buffer.clearRetainingCapacity();
    }
    res.body = compressed;
    res.header("content-encoding", encoding.headerValue());
}

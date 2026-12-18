//! Per-request context passed to route handlers.
//! Provides ergonomic JSON/error response helpers, access to configured services
//! (DB, Storage, Redis, Jobs, WebSocket Hub), and automatic `pub const hidden` field filtering.
//!
//! Zig 0.17.0 learning references:
//! - Thread-local variables (`threadlocal`): https://ziglang.org/documentation/0.17.0/#Thread-Local-Variables
//! - Custom JSON serialization (`jsonStringify`): https://ziglang.org/documentation/0.17.0/std/#std.json.Stringify
//!
//! Contributor notes:
//! - **Arena lifetime**: `ctx.arena` is backed by `http.zig`'s per-request arena and is
//!   reclaimed automatically after the response is flushed. Never store pointers to
//!   `ctx.arena` allocations inside long-lived global state (such as `AppState` or `MemoryCache`).
//! - **Thread-local request user**: `active_request_user` bridges middleware (`loadUser`)
//!   and downstream handlers/templates (`ctx.user(T)`, `{user}`) without changing the
//!   `Context` layout. `Handler.dispatch` always resets it via `defer resetRequestUser()`.
//! - **PublicView**: `wrapPublic` checks at comptime (`needsPublicWrap`) whether a type
//!   (or any nested struct/slice) declares `pub const hidden` or `projection.hidden_fields_marker`;
//!   types without hidden fields pass straight through with zero wrapper overhead.

const std = @import("std");
const httpz = @import("httpz");
const db_iface = @import("../db/database.zig");
const projection = @import("../db/projection.zig");
const Dict = @import("../types/dict.zig").Dict;
const config = @import("config.zig");
const status_mod = @import("status.zig");
const xml_mod = @import("xml.zig");
const jwt = @import("../auth/jwt.zig");
const Storage = @import("../storage/storage.zig").Storage;
const redis_mod = @import("../jobs/redis.zig");
const cache_mod = @import("../cache/cache.zig");
const JobQueue = @import("../jobs/queue.zig").JobQueue;
const ws = @import("../realtime/websocket.zig");
const sse_mod = @import("../realtime/sse.zig");
const livekit_mod = @import("../realtime/livekit.zig");
const multipart_mod = @import("multipart.zig");
const session_mod = @import("session.zig");
const http_client = @import("http_client.zig");
const smtp_client = @import("smtp.zig");
const template_mod = @import("../template/engine.zig");
const template_val = @import("../template/value.zig");
const lifecycle = @import("lifecycle.zig");
const static_mod = @import("static.zig");
const errors_mod = @import("errors.zig");
const flash_mod = @import("flash.zig");
const utils_mod = @import("utils.zig");
const validation_mod = @import("../validation/fields.zig");
const observables = @import("observables.zig");

const RequestUserSlot = struct {
    ptr: ?*anyopaque = null,
    type_id: ?[]const u8 = null,
    to_template_value: ?*const fn (std.mem.Allocator, *const anyopaque) std.mem.Allocator.Error!template_val.Value = null,
};

threadlocal var active_request_user: RequestUserSlot = .{};

/// Clears the thread-local request user slot between HTTP requests.
pub fn resetRequestUser() void {
    active_request_user = .{};
}

/// Options for `Context.setCookie` (secure defaults: `HttpOnly`, `SameSite=Lax`, `Path=/`).
pub const CookieOpts = struct {
    path: []const u8 = "/",
    max_age: ?i64 = null,
    http_only: bool = true,
    secure: bool = true,
    same_site: config.SameSite = .lax,
};

/// Token pair returned by `Context.setAuthCookies` and `Context.setAuthCookiesWithPermissions`.
pub const AuthTokens = struct {
    access_token: []u8,
    refresh_token: []u8,
};

/// Request-scoped context injected into any handler accepting `*korent.Context`.
pub const Context = struct {
    req: *httpz.Request,
    res: *httpz.Response,
    arena: std.mem.Allocator,
    io: std.Io,
    debug: bool = false,
    auth: ?config.AuthConfig = null,
    db: ?db_iface.RequestDatabase = null,
    storage: ?Storage = null,
    redis: ?*redis_mod.Client = null,
    cache: ?cache_mod.Cache = null,
    jobs: ?JobQueue = null,
    hub: ?*ws.Hub = null,
    livekit: ?config.LiveKitConfig = null,
    templates: ?*const template_mod.Engine = null,
    /// Live application instance (set by the server; `null` inside bare `TestClient` unless provided).
    app: ?*lifecycle.AppState = null,
    /// Reactive observable event bus for emitting decoupled domain events (`ctx.emit`, `ctx.emitJson`).
    events: ?*observables.EventBus = null,
    /// Per-request CSRF token (populated automatically by `ctx.session()` or `ctx.setCsrfToken(...)`).
    csrf_token: ?[]const u8 = null,

    /// Emits an observable event with an optional raw/JSON payload to all matching listeners.
    /// No-op if no `EventBus` is attached.
    pub fn emit(self: *Context, event_name: []const u8, payload: []const u8) !void {
        if (self.events) |bus| {
            try bus.emitWithContext(self, event_name, payload);
        }
    }

    /// Emits an observable event with a JSON-serialized Zig value `value` to all matching listeners.
    /// No-op if no `EventBus` is attached.
    pub fn emitJson(self: *Context, event_name: []const u8, value: anytype) !void {
        if (self.events) |bus| {
            try bus.emitJsonWithContext(self, event_name, value);
        }
    }

    /// Sets the CSRF token exposed to Kora templates via `{csrf_token}` and `{! csrf_field() !}`.
    pub fn setCsrfToken(self: *Context, token: []const u8) void {
        self.csrf_token = token;
    }

    /// Returns the active CSRF token for this request, if set.
    pub fn csrfToken(self: *const Context) ?[]const u8 {
        return self.csrf_token;
    }

    /// Loads (or initializes) a server-side session backed by `ctx.cache` (`MemoryCache` or `RedisCache`)
    /// using default `SessionConfig` settings. Also populates `ctx.csrf_token` for Kora `{! csrf_field() !}`.
    pub fn session(self: *Context) !session_mod.Session {
        return self.sessionWith(.{});
    }

    /// Loads (or initializes) a server-side session backed by `ctx.cache` with custom `SessionConfig`.
    pub fn sessionWith(self: *Context, cfg: session_mod.SessionConfig) !session_mod.Session {
        const c = self.cache orelse return error.CacheNotConfigured;
        const Helper = struct {
            fn setCookieCb(
                ptr: *anyopaque,
                name: []const u8,
                val: []const u8,
                ttl: u64,
                path: []const u8,
                same_site: config.SameSite,
                secure: bool,
            ) void {
                const ctx_self: *Context = @ptrCast(@alignCast(ptr));
                ctx_self.setCookie(name, val, .{
                    .max_age = @intCast(@min(ttl, std.math.maxInt(i64))),
                    .path = path,
                    .http_only = true,
                    .secure = secure,
                    .same_site = same_site,
                }) catch {};
            }
            fn clearCookieCb(ptr: *anyopaque, name: []const u8, path: []const u8) void {
                const ctx_self: *Context = @ptrCast(@alignCast(ptr));
                ctx_self.clearCookieOpts(name, .{
                    .path = path,
                    .http_only = true,
                    .secure = !ctx_self.debug,
                }) catch {};
            }
        };
        return session_mod.Session.load(
            self.io,
            self.arena,
            c,
            cfg,
            self.cookie(cfg.cookie_name),
            self.debug,
            self,
            &self.csrf_token,
            Helper.setCookieCb,
            Helper.clearCookieCb,
        );
    }

    /// Returns typed application state attached in a lifecycle hook via `app.setState(T, ptr)`.
    pub fn appState(self: *const Context, comptime T: type) ?*T {
        const a = self.app orelse return null;
        return a.state(T);
    }

    /// Creates a new `Dict` backed by the per-request arena.
    pub fn dict(self: *Context) Dict {
        return Dict.init(self.arena);
    }

    /// Creates an arena-backed outbound HTTP client (`korent.http.Client`) for calling external APIs
    /// (Paystack, Stripe, Resend, OpenAI, webhooks, etc.).
    pub fn http(self: *Context) http_client.Client {
        if (self.app) |app| {
            if (app.http_pool) |*pool| return http_client.Client.initPooled(pool, self.arena);
        }
        return http_client.Client.init(self.io, self.arena);
    }

    /// Creates a request-scoped SMTP client for the given relay.
    pub fn smtp(self: *Context, cfg: smtp_client.Config) smtp_client.Client {
        return smtp_client.Client.init(self.io, self.arena, cfg);
    }

    /// Attaches a typed user struct (`context.user`) to the current request (allocated in `ctx.arena`).
    /// Accessible in any downstream middleware or route handler via `ctx.user(T)`, and automatically
    /// exposed to templates as `{user}` (with `pub const hidden` fields stripped).
    pub fn setUser(self: *Context, comptime T: type, value: T) !*T {
        const ptr = try self.arena.create(T);
        ptr.* = value;
        const Serializer = struct {
            fn convert(alloc: std.mem.Allocator, raw: *const anyopaque) std.mem.Allocator.Error!template_val.Value {
                const typed: *const T = @ptrCast(@alignCast(raw));
                return template_val.Value.fromPublic(alloc, typed.*);
            }
        };
        active_request_user = .{
            .ptr = @ptrCast(ptr),
            .type_id = @typeName(T),
            .to_template_value = Serializer.convert,
        };
        return ptr;
    }

    /// Retrieves the typed request user (`context.user`) attached by `loadUser(T)`, `CurrentUser(T)`, or custom middleware.
    /// Returns `null` if unauthenticated or if the stored user has a different type.
    pub fn user(_: *const Context, comptime T: type) ?*T {
        const ptr = active_request_user.ptr orelse return null;
        const tid = active_request_user.type_id orelse return null;
        if (!std.mem.eql(u8, tid, @typeName(T))) return null;
        return @ptrCast(@alignCast(ptr));
    }

    /// Returns a URL path parameter by name (e.g. `:id`).
    pub fn param(self: *Context, name: []const u8) ?[]const u8 {
        return self.req.param(name);
    }

    /// Returns a request header value by lowercase name.
    pub fn header(self: *Context, name: []const u8) ?[]const u8 {
        return self.req.header(name);
    }

    /// Reads a cookie value by name from the `Cookie` request header.
    pub fn cookie(self: *Context, name: []const u8) ?[]const u8 {
        const hdr = self.req.header("cookie") orelse return null;
        var it = std.mem.splitScalar(u8, hdr, ';');
        while (it.next()) |raw_pair| {
            const pair = std.mem.trim(u8, raw_pair, " \t");
            const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
            if (std.mem.eql(u8, pair[0..eq], name)) {
                return pair[eq + 1 ..];
            }
        }
        return null;
    }

    /// Appends a `Set-Cookie` header with secure defaults (`HttpOnly`, `Secure`, `SameSite=Lax`).
    /// Precomputes the exact header length so the entire string is assembled in one arena allocation.
    pub fn setCookie(self: *Context, name: []const u8, value: []const u8, opts: CookieOpts) !void {
        var age_buf: [32]u8 = undefined;
        const age_part: []const u8 = if (opts.max_age) |age|
            std.fmt.bufPrint(&age_buf, "; Max-Age={d}", .{age}) catch unreachable
        else
            "";
        const http_only_part: []const u8 = if (opts.http_only) "; HttpOnly" else "";
        const secure_part: []const u8 = if (opts.secure) "; Secure" else "";
        const same_site_part: []const u8 = switch (opts.same_site) {
            .strict => "; SameSite=Strict",
            .lax => "; SameSite=Lax",
            .none => "; SameSite=None",
        };

        const total_len = name.len + 1 + value.len + "; Path=".len + opts.path.len +
            age_part.len + http_only_part.len + secure_part.len + same_site_part.len;
        const out = try self.arena.alloc(u8, total_len);
        var pos: usize = 0;

        inline for (.{ name, "=", value, "; Path=", opts.path, age_part, http_only_part, secure_part, same_site_part }) |part| {
            @memcpy(out[pos .. pos + part.len], part);
            pos += part.len;
        }
        self.res.header("Set-Cookie", out);
    }

    /// Expires a cookie immediately (`Max-Age=0`) using default attributes (`Path=/`, `HttpOnly`, `Secure`, `SameSite=Lax`).
    pub fn clearCookie(self: *Context, name: []const u8) !void {
        try self.setCookie(name, "", .{ .max_age = 0 });
    }

    /// Expires a cookie immediately (`Max-Age=0`) while matching custom `CookieOpts` (e.g. `path`, `same_site`, `secure`).
    pub fn clearCookieOpts(self: *Context, name: []const u8, opts: CookieOpts) !void {
        var expired = opts;
        expired.max_age = 0;
        try self.setCookie(name, "", expired);
    }

    /// Signs an access JWT and sets it as an `HttpOnly` auth cookie using `AuthConfig` settings.
    pub fn setAuthCookie(self: *Context, sub: []const u8, role: []const u8) ![]u8 {
        const auth_cfg = self.auth orelse return error.AuthNotConfigured;
        const cookie_name = auth_cfg.cookie_name orelse return error.CookieAuthDisabled;
        const token = try jwt.signForUser(self.arena, self.io, auth_cfg, sub, role);
        try self.setCookie(cookie_name, token, .{
            .path = auth_cfg.cookie_path,
            .max_age = @intCast(auth_cfg.token_ttl_seconds),
            .http_only = true,
            .secure = auth_cfg.cookie_secure orelse true,
            .same_site = auth_cfg.cookie_same_site,
        });
        return token;
    }

    /// Signs an access JWT with permission claims and sets it as an `HttpOnly` auth cookie.
    pub fn setAuthCookieWithPermissions(
        self: *Context,
        sub: []const u8,
        role: []const u8,
        permissions: []const []const u8,
    ) ![]u8 {
        const auth_cfg = self.auth orelse return error.AuthNotConfigured;
        const cookie_name = auth_cfg.cookie_name orelse return error.CookieAuthDisabled;
        const token = try jwt.signForUserWithPermissions(self.arena, self.io, auth_cfg, sub, role, permissions);
        try self.setCookie(cookie_name, token, .{
            .path = auth_cfg.cookie_path,
            .max_age = @intCast(auth_cfg.token_ttl_seconds),
            .http_only = true,
            .secure = auth_cfg.cookie_secure orelse true,
            .same_site = auth_cfg.cookie_same_site,
        });
        return token;
    }

    /// Signs a refresh JWT and sets it as an `HttpOnly` refresh cookie using `AuthConfig` settings.
    pub fn setRefreshCookie(self: *Context, sub: []const u8, role: []const u8) ![]u8 {
        const auth_cfg = self.auth orelse return error.AuthNotConfigured;
        const token = try jwt.signRefreshToken(self.arena, self.io, auth_cfg, sub, role, auth_cfg.refresh_ttl_seconds);
        try self.setCookie(auth_cfg.refresh_cookie_name, token, .{
            .path = auth_cfg.cookie_path,
            .max_age = @intCast(auth_cfg.refresh_ttl_seconds),
            .http_only = true,
            .secure = auth_cfg.cookie_secure orelse true,
            .same_site = auth_cfg.cookie_same_site,
        });
        return token;
    }

    /// Signs a refresh JWT with permission claims and sets it as an `HttpOnly` refresh cookie.
    pub fn setRefreshCookieWithPermissions(
        self: *Context,
        sub: []const u8,
        role: []const u8,
        permissions: []const []const u8,
    ) ![]u8 {
        const auth_cfg = self.auth orelse return error.AuthNotConfigured;
        const token = try jwt.signRefreshTokenWithPermissions(
            self.arena,
            self.io,
            auth_cfg,
            sub,
            role,
            auth_cfg.refresh_ttl_seconds,
            permissions,
        );
        try self.setCookie(auth_cfg.refresh_cookie_name, token, .{
            .path = auth_cfg.cookie_path,
            .max_age = @intCast(auth_cfg.refresh_ttl_seconds),
            .http_only = true,
            .secure = auth_cfg.cookie_secure orelse true,
            .same_site = auth_cfg.cookie_same_site,
        });
        return token;
    }

    /// Verifies the refresh JWT stored in `AuthConfig.refresh_cookie_name` (including Redis revocation check).
    pub fn verifyRefreshCookie(self: *Context) !jwt.Claims {
        const auth_cfg = self.auth orelse return error.AuthNotConfigured;
        const token = self.cookie(auth_cfg.refresh_cookie_name) orelse return error.MissingRefreshCookie;
        const claims = try jwt.verifyLeaky(self.arena, self.io, auth_cfg.jwt_secret, token);
        if (!std.mem.eql(u8, claims.token_type, "refresh")) return error.InvalidRefreshToken;
        if (self.redis) |rc| {
            if (claims.jti) |jti| {
                if (try jwt.isRevoked(self.arena, rc, jti)) return error.TokenRevoked;
            }
        }
        return claims;
    }

    /// Signs both access and refresh JWTs and sets both `HttpOnly` auth cookies in one call.
    pub fn setAuthCookies(self: *Context, sub: []const u8, role: []const u8) !AuthTokens {
        const access_token = try self.setAuthCookie(sub, role);
        const refresh_token = try self.setRefreshCookie(sub, role);
        return .{
            .access_token = access_token,
            .refresh_token = refresh_token,
        };
    }

    /// Signs both access and refresh JWTs with explicit permissions and sets both `HttpOnly` auth cookies in one call.
    pub fn setAuthCookiesWithPermissions(
        self: *Context,
        sub: []const u8,
        role: []const u8,
        permissions: []const []const u8,
    ) !AuthTokens {
        const access_token = try self.setAuthCookieWithPermissions(sub, role, permissions);
        const refresh_token = try self.setRefreshCookieWithPermissions(sub, role, permissions);
        return .{
            .access_token = access_token,
            .refresh_token = refresh_token,
        };
    }

    /// Clears both the access and refresh auth cookies immediately (`Max-Age=0`).
    pub fn clearAuthCookies(self: *Context) !void {
        const auth_cfg = self.auth orelse return error.AuthNotConfigured;
        if (auth_cfg.cookie_name) |cname| {
            try self.setCookie(cname, "", .{
                .path = auth_cfg.cookie_path,
                .max_age = 0,
                .http_only = true,
                .secure = auth_cfg.cookie_secure orelse true,
                .same_site = auth_cfg.cookie_same_site,
            });
        }
        try self.setCookie(auth_cfg.refresh_cookie_name, "", .{
            .path = auth_cfg.cookie_path,
            .max_age = 0,
            .http_only = true,
            .secure = auth_cfg.cookie_secure orelse true,
            .same_site = auth_cfg.cookie_same_site,
        });
    }

    /// Signs a new HS256 access token for `sub` and `role`.
    pub fn signToken(self: *Context, sub: []const u8, role: []const u8) ![]u8 {
        const auth_cfg = self.auth orelse return error.AuthNotConfigured;
        return jwt.signForUser(self.arena, self.io, auth_cfg, sub, role);
    }

    /// Signs a new HS256 access token with explicit permission claims.
    pub fn signTokenWithPermissions(
        self: *Context,
        sub: []const u8,
        role: []const u8,
        permissions: []const []const u8,
    ) ![]u8 {
        const auth_cfg = self.auth orelse return error.AuthNotConfigured;
        return jwt.signForUserWithPermissions(self.arena, self.io, auth_cfg, sub, role, permissions);
    }

    /// Signs a long-lived HS256 refresh token for `sub` and `role`.
    pub fn signRefreshToken(self: *Context, sub: []const u8, role: []const u8, ttl_seconds: u64) ![]u8 {
        const auth_cfg = self.auth orelse return error.AuthNotConfigured;
        return jwt.signRefreshToken(self.arena, self.io, auth_cfg, sub, role, ttl_seconds);
    }

    /// Signs a refresh token with explicit permission claims.
    pub fn signRefreshTokenWithPermissions(
        self: *Context,
        sub: []const u8,
        role: []const u8,
        ttl_seconds: u64,
        permissions: []const []const u8,
    ) ![]u8 {
        const auth_cfg = self.auth orelse return error.AuthNotConfigured;
        return jwt.signRefreshTokenWithPermissions(self.arena, self.io, auth_cfg, sub, role, ttl_seconds, permissions);
    }

    /// Revokes a JWT by its `jti` in Redis until it expires.
    pub fn revokeToken(self: *Context, jti: []const u8, ttl_seconds: u64) !void {
        const rc = self.redis orelse return error.RedisNotConfigured;
        try jwt.revoke(self.arena, rc, jti, ttl_seconds);
    }

    /// Parses a `multipart/form-data` request body (up to 10 MB per file) into text fields and uploaded files.
    pub fn multipart(self: *Context) !multipart_mod.MultipartForm {
        return self.multipartWith(.{});
    }

    /// Parses a `multipart/form-data` request body with a custom per-file byte limit.
    pub fn multipartWithLimit(self: *Context, max_file_bytes: usize) !multipart_mod.MultipartForm {
        return self.multipartWith(.{ .max_file_bytes = max_file_bytes });
    }

    /// Parses a `multipart/form-data` request body with custom size, MIME type, and file extension restrictions.
    pub fn multipartWith(self: *Context, opts: multipart_mod.ParseOptions) !multipart_mod.MultipartForm {
        const ct = self.header("content-type") orelse return error.InvalidContentType;
        const body = self.req.body() orelse return error.MalformedMultipart;
        return multipart_mod.parseWithOptions(self.arena, ct, body, opts);
    }

    /// Signs a LiveKit WebRTC room token using `ctx.livekit` and `ctx.arena`.
    pub fn livekitToken(self: *Context, opts: livekit_mod.TokenOptions) ![]u8 {
        const lk = self.livekit orelse return error.LiveKitNotConfigured;
        return livekit_mod.createToken(self.arena, self.io, lk, opts);
    }

    /// Verifies an incoming LiveKit webhook request (`Authorization` JWT + SHA-256 body hash).
    pub fn verifyLivekitWebhook(self: *Context) !livekit_mod.WebhookEvent {
        const lk = self.livekit orelse return error.LiveKitNotConfigured;
        const auth_hdr = self.header("authorization") orelse return error.InvalidFormat;
        const body = self.req.body() orelse return error.InvalidBodyHash;
        return livekit_mod.verifyWebhook(self.arena, self.io, lk, auth_hdr, body);
    }

    /// Creates an arena-backed Server-Sent Events (`text/event-stream`) builder.
    pub fn sseStream(self: *Context) sse_mod.Stream {
        return sse_mod.Stream.init(self.arena);
    }

    /// Writes an SSE `Stream` response with `Content-Type: text/event-stream` and `Cache-Control: no-cache`.
    pub fn sendSse(self: *Context, stream: *const sse_mod.Stream) void {
        self.res.status = 200;
        self.res.header("Content-Type", "text/event-stream");
        self.res.header("Cache-Control", "no-cache");
        self.res.body = stream.bytes();
    }

    /// Returns `true` when the client expects JSON (`Accept: application/json`, XHR, or `/api/...`).
    pub fn wantsJson(self: *const Context) bool {
        return errors_mod.wantsJson(self.req);
    }

    /// Returns `true` when the request was initiated by HTMX (`HX-Request: true`).
    pub fn isHtmx(self: *const Context) bool {
        const hdr = self.req.header("hx-request") orelse return false;
        return std.ascii.eqlIgnoreCase(hdr, "true");
    }

    /// Laravel-style `abort(code, message)`: sends a content-negotiated error response
    /// (JSON for API clients, Kora error template or built-in HTML page for browsers)
    /// and returns `error.ResponseAlreadySent` so handlers can do `return ctx.abort(403, "Denied");`.
    pub fn abort(self: *Context, code: u16, message: ?[]const u8) error{ResponseAlreadySent} {
        errors_mod.sendError(self.req, self.res, self.templates, self.debug, code, message, null);
        return error.ResponseAlreadySent;
    }

    /// Sends a `303 See Other` redirect back to the request `Referer` path if it is on the
    /// same host (preventing open redirects), otherwise redirects to `fallback`.
    pub fn redirectBack(self: *Context, fallback: []const u8) void {
        if (self.header("referer")) |ref| {
            if (utils_mod.isSafeRedirectUrl(ref)) {
                self.redirectSeeOther(ref);
                return;
            }
            if (self.header("host")) |host_hdr| {
                if (std.mem.indexOf(u8, ref, "://")) |scheme_end| {
                    const after = ref[scheme_end + 3 ..];
                    const path_idx = std.mem.indexOfScalar(u8, after, '/');
                    const authority = if (path_idx) |idx| after[0..idx] else after;
                    if (std.ascii.eqlIgnoreCase(authority, host_hdr)) {
                        const rel = if (path_idx) |idx| after[idx..] else "/";
                        if (utils_mod.isSafeRedirectUrl(rel)) {
                            self.redirectSeeOther(rel);
                            return;
                        }
                    }
                }
            }
        }
        self.redirectSeeOther(fallback);
    }

    fn flashSecret(self: *const Context) ?[]const u8 {
        if (self.auth) |a| return a.jwt_secret;
        return null;
    }

    /// Writes a signed `korent_flash` cookie carrying flash messages, validation errors, and old input.
    pub fn setFlashBag(self: *Context, bag: flash_mod.FlashBag) !void {
        const encoded = try flash_mod.encode(self.arena, bag, self.flashSecret());
        try self.setCookie(flash_mod.cookie_name, encoded, .{
            .path = "/",
            .max_age = 300,
            .http_only = true,
            .secure = !self.debug,
            .same_site = .lax,
        });
    }

    /// Flashes a single key/message pair (e.g. `try ctx.flash("success", "Post created!")`) for the next request.
    pub fn flash(self: *Context, key: []const u8, message: []const u8) !void {
        const msgs = [_]flash_mod.KeyValue{.{ .key = key, .value = message }};
        try self.setFlashBag(.{ .messages = &msgs });
    }

    /// Convenience helper equivalent to `try ctx.flash("error", message)`.
    pub fn flashError(self: *Context, message: []const u8) !void {
        try self.flash("error", message);
    }

    /// Flashes validation errors (and optional old form values) and redirects back (`303 See Other`).
    pub fn redirectBackWithErrors(
        self: *Context,
        fallback: []const u8,
        errs: []const validation_mod.FieldError,
        old_values: []const flash_mod.KeyValue,
    ) !void {
        const err_kvs = try flash_mod.fromValidationErrors(self.arena, errs);
        try self.setFlashBag(.{
            .errors = err_kvs,
            .old = old_values,
        });
        self.redirectBack(fallback);
    }

    /// Reads and clears the incoming `korent_flash` cookie (one-time consumption).
    pub fn takeFlash(self: *Context) flash_mod.FlashBag {
        const raw = self.cookie(flash_mod.cookie_name) orelse return .{};
        const bag = flash_mod.decode(self.arena, raw, self.flashSecret());
        self.clearCookieOpts(flash_mod.cookie_name, .{
            .path = "/",
            .http_only = true,
            .secure = !self.debug,
            .same_site = .lax,
        }) catch {};
        return bag;
    }

    /// Sends a `302 Found` HTTP redirect to `location`.
    pub fn redirect(self: *Context, location: []const u8) void {
        self.redirectStatus(302, location);
    }

    /// Sends an HTTP redirect with an explicit `3xx` status `code` (e.g. `301`, `302`, `303`, `307`, `308`).
    pub fn redirectStatus(self: *Context, code: u16, location: []const u8) void {
        self.res.status = code;
        self.res.header("Location", location);
        self.res.body = "";
    }

    /// Sends a `301 Moved Permanently` HTTP redirect to `location`.
    pub fn redirectPermanent(self: *Context, location: []const u8) void {
        self.redirectStatus(301, location);
    }

    /// Sends a `303 See Other` HTTP redirect to `location` (Post-Redirect-Get pattern).
    pub fn redirectSeeOther(self: *Context, location: []const u8) void {
        self.redirectStatus(303, location);
    }

    /// Resolves a named route via `urlFor(route_name, params)` and sends a `302 Found` redirect.
    pub fn redirectTo(self: *Context, route_name: []const u8, params: anytype) !void {
        const url = try self.urlFor(route_name, params);
        self.redirect(url);
    }

    /// Streams a file from disk into the response (up to 20 MB) with automatic MIME type detection.
    /// Sets `404` if the file does not exist or is a directory.
    pub fn sendFile(self: *Context, file_path: []const u8) !void {
        const data = std.Io.Dir.cwd().readFileAlloc(self.io, file_path, self.arena, .limited(20 * 1024 * 1024)) catch |err_val| switch (err_val) {
            error.FileNotFound, error.IsDir => {
                self.res.status = 404;
                self.res.content_type = .JSON;
                self.res.body = "{\"detail\":\"File Not Found\"}";
                return;
            },
            else => return err_val,
        };
        self.res.status = 200;
        self.res.content_type = static_mod.mimeType(file_path);
        self.res.body = data;
    }

    /// Sends a file from disk as a browser attachment (`Content-Disposition: attachment; filename="..."`).
    /// Sanitizes `download_name` to prevent header/CRLF injection.
    pub fn download(self: *Context, file_path: []const u8, download_name: []const u8) !void {
        try self.sendFile(file_path);
        if (self.res.status != 200) return;

        // Sanitize filename (strip CR, LF, quotes, and path separators) before emitting header.
        const clean = try self.arena.alloc(u8, download_name.len);
        var clean_len: usize = 0;
        for (download_name) |c| {
            if (c == '\r' or c == '\n' or c == '"' or c == '\\' or c == '/' or c == 0) continue;
            clean[clean_len] = c;
            clean_len += 1;
        }
        const safe_name = if (clean_len > 0) clean[0..clean_len] else "download";
        const disp = try std.fmt.allocPrint(self.arena, "attachment; filename=\"{s}\"", .{safe_name});
        self.res.header("Content-Disposition", disp);
    }

    /// Streams a file from disk in fixed 64 KiB HTTP chunks (`Transfer-Encoding: chunked`)
    /// without buffering the entire file in `ctx.arena`. Ideal for large media/archive downloads.
    pub fn streamFile(self: *Context, file_path: []const u8) !void {
        var file = std.Io.Dir.cwd().openFile(self.io, file_path, .{}) catch |err_val| switch (err_val) {
            error.FileNotFound, error.IsDir => {
                self.res.status = 404;
                self.res.content_type = .JSON;
                self.res.body = "{\"detail\":\"File Not Found\"}";
                return;
            },
            else => return err_val,
        };
        defer file.close(self.io);

        self.res.status = 200;
        self.res.content_type = static_mod.mimeType(file_path);

        var file_buf: [4096]u8 = undefined;
        var fr = file.reader(self.io, &file_buf);
        const reader = &fr.interface;

        var chunk_buf: [64 * 1024]u8 = undefined;
        while (true) {
            const n = try reader.readSliceShort(&chunk_buf);
            if (n == 0) break;
            try self.res.chunk(chunk_buf[0..n]);
        }
    }

    /// Streams a file from disk as a chunked browser attachment (`Content-Disposition: attachment`).
    pub fn streamDownload(self: *Context, file_path: []const u8, download_name: []const u8) !void {
        const clean = try self.arena.alloc(u8, download_name.len);
        var clean_len: usize = 0;
        for (download_name) |c| {
            if (c == '\r' or c == '\n' or c == '"' or c == '\\' or c == '/' or c == 0) continue;
            clean[clean_len] = c;
            clean_len += 1;
        }
        const safe_name = if (clean_len > 0) clean[0..clean_len] else "download";
        const disp = try std.fmt.allocPrint(self.arena, "attachment; filename=\"{s}\"", .{safe_name});
        self.res.header("Content-Disposition", disp);
        try self.streamFile(file_path);
    }

    /// Streams uploaded `multipart/form-data` files directly to `dest_dir` on disk with
    /// incremental validation (`max_file_bytes`, `allowed_types`, `allowed_extensions`).
    pub fn saveMultipartTo(
        self: *Context,
        dest_dir: []const u8,
        opts: multipart_mod.StreamSaveOptions,
    ) !multipart_mod.StreamResult {
        const ct = self.header("content-type") orelse return error.MissingBoundary;
        const raw_body = self.req.body() orelse "";
        var fixed_reader = std.Io.Reader.fixed(raw_body);
        return multipart_mod.streamToDir(self.io, self.arena, ct, &fixed_reader, dest_dir, opts);
    }

    /// Sends a `200 OK` HTML response (`text/html; charset=utf-8`).
    pub fn html(self: *Context, body: []const u8) void {
        self.htmlStatus(200, body);
    }

    /// Sends an HTML response with an explicit HTTP status `code`.
    pub fn htmlStatus(self: *Context, code: u16, body: []const u8) void {
        self.res.status = code;
        self.res.content_type = .HTML;
        self.res.body = body;
    }

    /// Parses the incoming request body as XML into struct `T` using `ctx.arena`.
    pub fn parseXml(self: *Context, comptime T: type) xml_mod.ParseError!T {
        const raw = self.req.body() orelse return error.InvalidXml;
        return xml_mod.parse(T, self.arena, raw);
    }

    /// Sends a `200 OK` raw XML response (`application/xml`).
    pub fn xmlRaw(self: *Context, body: []const u8) void {
        self.xmlRawStatus(200, body);
    }

    /// Sends a raw XML response (`application/xml`) with an explicit HTTP status `code`.
    pub fn xmlRawStatus(self: *Context, code: u16, body: []const u8) void {
        self.res.status = code;
        self.res.content_type = .XML;
        self.res.body = body;
    }

    /// Serializes `value` to UTF-8 XML wrapped in `<root_tag>...</root_tag>` (stripping any
    /// `pub const hidden` fields and escaping XML entities) and sends a `200 OK` `application/xml` response.
    pub fn xml(self: *Context, root_tag: []const u8, value: anytype) !void {
        try self.xmlStatus(200, root_tag, value);
    }

    /// Serializes `value` to UTF-8 XML wrapped in `<root_tag>...</root_tag>` and sends it with HTTP status `code`.
    pub fn xmlStatus(self: *Context, code: u16, root_tag: []const u8, value: anytype) !void {
        const encoded = try xml_mod.stringify(self.arena, root_tag, value);
        self.xmlRawStatus(code, encoded);
    }

    /// Responds with XML when the client's `Accept` header prefers `application/xml` or `text/xml`,
    /// otherwise responds with JSON (`ctx.ok(value)`). Automatically adds `Vary: Accept`.
    pub fn negotiate(self: *Context, root_tag: []const u8, value: anytype) !void {
        self.res.header("vary", "Accept");
        if (self.header("accept")) |accept| {
            const wants_xml = std.mem.indexOf(u8, accept, "application/xml") != null or
                std.mem.indexOf(u8, accept, "text/xml") != null;
            const wants_json = std.mem.indexOf(u8, accept, "application/json") != null;
            if (wants_xml and !wants_json) {
                return self.xml(root_tag, value);
            }
            if (wants_xml and wants_json) {
                const xml_pos = std.mem.indexOf(u8, accept, "application/xml") orelse
                    std.mem.indexOf(u8, accept, "text/xml").?;
                const json_pos = std.mem.indexOf(u8, accept, "application/json").?;
                if (xml_pos < json_pos) {
                    return self.xml(root_tag, value);
                }
            }
        }
        try self.ok(value);
    }

    /// Resolves a named route (registered via `.name("users.show")`) to a concrete URL path.
    /// Substitutes `:param` segments and appends any extra fields as query parameters.
    pub fn urlFor(self: *Context, route_name: []const u8, params: anytype) ![]u8 {
        const eng = self.templates orelse return error.TemplatesNotConfigured;
        return eng.urlFor(self.arena, route_name, params);
    }

    /// Renders a named template configured via `Config.templates` into a `ctx.arena` string.
    /// Exact filenames win; a name ending in `.html` also resolves its `.kora.html` file, and an
    /// extensionless name tries `.kora.html` then `.kora`. Runs the configured app-context builder,
    /// then injects `user`, `is_authenticated`, and `request`; explicit fields in `data` override
    /// all defaults.
    pub fn renderToString(self: *Context, name: []const u8, data: anytype) ![]u8 {
        const eng = self.templates orelse return error.TemplatesNotConfigured;
        var template_context = template_mod.TemplateContext.init(self.arena);
        if (self.app) |app| {
            if (app.cfg.templates) |templates_cfg| {
                if (templates_cfg.context) |build_context| {
                    try build_context(app, &template_context);
                }
            }
        }

        const user_val: template_val.Value = if (active_request_user.ptr) |ptr|
            if (active_request_user.to_template_value) |conv|
                try conv(self.arena, ptr)
            else
                .null
        else
            .null;

        const flash_bag = self.takeFlash();
        const flash_fields = try kvsToTemplateFields(self.arena, flash_bag.messages);
        const error_fields = try kvsToTemplateFields(self.arena, flash_bag.errors);
        const old_fields = try kvsToTemplateFields(self.arena, flash_bag.old);

        const req_fields = [_]template_val.Field{
            .{ .key = "path", .value = .{ .string = self.req.url.path } },
            .{ .key = "method", .value = .{ .string = @tagName(self.req.method) } },
        };
        const defaults = [_]template_val.Field{
            .{ .key = "user", .value = user_val },
            .{ .key = "is_authenticated", .value = .{ .boolean = user_val != .null } },
            .{ .key = "request", .value = .{ .object = &req_fields } },
            .{ .key = "flash", .value = .{ .object = flash_fields } },
            .{ .key = "errors", .value = .{ .object = error_fields } },
            .{ .key = "old", .value = .{ .object = old_fields } },
            .{ .key = "csrf_token", .value = .{ .string = self.csrf_token orelse "" } },
        };
        const ctx_items = template_context.items();
        if (ctx_items.len == 0) {
            return eng.renderWithDefaults(self.arena, name, &defaults, data);
        }
        const merged = try self.arena.alloc(template_val.Field, ctx_items.len + defaults.len);
        @memcpy(merged[0..ctx_items.len], ctx_items);
        @memcpy(merged[ctx_items.len..], &defaults);
        return eng.renderWithDefaults(self.arena, name, merged, data);
    }

    /// Renders a named Kora template and sends it as a `200 OK` HTML response.
    pub fn render(self: *Context, name: []const u8, data: anytype) !void {
        const rendered = try self.renderToString(name, data);
        self.html(rendered);
    }

    /// Renders a named Kora template and sends it as an HTML response with status `code`.
    pub fn renderStatus(self: *Context, code: u16, name: []const u8, data: anytype) !void {
        const rendered = try self.renderToString(name, data);
        self.htmlStatus(code, rendered);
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

fn kvsToTemplateFields(allocator: std.mem.Allocator, kvs: []const flash_mod.KeyValue) std.mem.Allocator.Error![]const template_val.Field {
    if (kvs.len == 0) return &.{};
    const out = try allocator.alloc(template_val.Field, kvs.len);
    for (kvs, 0..) |kv, i| {
        out[i] = .{ .key = kv.key, .value = .{ .string = kv.value } };
    }
    return out;
}

/// Serializer wrapper that omits fields listed in `T.hidden` during JSON encoding.
pub fn PublicView(comptime T: type) type {
    return struct {
        inner: T,

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            switch (@typeInfo(T)) {
                .@"struct" => |s| {
                    try jw.beginObject();
                    inline for (s.field_names) |field_name| {
                        if (comptime !isHiddenField(T, field_name) and !std.mem.eql(u8, field_name, projection.hidden_fields_marker)) {
                            if (!isDynamicHiddenField(self.inner, field_name)) {
                                try jw.objectField(field_name);
                                try jw.write(wrapPublic(@field(self.inner, field_name)));
                            }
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
                .optional => {
                    if (self.inner) |inner| {
                        try jw.write(wrapPublic(inner));
                    } else {
                        try jw.write(null);
                    }
                },
                else => try jw.write(self.inner),
            }
        }
    };
}

fn isDynamicHiddenField(value: anytype, comptime name: []const u8) bool {
    if (comptime @hasField(@TypeOf(value), projection.hidden_fields_marker)) {
        for (@field(value, projection.hidden_fields_marker)) |hidden_name| {
            if (std.mem.eql(u8, hidden_name, name)) return true;
        }
    }
    return false;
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
        .@"struct" => |s| blk: {
            if (@hasDecl(T, "hidden") or @hasField(T, projection.hidden_fields_marker)) break :blk true;
            inline for (s.field_types) |field_type| {
                if (needsPublicWrap(field_type)) break :blk true;
            }
            break :blk false;
        },
        .optional => |optional| needsPublicWrap(optional.child),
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

//! Per-request context passed to route handlers.
//! Provides ergonomic JSON/error response helpers, access to configured services
//! (DB, Storage, Redis, Jobs, WebSocket Hub), and automatic `pub const hidden` field filtering.

const std = @import("std");
const httpz = @import("httpz");
const db_iface = @import("../db/database.zig");
const Dict = @import("../types/dict.zig").Dict;
const config = @import("config.zig");
const status_mod = @import("status.zig");
const jwt = @import("../auth/jwt.zig");
const Storage = @import("../storage/storage.zig").Storage;
const redis_mod = @import("../jobs/redis.zig");
const cache_mod = @import("../cache/cache.zig");
const JobQueue = @import("../jobs/queue.zig").JobQueue;
const ws = @import("../realtime/websocket.zig");
const sse_mod = @import("../realtime/sse.zig");
const livekit_mod = @import("../realtime/livekit.zig");
const multipart_mod = @import("multipart.zig");
const http_client = @import("http_client.zig");
const template_mod = @import("../template/engine.zig");
const template_val = @import("../template/value.zig");
const lifecycle = @import("lifecycle.zig");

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
        return http_client.Client.init(self.io, self.arena);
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
    pub fn setCookie(self: *Context, name: []const u8, value: []const u8, opts: CookieOpts) !void {
        var buf: std.ArrayList(u8) = .empty;
        try buf.appendSlice(self.arena, name);
        try buf.append(self.arena, '=');
        try buf.appendSlice(self.arena, value);
        try buf.appendSlice(self.arena, "; Path=");
        try buf.appendSlice(self.arena, opts.path);
        if (opts.max_age) |age| {
            const s = try std.fmt.allocPrint(self.arena, "; Max-Age={d}", .{age});
            try buf.appendSlice(self.arena, s);
        }
        if (opts.http_only) try buf.appendSlice(self.arena, "; HttpOnly");
        if (opts.secure) try buf.appendSlice(self.arena, "; Secure");
        try buf.appendSlice(self.arena, switch (opts.same_site) {
            .strict => "; SameSite=Strict",
            .lax => "; SameSite=Lax",
            .none => "; SameSite=None",
        });
        self.res.header("Set-Cookie", try buf.toOwnedSlice(self.arena));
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
        const claims = try jwt.verify(self.arena, self.io, auth_cfg.jwt_secret, token);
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
        return self.multipartWithLimit(10 * 1024 * 1024);
    }

    /// Parses a `multipart/form-data` request body with a custom per-file byte limit.
    pub fn multipartWithLimit(self: *Context, max_file_bytes: usize) !multipart_mod.MultipartForm {
        const ct = self.header("content-type") orelse return error.InvalidContentType;
        const body = self.req.body() orelse return error.MalformedMultipart;
        return multipart_mod.parse(self.arena, ct, body, max_file_bytes);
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

        const req_fields = [_]template_val.Field{
            .{ .key = "path", .value = .{ .string = self.req.url.path } },
            .{ .key = "method", .value = .{ .string = @tagName(self.req.method) } },
        };
        const defaults = [_]template_val.Field{
            .{ .key = "user", .value = user_val },
            .{ .key = "is_authenticated", .value = .{ .boolean = user_val != .null } },
            .{ .key = "request", .value = .{ .object = &req_fields } },
        };
        var all_defaults: std.ArrayList(template_val.Field) = .empty;
        try all_defaults.appendSlice(self.arena, template_context.items());
        try all_defaults.appendSlice(self.arena, &defaults);
        return eng.renderWithDefaults(self.arena, name, all_defaults.items, data);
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

/// Serializer wrapper that omits fields listed in `T.hidden` during JSON encoding.
pub fn PublicView(comptime T: type) type {
    return struct {
        inner: T,

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            switch (@typeInfo(T)) {
                .@"struct" => {
                    try jw.beginObject();
                    inline for (@typeInfo(T).@"struct".fields) |f| {
                        if (comptime !isHiddenField(T, f.name) and !std.mem.eql(u8, f.name, "__korent_hidden_fields")) {
                            if (!isDynamicHiddenField(self.inner, f.name)) {
                                try jw.objectField(f.name);
                                try jw.write(wrapPublic(@field(self.inner, f.name)));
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
    if (comptime @hasField(@TypeOf(value), "__korent_hidden_fields")) {
        for (@field(value, "__korent_hidden_fields")) |hidden_name| {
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
        .@"struct" => blk: {
            if (@hasDecl(T, "hidden") or @hasField(T, "__korent_hidden_fields")) break :blk true;
            inline for (@typeInfo(T).@"struct".fields) |field| {
                if (needsPublicWrap(field.type)) break :blk true;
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

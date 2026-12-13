//! Ergonomic outbound HTTP client (`korent.http` / `ctx.http()`) built on Zig 0.16.0's `std.http.Client`.
//! Supports JSON request/response helpers, query/form URL encoding, Bearer & Basic auth,
//! custom headers, reusable base-URL clients (for Paystack, Stripe, Resend, OpenAI, webhooks, etc.),
//! and automatic response size limits.
//!
//! Zig 0.16.0 learning references:
//! - `std.http.Client`: https://ziglang.org/documentation/0.16.0/std/#std.http.Client
//! - `std.Io.Writer.Allocating.toOwnedSlice`: https://ziglang.org/documentation/0.16.0/std/#std.Io.Writer.Allocating
//!
//! Assumptions & invariants:
//! - `Response.body` is owned by the caller unless `allocator` is a request arena (`ctx.arena`);
//!   when calling `deinit()` on an explicit allocator, free with `Response.deinit()`.
//! - `max_body_bytes` is checked after `fetch` finishes writing into `aw`; for untrusted
//!   multi-gigabyte streams, configure lower limits or stream directly.

const std = @import("std");
const encoding = @import("encoding.zig");

pub const Method = std.http.Method;

pub const Header = struct {
    name: []const u8,
    value: []const u8,
};

pub const QueryParam = struct {
    name: []const u8,
    value: []const u8,
};

pub const BasicAuth = struct {
    username: []const u8,
    password: []const u8,
};

pub const RequestOptions = struct {
    /// Additional HTTP request headers.
    headers: []const Header = &.{},
    /// Query parameters automatically percent-encoded and appended to the URL.
    query: []const QueryParam = &.{},
    /// Convenience `Authorization: Bearer <token>` header (overrides client-level `bearer_token`).
    bearer_token: ?[]const u8 = null,
    /// Convenience `Authorization: Basic <base64(user:pass)>` header.
    basic_auth: ?BasicAuth = null,
    /// Explicit `Content-Type` header override.
    content_type: ?[]const u8 = null,
    /// Raw request payload bytes.
    body: ?[]const u8 = null,
    /// Form fields automatically encoded as `application/x-www-form-urlencoded` when `body` is `null`.
    form: []const QueryParam = &.{},
    /// Maximum response body size in bytes (default 10 MB).
    max_body_bytes: usize = 10 * 1024 * 1024,
    /// Defaults to enabled for pooled clients and disabled for one-shot fetches.
    /// Set false to bypass the pool for this request.
    keep_alive: ?bool = null,
};

pub const Response = struct {
    status: u16,
    body: []u8,
    allocator: std.mem.Allocator,

    /// Frees the response body buffer. Optional when allocated in a per-request `ctx.arena`.
    pub fn deinit(self: *Response) void {
        self.allocator.free(self.body);
        self.body = &.{};
    }

    /// Returns `true` when `status` is in the 2xx range (`200..=299`).
    pub fn isOk(self: Response) bool {
        return self.status >= 200 and self.status < 300;
    }

    /// Returns the raw response body as a UTF-8 slice.
    pub fn text(self: Response) []const u8 {
        return self.body;
    }

    /// Parses the JSON response body into `T` using `allocator` (ideal with `ctx.arena`).
    /// Ignores unknown JSON fields by default for resilient third-party API integration.
    pub fn json(self: Response, comptime T: type, allocator: std.mem.Allocator) !T {
        return std.json.parseFromSliceLeaky(T, allocator, self.body, .{
            .ignore_unknown_fields = true,
        });
    }

    /// Parses the JSON response body into a managed `std.json.Parsed(T)` (caller calls `defer parsed.deinit()`).
    pub fn jsonManaged(self: Response, comptime T: type, allocator: std.mem.Allocator) !std.json.Parsed(T) {
        return std.json.parseFromSlice(T, allocator, self.body, .{
            .ignore_unknown_fields = true,
        });
    }
};

/// Shares outbound connections and TLS trust data between requests.
pub const Pool = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    mutex: std.Io.Mutex = .init,
    current: ?*Generation = null,
    active_requests: usize = 0,

    // Zig 0.16 uses one certificate verification time per std.http.Client.
    // Rotate the client periodically while allowing in-flight requests to finish.
    const max_age_ms = std.time.ms_per_min;
    const Generation = struct {
        client: std.http.Client,
        created_at: i64,
        requests: usize = 0,
    };

    /// Uses a thread-safe allocator for data that can outlive individual requests.
    pub fn init(io: std.Io, allocator: std.mem.Allocator) Pool {
        return .{ .io = io, .allocator = allocator };
    }

    /// Releases idle connections. All borrowers must have finished their requests.
    pub fn deinit(self: *Pool) void {
        std.debug.assert(self.active_requests == 0);
        if (self.current) |generation| self.destroy(generation);
        self.current = null;
    }

    fn acquire(self: *Pool) !*Generation {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const now = std.Io.Clock.awake.now(self.io).toMilliseconds();
        const generation = generation: {
            if (self.current) |current| {
                if (now - current.created_at < max_age_ms) break :generation current;
            }
            const fresh = try self.allocator.create(Generation);
            fresh.* = .{
                .client = .{ .io = self.io, .allocator = self.allocator },
                .created_at = now,
            };
            if (self.current) |old| {
                if (old.requests == 0) self.destroy(old);
            }
            self.current = fresh;
            break :generation fresh;
        };
        generation.requests += 1;
        self.active_requests += 1;
        return generation;
    }

    fn release(self: *Pool, generation: *Generation) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.active_requests -= 1;
        generation.requests -= 1;
        if (generation.requests == 0 and self.current != generation) self.destroy(generation);
    }

    fn destroy(self: *Pool, generation: *Generation) void {
        generation.client.deinit();
        self.allocator.destroy(generation);
    }
};

/// Outbound HTTP client with optional `base_url`, `bearer_token`, and `default_headers`.
/// Lightweight value type — chain `.withBaseUrl(...)`, `.withBearer(...)`, `.withHeaders(...)` freely.
pub const Client = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    base_url: []const u8 = "",
    bearer_token: ?[]const u8 = null,
    default_headers: []const Header = &.{},
    pool: ?*Pool = null,

    pub fn init(io: std.Io, allocator: std.mem.Allocator) Client {
        return .{ .io = io, .allocator = allocator };
    }

    /// Borrows a long-lived pool. Responses use the supplied request allocator.
    pub fn initPooled(pool: *Pool, allocator: std.mem.Allocator) Client {
        return .{ .io = pool.io, .allocator = allocator, .pool = pool };
    }

    pub fn withBaseUrl(self: Client, base_url: []const u8) Client {
        var copy = self;
        copy.base_url = base_url;
        return copy;
    }

    pub fn withBearer(self: Client, token: []const u8) Client {
        var copy = self;
        copy.bearer_token = token;
        return copy;
    }

    pub fn withHeaders(self: Client, headers: []const Header) Client {
        var copy = self;
        copy.default_headers = headers;
        return copy;
    }

    pub fn request(self: Client, method: Method, url: []const u8, opts: RequestOptions) !Response {
        const full_url = try buildUrl(self.allocator, self.base_url, url, opts.query);
        defer self.allocator.free(full_url);

        var form_buf: ?[]u8 = null;
        defer if (form_buf) |b| self.allocator.free(b);

        var payload = opts.body;
        var content_type = opts.content_type;
        if (payload == null and opts.form.len > 0) {
            form_buf = try encodeForm(self.allocator, opts.form);
            payload = form_buf.?;
            if (content_type == null) content_type = "application/x-www-form-urlencoded";
        }

        var extra_headers: std.ArrayList(std.http.Header) = .empty;
        defer extra_headers.deinit(self.allocator);

        var auth_header_buf: ?[]u8 = null;
        defer if (auth_header_buf) |b| self.allocator.free(b);

        if (opts.basic_auth) |ba| {
            auth_header_buf = try formatBasicAuth(self.allocator, ba.username, ba.password);
        } else if (opts.bearer_token orelse self.bearer_token) |tok| {
            auth_header_buf = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{tok});
        }

        for (self.default_headers) |h| {
            try extra_headers.append(self.allocator, .{ .name = h.name, .value = h.value });
        }
        for (opts.headers) |h| {
            try extra_headers.append(self.allocator, .{ .name = h.name, .value = h.value });
        }

        var local_client: std.http.Client = .{
            .allocator = self.allocator,
            .io = self.io,
        };
        defer local_client.deinit();
        const keep_alive = opts.keep_alive orelse (self.pool != null);
        const lease = if (keep_alive and self.pool != null) try self.pool.?.acquire() else null;
        defer if (lease) |generation| self.pool.?.release(generation);
        const std_client = if (lease) |generation| &generation.client else &local_client;

        var aw: std.Io.Writer.Allocating = .init(self.allocator);
        defer aw.deinit();

        var fetch_headers: std.http.Client.Request.Headers = .{};
        if (content_type) |ct| {
            fetch_headers.content_type = .{ .override = ct };
        }
        if (auth_header_buf) |ah| {
            fetch_headers.authorization = .{ .override = ah };
        }

        var fetch_options: std.http.Client.FetchOptions = .{
            .location = .{ .url = full_url },
            .method = method,
            .payload = payload,
            .headers = fetch_headers,
            .extra_headers = extra_headers.items,
            .response_writer = &aw.writer,
            .keep_alive = keep_alive,
        };
        const res = std_client.fetch(fetch_options) catch |err| retry: {
            if (lease == null or payload != null or (method != .GET and method != .HEAD) or
                aw.written().len != 0 or
                (err != error.HttpConnectionClosing and err != error.ReadFailed and err != error.WriteFailed))
            {
                return err;
            }
            // An upstream may close an idle persistent connection without notice.
            try self.io.checkCancel();
            fetch_options.keep_alive = false;
            break :retry try local_client.fetch(fetch_options);
        };

        if (aw.written().len > opts.max_body_bytes) return error.ResponseBodyTooLarge;

        return .{
            .status = @intFromEnum(res.status),
            .body = try aw.toOwnedSlice(),
            .allocator = self.allocator,
        };
    }

    pub fn get(self: Client, url: []const u8, opts: RequestOptions) !Response {
        return self.request(.GET, url, opts);
    }

    pub fn post(self: Client, url: []const u8, opts: RequestOptions) !Response {
        return self.request(.POST, url, opts);
    }

    pub fn put(self: Client, url: []const u8, opts: RequestOptions) !Response {
        return self.request(.PUT, url, opts);
    }

    pub fn patch(self: Client, url: []const u8, opts: RequestOptions) !Response {
        return self.request(.PATCH, url, opts);
    }

    pub fn delete(self: Client, url: []const u8, opts: RequestOptions) !Response {
        return self.request(.DELETE, url, opts);
    }

    /// Serializes `payload` as JSON, sets `Content-Type: application/json`, and sends a `POST` request.
    pub fn postJson(self: Client, url: []const u8, payload: anytype, opts: RequestOptions) !Response {
        return self.sendJson(.POST, url, payload, opts);
    }

    /// Serializes `payload` as JSON, sets `Content-Type: application/json`, and sends a `PUT` request.
    pub fn putJson(self: Client, url: []const u8, payload: anytype, opts: RequestOptions) !Response {
        return self.sendJson(.PUT, url, payload, opts);
    }

    /// Serializes `payload` as JSON, sets `Content-Type: application/json`, and sends a `PATCH` request.
    pub fn patchJson(self: Client, url: []const u8, payload: anytype, opts: RequestOptions) !Response {
        return self.sendJson(.PATCH, url, payload, opts);
    }

    fn sendJson(self: Client, method: Method, url: []const u8, payload: anytype, opts: RequestOptions) !Response {
        const json_body = try std.json.Stringify.valueAlloc(self.allocator, payload, .{});
        defer self.allocator.free(json_body);

        var merged = opts;
        merged.body = json_body;
        if (merged.content_type == null) merged.content_type = "application/json";
        return self.request(method, url, merged);
    }
};

// ============================================================================
// Top-level one-shot helpers
// ============================================================================

pub fn request(io: std.Io, allocator: std.mem.Allocator, method: Method, url: []const u8, opts: RequestOptions) !Response {
    return Client.init(io, allocator).request(method, url, opts);
}

pub fn get(io: std.Io, allocator: std.mem.Allocator, url: []const u8, opts: RequestOptions) !Response {
    return Client.init(io, allocator).get(url, opts);
}

pub fn post(io: std.Io, allocator: std.mem.Allocator, url: []const u8, opts: RequestOptions) !Response {
    return Client.init(io, allocator).post(url, opts);
}

pub fn put(io: std.Io, allocator: std.mem.Allocator, url: []const u8, opts: RequestOptions) !Response {
    return Client.init(io, allocator).put(url, opts);
}

pub fn patch(io: std.Io, allocator: std.mem.Allocator, url: []const u8, opts: RequestOptions) !Response {
    return Client.init(io, allocator).patch(url, opts);
}

pub fn delete(io: std.Io, allocator: std.mem.Allocator, url: []const u8, opts: RequestOptions) !Response {
    return Client.init(io, allocator).delete(url, opts);
}

pub fn postJson(io: std.Io, allocator: std.mem.Allocator, url: []const u8, payload: anytype, opts: RequestOptions) !Response {
    return Client.init(io, allocator).postJson(url, payload, opts);
}

pub fn putJson(io: std.Io, allocator: std.mem.Allocator, url: []const u8, payload: anytype, opts: RequestOptions) !Response {
    return Client.init(io, allocator).putJson(url, payload, opts);
}

pub fn patchJson(io: std.Io, allocator: std.mem.Allocator, url: []const u8, payload: anytype, opts: RequestOptions) !Response {
    return Client.init(io, allocator).patchJson(url, payload, opts);
}

// ============================================================================
// URL, query, form, and auth encoding utilities
// ============================================================================

/// Joins an optional `base_url` with `url_or_path` and appends percent-encoded `query` params.
pub fn buildUrl(
    allocator: std.mem.Allocator,
    base_url: []const u8,
    url_or_path: []const u8,
    query: []const QueryParam,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    const is_absolute = std.mem.startsWith(u8, url_or_path, "http://") or
        std.mem.startsWith(u8, url_or_path, "https://");

    if (base_url.len > 0 and !is_absolute) {
        const trimmed_base = std.mem.trimEnd(u8, base_url, "/");
        try out.appendSlice(allocator, trimmed_base);
        if (url_or_path.len > 0 and url_or_path[0] != '/') {
            try out.append(allocator, '/');
        }
        try out.appendSlice(allocator, url_or_path);
    } else {
        try out.appendSlice(allocator, url_or_path);
    }

    if (query.len > 0) {
        const has_query = std.mem.indexOfScalar(u8, out.items, '?') != null;
        for (query, 0..) |qp, i| {
            try out.append(allocator, if (i == 0 and !has_query) '?' else '&');
            try encoding.appendPercentEncoded(allocator, &out, qp.name, true);
            try out.append(allocator, '=');
            try encoding.appendPercentEncoded(allocator, &out, qp.value, true);
        }
    }

    return out.toOwnedSlice(allocator);
}

/// Encodes key-value pairs as `application/x-www-form-urlencoded`.
pub fn encodeForm(allocator: std.mem.Allocator, params: []const QueryParam) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    for (params, 0..) |p, i| {
        if (i > 0) try out.append(allocator, '&');
        try encoding.appendPercentEncoded(allocator, &out, p.name, true);
        try out.append(allocator, '=');
        try encoding.appendPercentEncoded(allocator, &out, p.value, true);
    }

    return out.toOwnedSlice(allocator);
}

/// Encodes `username:password` into a `Basic <base64>` Authorization header value.
pub fn formatBasicAuth(allocator: std.mem.Allocator, username: []const u8, password: []const u8) ![]u8 {
    var stack_raw: [256]u8 = undefined;
    const raw_len = username.len + 1 + password.len;
    const heap_raw = if (raw_len > stack_raw.len) try allocator.alloc(u8, raw_len) else null;
    defer if (heap_raw) |buf| allocator.free(buf);
    const raw = if (heap_raw) |buf| buf else stack_raw[0..raw_len];
    @memcpy(raw[0..username.len], username);
    raw[username.len] = ':';
    @memcpy(raw[username.len + 1 ..], password);

    const enc_len = std.base64.standard.Encoder.calcSize(raw.len);
    const out = try allocator.alloc(u8, "Basic ".len + enc_len);
    @memcpy(out[0.."Basic ".len], "Basic ");
    _ = std.base64.standard.Encoder.encode(out["Basic ".len..], raw);
    return out;
}

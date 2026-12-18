//! Declarative configuration structs and helper constructors for `Korent(.{ ... })`.
//! Each subsystem (Docs, Auth, Database, Storage, Redis, CORS, RateLimit) is opt-in.

const std = @import("std");
const router_mod = @import("router.zig");
const Context = @import("context.zig").Context;
const Migration = @import("../db/migrate.zig").Migration;
const Seeder = @import("../db/migrate.zig").Seeder;
const ModelSchema = @import("../db/schema.zig").ModelSchema;
const Dialect = @import("../db/database.zig").Dialect;
const template_mod = @import("../template/engine.zig");
const lifecycle = @import("lifecycle.zig");
const observables = @import("observables.zig");

/// FastAPI-style lifecycle hook receiving the live `*korent.AppState`.
pub const LifecycleFn = lifecycle.LifecycleFn;

/// Custom middleware callback. Return `true` to continue, or `false` if a response was already sent.
pub const MiddlewareFn = *const fn (ctx: *Context) anyerror!bool;

/// Custom 404 Not Found handler (e.g. render a Kora HTML 404 page or custom JSON envelope).
pub const NotFoundFn = *const fn (ctx: *Context) anyerror!void;

/// Custom uncaught 500 error handler receiving the per-request `*Context` and the returned error.
pub const ErrorHandlerFn = *const fn (ctx: *Context, err: anyerror) void;

/// OpenAPI specification and interactive `/docs` UI configuration.
pub const DocsConfig = struct {
    title: []const u8 = "Korent API",
    version: []const u8 = "0.1.0",
    path: []const u8 = "/docs",
    openapi_path: []const u8 = "/openapi.json",
};

/// SameSite cookie attribute policy.
pub const SameSite = enum { strict, lax, none };

/// HS256 JWT authentication settings (supports both HttpOnly cookies and Bearer headers).
pub const AuthConfig = struct {
    /// Use a randomly generated secret with at least 32 bytes; the minimum length is enforced at startup.
    jwt_secret: []const u8,
    token_ttl_seconds: u64 = 3600,
    refresh_ttl_seconds: u64 = 60 * 60 * 24 * 7,
    /// Cookie name checked automatically by `AuthUser` / `RequireRole` (set to `null` for Bearer-only).
    cookie_name: ?[]const u8 = "korent_session",
    /// Cookie name used by `ctx.setRefreshCookie` and `ctx.verifyRefreshCookie`.
    refresh_cookie_name: []const u8 = "korent_refresh",
    /// Mark auth cookies `Secure` (`null` = auto: `true` in production, `false` when `Config.debug == true`).
    cookie_secure: ?bool = null,
    cookie_same_site: SameSite = .lax,
    cookie_path: []const u8 = "/",

    pub fn validate(self: AuthConfig) error{WeakJwtSecret}!void {
        if (self.jwt_secret.len < 32) return error.WeakJwtSecret;
    }
};

/// Database connection settings for PostgreSQL (`pg.zig`), SQLite3, or MySQL/MariaDB.
/// Pass either connection fields, a `postgres://` / `sqlite://` / `mysql://` / `mysqls://` `url`,
/// `korent.Sqlite("./dev.db")`, or `korent.Mysql(.{ ... })`.
pub const DatabaseConfig = struct {
    url: ?[]const u8 = null,
    sqlite_path: ?[]const u8 = null,
    dialect: Dialect = .postgres,
    host: []const u8 = "127.0.0.1",
    port: u16 = 5432,
    username: []const u8 = "postgres",
    password: []const u8 = "",
    database: []const u8 = "postgres",
    pool_size: u16 = 10,
    /// Enable TLS encryption for MySQL (`mysqls://` or `?tls=true` / `?sslmode=require`).
    tls: bool = false,
};

/// Local filesystem storage directory configuration.
pub const LocalStorageConfig = struct {
    dir: []const u8 = "./uploads",
};

/// S3-compatible object storage configuration (AWS S3, Cloudflare R2, MinIO, Contabo).
pub const S3Config = struct {
    bucket: []const u8,
    region: []const u8 = "auto",
    endpoint: []const u8,
    access_key: []const u8,
    secret_key: []const u8,
    /// Optional public CDN / custom domain base URL (e.g. `"https://cdn.example.com"`) used by `storage.publicUrl(...)`.
    public_base_url: ?[]const u8 = null,
};

/// Tagged union selecting either local disk or S3-compatible object storage.
pub const StorageConfig = union(enum) {
    local: LocalStorageConfig,
    s3: S3Config,
};

/// Redis TCP connection settings used for caching, rate limiting, and background jobs.
/// Pass either `host`/`port`/`password`/`db` or a `redis://` `url` (e.g. `redis://:pass@host:6379/1`).
pub const RedisConfig = struct {
    url: ?[]const u8 = null,
    host: []const u8 = "127.0.0.1",
    port: u16 = 6379,
    password: ?[]const u8 = null,
    /// Logical Redis database index (`SELECT <db>`, default `0`).
    db: u8 = 0,
    /// Set automatically when `url` starts with `rediss://`.
    tls: bool = false,
};

/// Runtime Origin/Referer CSRF protection settings for cookie-authenticated apps.
pub const CsrfConfig = struct {
    /// Explicit runtime allowed origins (e.g. `&.{ app_origin }`).
    /// When empty, automatically inherits `CorsConfig.allow_origins`.
    allowed_origins: []const []const u8 = &.{},
    /// Allow requests whose `Origin`/`Referer` host matches the request `Host` header
    /// so built-in Scalar `/docs` "Try It" works out of the box.
    allow_same_host: bool = true,
    /// Path prefixes exempt from CSRF checks (e.g. `&.{ "/api/v1/billing/webhooks/" }`).
    exempt_prefixes: []const []const u8 = &.{},
    /// Toggle CSRF enforcement at runtime (default `true`).
    enabled: bool = true,
};

/// Cross-Origin Resource Sharing (CORS) response header settings.
pub const CorsConfig = struct {
    allow_origin: []const u8 = "*",
    /// Explicit origin allowlist (required by browsers when `allow_credentials = true`).
    /// When non-empty, matching `Origin` headers are reflected with `Vary: Origin`.
    allow_origins: []const []const u8 = &.{},
    allow_methods: []const u8 = "GET, POST, PUT, PATCH, DELETE, OPTIONS",
    allow_headers: []const u8 = "Content-Type, Authorization, X-Request-ID",
    allow_credentials: bool = false,
    max_age: []const u8 = "86400",
};

/// Fixed-window rate-limiting settings.
/// Uses Redis when configured, or automatically falls back to an in-memory bounded limiter in `server.run`.
pub const RateLimitConfig = struct {
    max_requests: u64 = 100,
    window_seconds: u64 = 60,
    /// When `true`, reads client IP from `X-Forwarded-For` (first hop) or `X-Real-IP`.
    /// Enable only when Korent is deployed behind a trusted reverse proxy (nginx, Cloudflare, ALB).
    trust_proxy: bool = false,
    /// Maximum tracked client keys when using the in-memory fallback limiter.
    max_memory_keys: usize = 8192,
};

/// Cache backend configuration (`memory` bounded TTL cache or `redis`).
pub const MemoryCacheConfig = struct {
    max_entries: usize = 4096,
};

pub const CacheConfig = union(enum) {
    memory: MemoryCacheConfig,
    /// When `null`, reuses `Config.redis`. When set, opens a dedicated Redis connection
    /// (separate host/port/url/db index) independent of the worker Redis config.
    redis: ?RedisConfig,
};

/// LiveKit server credentials for 1:1/group WebRTC calls, screen sharing, and recording.
pub const LiveKitConfig = struct {
    url: []const u8,
    api_key: []const u8,
    api_secret: []const u8,
};

/// Builds additional default template values from live application state.
pub const TemplateContextFn = *const fn (
    app: *lifecycle.AppState,
    context: *template_mod.TemplateContext,
) anyerror!void;

/// Kora HTML template engine configuration.
pub const TemplatesConfig = struct {
    /// Primary template directory (e.g. `"templates"`).
    dir: ?[]const u8 = null,
    /// Additional directories searched in order after `dir`.
    dirs: []const []const u8 = &.{},
    /// Static default variables available in every template.
    globals: []const template_mod.Field = &.{},
    /// Custom Zig functions callable from templates.
    helpers: []const template_mod.Helper = &.{},
    /// Dynamic default values built for every render from the live `AppState`.
    context: ?TemplateContextFn = null,
    /// Optional compile-time embedded templates (checked before filesystem directories).
    embedded: []const template_mod.EmbeddedTemplate = &.{},
    /// Logical template names loaded and compiled at startup when debug is disabled.
    precompile: []const []const u8 = &.{},
};

/// Function signature for background job workers invoked by `korent worker`.
pub const WorkerFn = *const fn (allocator: std.mem.Allocator, queue: []const u8, payload: []const u8) anyerror!void;

/// Exponential-backoff retry and dead-letter queue policy for background workers.
///
/// Example:
/// ```zig
/// korent.Worker("emails", sendEmail).withRetry(.{
///     .max_retries = 5,
///     .base_delay_secs = 10,
///     .max_delay_secs = 600,
/// })
/// ```
pub const RetryPolicy = struct {
    /// Maximum number of retry attempts after the initial failure (`0` = no retries).
    max_retries: u32 = 3,
    /// Initial backoff delay in seconds before the first retry (doubles on each attempt).
    base_delay_secs: u64 = 5,
    /// Maximum backoff delay cap in seconds (default 1 hour).
    max_delay_secs: u64 = 3600,
    /// Suffix appended to the queue name for the dead-letter queue (e.g. `"emails:dead"`).
    /// Set to `null` to drop exhausted jobs instead of moving them to a dead-letter queue.
    dead_letter_suffix: ?[]const u8 = ":dead",
};

/// Queue, callback, and retry policy for one background worker.
pub const WorkerConfig = struct {
    queue: []const u8,
    handler: WorkerFn,
    retry: RetryPolicy = .{},

    /// Returns a copy of this `WorkerConfig` with a custom `RetryPolicy`.
    pub fn withRetry(self: WorkerConfig, policy: RetryPolicy) WorkerConfig {
        var copy = self;
        copy.retry = policy;
        return copy;
    }
};

/// Declares one background worker with default retry & dead-letter policy (3 retries, exponential backoff, `:dead` DLQ).
pub fn Worker(queue: []const u8, handler: WorkerFn) WorkerConfig {
    return .{ .queue = queue, .handler = handler };
}

/// Function signature for recurring scheduled/cron jobs invoked by `korent worker`.
pub const ScheduleFn = *const fn (allocator: std.mem.Allocator) anyerror!void;

/// Recurring scheduled job definition evaluated against a 5-field UTC cron expression
/// (`minute hour day-of-month month day-of-week`).
///
/// Example:
/// ```zig
/// .schedules = korent.Schedules(.{
///     korent.Schedule("cleanup_sessions", "*/15 * * * *", cleanupSessions),
///     korent.Schedule("daily_digest", "0 8 * * *", sendDailyDigest),
/// }),
/// ```
pub const ScheduledJob = struct {
    /// Unique human-readable name for logging.
    name: []const u8,
    /// 5-field UTC cron expression (`min hour dom month dow`), supporting `*`, `*/N`, `A-B`, `A-B/N`, and comma lists.
    cron: []const u8,
    /// Callback executed inside a fresh per-run arena whenever `cron` matches the current UTC minute.
    handler: ScheduleFn,
};

/// Declares one recurring scheduled job.
pub fn Schedule(name: []const u8, cron: []const u8, handler: ScheduleFn) ScheduledJob {
    return .{ .name = name, .cron = cron, .handler = handler };
}

/// Converts a tuple of scheduled jobs into a slice for `Config.schedules`.
pub fn Schedules(comptime schedules: anytype) []const ScheduledJob {
    const tuple = switch (@typeInfo(@TypeOf(schedules))) {
        .@"struct" => |t| if (t.is_tuple) t else @compileError("Schedules() expects a tuple literal"),
        else => @compileError("Schedules() expects a tuple literal"),
    };

    const ScheduleStorage = struct {
        const items: [tuple.field_names.len]ScheduledJob = blk: {
            var result: [tuple.field_names.len]ScheduledJob = undefined;
            for (tuple.field_names, tuple.field_types, 0..) |field_name, field_type, i| {
                if (field_type != ScheduledJob) @compileError("Schedules() items must be Schedule values");
                const job = @field(schedules, field_name);
                for (result[0..i]) |existing| {
                    if (std.mem.eql(u8, existing.name, job.name)) {
                        @compileError("Schedules() job names must be unique");
                    }
                }
                result[i] = job;
            }
            break :blk result;
        };
    };

    return &ScheduleStorage.items;
}

/// Converts a tuple of workers into a slice, making worker groups easy to declare.
pub fn Workers(comptime workers: anytype) []const WorkerConfig {
    const tuple = switch (@typeInfo(@TypeOf(workers))) {
        .@"struct" => |t| if (t.is_tuple) t else @compileError("Workers() expects a tuple literal"),
        else => @compileError("Workers() expects a tuple literal"),
    };

    const WorkerStorage = struct {
        const items: [tuple.field_names.len]WorkerConfig = blk: {
            var result: [tuple.field_names.len]WorkerConfig = undefined;
            for (tuple.field_names, tuple.field_types, 0..) |field_name, field_type, i| {
                if (field_type != WorkerConfig) @compileError("Workers() items must be Worker values");
                const worker = @field(workers, field_name);
                for (result[0..i]) |existing| {
                    if (std.mem.eql(u8, existing.queue, worker.queue)) {
                        @compileError("Workers() queue names must be unique");
                    }
                }
                result[i] = worker;
            }
            break :blk result;
        };
    };

    return &WorkerStorage.items;
}

/// Application startup callback. Runs after built-in subsystems are initialized and before the HTTP server listens.
pub const StartupFn = *const fn (io: std.Io, allocator: std.mem.Allocator) anyerror!void;

/// Application shutdown callback. Runs when the HTTP server exits, including startup or listen failures.
pub const ShutdownFn = *const fn (io: std.Io, allocator: std.mem.Allocator) anyerror!void;

/// Root configuration passed to `korent.Korent(.{ ... })`.
pub const Config = struct {
    port: u16 = 8080,
    bind_all: bool = false,
    debug: bool = false,
    /// Optional maximum HTTP request body size in bytes (null uses http.zig's default).
    max_body_size: ?usize = null,
    /// Optional request read timeout in seconds (null uses http.zig's default).
    request_timeout_seconds: ?u32 = null,
    /// Optional HTTP keep-alive idle timeout in seconds (null uses http.zig's default).
    keepalive_timeout_seconds: ?u32 = null,
    /// Optional request handler thread pool size (null uses http.zig's default).
    worker_threads: ?u16 = null,
    /// Optional I/O worker count on non-blocking targets (null uses http.zig's default).
    io_workers: ?u16 = null,
    docs: ?DocsConfig = null,
    auth: ?AuthConfig = null,
    db: ?DatabaseConfig = null,
    storage: ?StorageConfig = null,
    redis: ?RedisConfig = null,
    cache: ?CacheConfig = null,
    cors: ?CorsConfig = null,
    csrf: ?CsrfConfig = null,
    /// Opt-in automatic gzip response compression (`korent.Compression(.{ ... })`).
    compression: ?CompressionConfig = null,
    rate_limit: ?RateLimitConfig = null,
    livekit: ?LiveKitConfig = null,
    templates: ?TemplatesConfig = null,
    middleware: []const MiddlewareFn = &.{},
    /// Optional custom 404 handler (defaults to `{"detail":"Not Found"}`).
    not_found_handler: ?NotFoundFn = null,
    /// Optional custom uncaught-error 500 handler (defaults to `{"detail":"Internal Server Error"}`).
    error_handler: ?ErrorHandlerFn = null,
    /// Optional Prometheus text metrics endpoint path (e.g. `"/metrics"`).
    metrics_path: ?[]const u8 = null,
    routes: []const router_mod.Route = &.{},
    migrations: []const Migration = &.{},
    seeders: []const Seeder = &.{},
    /// Optional registered models (`korent.Models(.{ User, Post })`) used by `make:migration --diff`.
    models: []const ModelSchema = &.{},
    /// Reactive event listeners (`korent.Listeners(.{ korent.Listen("user_registered", sendEmail) })`).
    listeners: []const observables.Listener = &.{},
    workers: []const WorkerConfig = &.{},
    schedules: []const ScheduledJob = &.{},
    worker_queue: []const u8 = "default",
    worker_handler: ?WorkerFn = null,
    worker_retry: RetryPolicy = .{},
    on_startup: ?StartupFn = null,
    on_shutdown: ?ShutdownFn = null,
    /// When `true` (default), Korent connects every configured subsystem (`db`, `storage`, `redis`, `cache`)
    /// that a `before_startup` hook did not already set. Set to `false` to manage connections yourself
    /// via `app.connectDb()`, `app.connectRedis()`, `app.connectCache()`, `app.setDb(...)`, etc.
    auto_connect: bool = true,
    /// Hooks run in order BEFORE built-in subsystems connect (receive `*korent.AppState`).
    before_startup: []const LifecycleFn = &.{},
    /// Hooks run in order AFTER subsystems connect and BEFORE the server starts listening.
    after_startup: []const LifecycleFn = &.{},
    /// Hooks run in REVERSE order when the server stops, before Korent closes its own connections.
    before_shutdown: []const LifecycleFn = &.{},

    /// Registers `before_startup` lifecycle hooks on this configuration (each receives `*korent.AppState`).
    pub fn beforeStartup(self: Config, hooks: []const LifecycleFn) Config {
        var copy = self;
        copy.before_startup = hooks;
        return copy;
    }

    /// Registers `after_startup` lifecycle hooks on this configuration (each receives `*korent.AppState`).
    pub fn afterStartup(self: Config, hooks: []const LifecycleFn) Config {
        var copy = self;
        copy.after_startup = hooks;
        return copy;
    }

    /// Registers `before_shutdown` lifecycle hooks on this configuration (each receives `*korent.AppState`).
    pub fn beforeShutdown(self: Config, hooks: []const LifecycleFn) Config {
        var copy = self;
        copy.before_shutdown = hooks;
        return copy;
    }
};

/// Helper constructor for `DocsConfig`.
pub fn Docs(cfg: DocsConfig) DocsConfig {
    return cfg;
}

/// Helper constructor for `AuthConfig`.
pub fn Auth(cfg: AuthConfig) AuthConfig {
    return cfg;
}

const ParsedUrl = struct {
    host: ?[]const u8 = null,
    port: ?u16 = null,
    username: ?[]const u8 = null,
    password: ?[]const u8 = null,
    path: ?[]const u8 = null,
};

fn parseConnectionUrl(raw_url: []const u8) ParsedUrl {
    var rest = std.mem.trim(u8, raw_url, " \t\r\n");
    if (std.mem.indexOf(u8, rest, "://")) |scheme_end| {
        rest = rest[scheme_end + 3 ..];
    }
    if (std.mem.indexOfAny(u8, rest, "?#")) |q_idx| {
        rest = rest[0..q_idx];
    }

    var out = ParsedUrl{};
    var authority = rest;
    if (std.mem.indexOfScalar(u8, rest, '/')) |slash| {
        authority = rest[0..slash];
        const path_part = std.mem.trimStart(u8, rest[slash + 1 ..], "/");
        if (path_part.len > 0) {
            out.path = if (std.mem.indexOfScalar(u8, path_part, '/')) |next_slash|
                path_part[0..next_slash]
            else
                path_part;
        }
    }

    var host_port = authority;
    if (std.mem.lastIndexOfScalar(u8, authority, '@')) |at| {
        const userinfo = authority[0..at];
        host_port = authority[at + 1 ..];
        if (std.mem.indexOfScalar(u8, userinfo, ':')) |colon| {
            if (colon > 0) out.username = userinfo[0..colon];
            if (colon + 1 < userinfo.len) out.password = userinfo[colon + 1 ..];
        } else if (userinfo.len > 0) {
            out.username = userinfo;
        }
    }

    if (host_port.len > 0) {
        if (host_port[0] == '[') {
            if (std.mem.indexOfScalar(u8, host_port, ']')) |close| {
                out.host = host_port[1..close];
                if (close + 1 < host_port.len and host_port[close + 1] == ':') {
                    out.port = std.fmt.parseInt(u16, host_port[close + 2 ..], 10) catch null;
                }
            }
        } else if (std.mem.lastIndexOfScalar(u8, host_port, ':')) |colon| {
            if (colon > 0) out.host = host_port[0..colon];
            out.port = std.fmt.parseInt(u16, host_port[colon + 1 ..], 10) catch null;
        } else {
            out.host = host_port;
        }
    }

    return out;
}

/// Helper constructor for `DatabaseConfig`. Automatically parses `cfg.url` (`postgres://` / `postgresql://`) if provided.
pub fn Database(cfg: DatabaseConfig) DatabaseConfig {
    var out = cfg;
    if (cfg.url) |u| {
        if (u.len > 0) {
            if (std.mem.startsWith(u8, u, "sqlite://")) {
                out.sqlite_path = u["sqlite://".len..];
                out.dialect = .sqlite;
                return out;
            }
            if (std.mem.startsWith(u8, u, "sqlite:")) {
                out.sqlite_path = u["sqlite:".len..];
                out.dialect = .sqlite;
                return out;
            }
            if (std.mem.startsWith(u8, u, "mysqls://")) {
                out.dialect = .mysql;
                out.port = 3306;
                out.tls = true;
            } else if (std.mem.startsWith(u8, u, "mysql://")) {
                out.dialect = .mysql;
                out.port = 3306;
            }
            if (std.mem.indexOf(u8, u, "tls=true") != null or
                std.mem.indexOf(u8, u, "ssl=true") != null or
                std.mem.indexOf(u8, u, "sslmode=require") != null or
                std.mem.indexOf(u8, u, "sslmode=verify") != null)
            {
                out.tls = true;
            }
            const parsed = parseConnectionUrl(u);
            if (parsed.host) |h| out.host = h;
            if (parsed.port) |p| out.port = p;
            if (parsed.username) |user| out.username = user;
            if (parsed.password) |pass| out.password = pass;
            if (parsed.path) |db_name| out.database = db_name;
        }
    }
    return out;
}

/// Shorthand for configuring the built-in SQLite3 driver (`korent.Sqlite("./dev.db")` or `korent.Sqlite(":memory:")`).
pub fn Sqlite(path: []const u8) DatabaseConfig {
    return .{ .sqlite_path = path, .dialect = .sqlite };
}

/// Shorthand for configuring the built-in MySQL/MariaDB driver (`korent.Mysql(.{ .url = "mysql://root:pass@127.0.0.1:3306/app" })`).
pub fn Mysql(cfg: DatabaseConfig) DatabaseConfig {
    var out = Database(cfg);
    out.dialect = .mysql;
    if (cfg.port == 5432 and cfg.url == null) out.port = 3306;
    return out;
}

fn testWorkerHandler(_: std.mem.Allocator, _: []const u8, _: []const u8) anyerror!void {}

test "Workers stores queue handler pairs" {
    const workers = Workers(.{
        Worker("notifications", testWorkerHandler),
        Worker("emails", testWorkerHandler),
    });

    try std.testing.expectEqual(@as(usize, 2), workers.len);
    try std.testing.expectEqualStrings("notifications", workers[0].queue);
    try std.testing.expectEqualStrings("emails", workers[1].queue);
    try std.testing.expect(workers[0].handler == testWorkerHandler);
}

/// Helper constructor for local disk `StorageConfig`.
pub fn LocalStorage(cfg: LocalStorageConfig) StorageConfig {
    return .{ .local = cfg };
}

/// Helper constructor for S3-compatible `StorageConfig`.
pub fn S3(cfg: S3Config) StorageConfig {
    return .{ .s3 = cfg };
}

/// Helper constructor for `RedisConfig`. Automatically parses `cfg.url` (`redis://` / `rediss://`) if provided.
pub fn Redis(cfg: RedisConfig) RedisConfig {
    var out = cfg;
    if (cfg.url) |u| {
        if (u.len > 0) {
            if (std.mem.startsWith(u8, u, "rediss://")) {
                out.tls = true;
            }
            const parsed = parseConnectionUrl(u);
            if (parsed.host) |h| out.host = h;
            if (parsed.port) |p| out.port = p;
            if (parsed.password) |pass| out.password = pass;
            if (parsed.path) |db_str| {
                out.db = std.fmt.parseInt(u8, db_str, 10) catch out.db;
            }
        }
    }
    return out;
}

/// Compression level for `CompressionConfig` (`zstd`, `gzip`, `deflate`, and optional `br`).
pub const CompressionLevel = enum {
    /// Fastest compression, lowest CPU overhead (recommended default for live HTTP responses).
    fastest,
    /// Balanced speed and compression ratio (`level_6` for gzip/deflate).
    default,
    /// Highest compression ratio, higher CPU cost (`level_9` for gzip/deflate).
    best,
};

/// Supported HTTP `Content-Encoding` algorithms negotiated by `afterRequestCompress`.
pub const CompressionEncoding = enum {
    br,
    zstd,
    gzip,
    deflate,

    pub fn headerValue(self: CompressionEncoding) []const u8 {
        return switch (self) {
            .br => "br",
            .zstd => "zstd",
            .gzip => "gzip",
            .deflate => "deflate",
        };
    }
};

/// Custom encoder callback signature for pluggable compression codecs (e.g. `libbrotli`).
pub const CustomEncoderFn = *const fn (std.mem.Allocator, []const u8, CompressionLevel) anyerror![]u8;

/// Automatic HTTP response compression (`zstd`, `gzip`, `deflate`, and optional `br`) configuration.
///
/// Negotiates the best encoding from the client's `Accept-Encoding` header (respecting `q` weights,
/// preferring `br` > `zstd` > `gzip` > `deflate` on equal quality).
///
/// Example:
/// ```zig
/// .compression = korent.Compression(.{
///     .min_bytes = 1024,
///     .level = .fastest,
///     .zstd = true,
///     .gzip = true,
///     .deflate = true,
/// }),
/// ```
pub const CompressionConfig = struct {
    /// Minimum uncompressed body length in bytes required before compressing (default `1024`).
    min_bytes: usize = 1024,
    /// Compression level (default `.fastest`).
    level: CompressionLevel = .fastest,
    /// Enable pure-Zig Zstandard (`Content-Encoding: zstd`) compression (default `true`).
    zstd: bool = true,
    /// Enable gzip (`Content-Encoding: gzip`) compression (default `true`).
    gzip: bool = true,
    /// Enable zlib/deflate (`Content-Encoding: deflate`) compression (default `true`).
    deflate: bool = true,
    /// Optional custom Brotli (`Content-Encoding: br`) encoder callback (e.g. wrapping `libbrotli`).
    /// When set, `br` is negotiated ahead of `zstd` and `gzip` for clients advertising `Accept-Encoding: br`.
    brotli_encoder: ?CustomEncoderFn = null,
};

/// Helper constructor for `CompressionConfig`.
pub fn Compression(cfg: CompressionConfig) CompressionConfig {
    return cfg;
}

/// Helper constructor for `CorsConfig`.
pub fn Cors(cfg: CorsConfig) CorsConfig {
    return cfg;
}

/// Helper constructor for runtime `CsrfConfig`.
pub fn Csrf(cfg: CsrfConfig) CsrfConfig {
    return cfg;
}

/// Helper constructor for an in-memory bounded TTL cache.
pub fn MemoryCache(cfg: MemoryCacheConfig) CacheConfig {
    return .{ .memory = cfg };
}

/// Helper constructor for a Redis-backed cache that reuses `Config.redis`.
pub fn RedisCache() CacheConfig {
    return .{ .redis = null };
}

/// Helper constructor for a Redis-backed cache using its own dedicated `RedisConfig`
/// (e.g. a different Redis database index `.db = 1` or separate cache cluster URL),
/// completely decoupled from the worker `Config.redis`.
pub fn RedisCacheWith(cfg: RedisConfig) CacheConfig {
    return .{ .redis = Redis(cfg) };
}

/// Helper constructor for `LiveKitConfig`.
pub fn LiveKit(cfg: LiveKitConfig) LiveKitConfig {
    return cfg;
}

/// Helper constructor for `RateLimitConfig`.
pub fn RateLimit(cfg: RateLimitConfig) RateLimitConfig {
    return cfg;
}

/// Helper constructor for `TemplatesConfig`.
pub fn Templates(cfg: TemplatesConfig) TemplatesConfig {
    return cfg;
}

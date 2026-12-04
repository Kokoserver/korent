//! Declarative configuration structs and helper constructors for `Korent(.{ ... })`.
//! Each subsystem (Docs, Auth, Database, Storage, Redis, CORS, RateLimit) is opt-in.

const std = @import("std");
const router_mod = @import("router.zig");
const Context = @import("context.zig").Context;
const Migration = @import("../db/migrate.zig").Migration;

/// Custom middleware callback. Return `true` to continue, or `false` if a response was already sent.
pub const MiddlewareFn = *const fn (ctx: *Context) anyerror!bool;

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

/// PostgreSQL connection pool settings for `pg.zig`.
pub const DatabaseConfig = struct {
    host: []const u8 = "127.0.0.1",
    port: u16 = 5432,
    username: []const u8 = "postgres",
    password: []const u8 = "",
    database: []const u8 = "postgres",
    pool_size: u16 = 10,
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
pub const RedisConfig = struct {
    host: []const u8 = "127.0.0.1",
    port: u16 = 6379,
    password: ?[]const u8 = null,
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

/// Fixed-window Redis rate-limiting settings.
pub const RateLimitConfig = struct {
    max_requests: u64 = 100,
    window_seconds: u64 = 60,
};

/// Cache backend configuration (`memory` bounded TTL cache or `redis`).
pub const MemoryCacheConfig = struct {
    max_entries: usize = 4096,
};

pub const CacheConfig = union(enum) {
    memory: MemoryCacheConfig,
    redis: void,
};

/// LiveKit server credentials for 1:1/group WebRTC calls, screen sharing, and recording.
pub const LiveKitConfig = struct {
    url: []const u8,
    api_key: []const u8,
    api_secret: []const u8,
};

/// Function signature for background job workers invoked by `korent worker`.
pub const WorkerFn = *const fn (allocator: std.mem.Allocator, queue: []const u8, payload: []const u8) anyerror!void;

/// Queue and callback pair for one background worker.
pub const WorkerConfig = struct {
    queue: []const u8,
    handler: WorkerFn,
};

/// Declares one background worker.
pub fn Worker(queue: []const u8, handler: WorkerFn) WorkerConfig {
    return .{ .queue = queue, .handler = handler };
}

/// Converts a tuple of workers into a slice, making worker groups easy to declare.
pub fn Workers(comptime workers: anytype) []const WorkerConfig {
    const fields = switch (@typeInfo(@TypeOf(workers))) {
        .@"struct" => |tuple| if (tuple.is_tuple) tuple.fields else @compileError("Workers() expects a tuple literal"),
        else => @compileError("Workers() expects a tuple literal"),
    };

    const WorkerStorage = struct {
        const items: [fields.len]WorkerConfig = blk: {
            var result: [fields.len]WorkerConfig = undefined;
            for (fields, 0..) |field, i| {
                if (field.type != WorkerConfig) @compileError("Workers() items must be Worker values");
                const worker = @field(workers, field.name);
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
    docs: ?DocsConfig = null,
    auth: ?AuthConfig = null,
    db: ?DatabaseConfig = null,
    storage: ?StorageConfig = null,
    redis: ?RedisConfig = null,
    cache: ?CacheConfig = null,
    cors: ?CorsConfig = null,
    rate_limit: ?RateLimitConfig = null,
    livekit: ?LiveKitConfig = null,
    middleware: []const MiddlewareFn = &.{},
    routes: []const router_mod.Route = &.{},
    migrations: []const Migration = &.{},
    workers: []const WorkerConfig = &.{},
    worker_queue: []const u8 = "default",
    worker_handler: ?WorkerFn = null,
    on_startup: ?StartupFn = null,
    on_shutdown: ?ShutdownFn = null,
};

/// Helper constructor for `DocsConfig`.
pub fn Docs(cfg: DocsConfig) DocsConfig {
    return cfg;
}

/// Helper constructor for `AuthConfig`.
pub fn Auth(cfg: AuthConfig) AuthConfig {
    return cfg;
}

/// Helper constructor for `DatabaseConfig`.
pub fn Database(cfg: DatabaseConfig) DatabaseConfig {
    return cfg;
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

/// Helper constructor for `RedisConfig`.
pub fn Redis(cfg: RedisConfig) RedisConfig {
    return cfg;
}

/// Helper constructor for `CorsConfig`.
pub fn Cors(cfg: CorsConfig) CorsConfig {
    return cfg;
}

/// Helper constructor for an in-memory bounded TTL cache.
pub fn MemoryCache(cfg: MemoryCacheConfig) CacheConfig {
    return .{ .memory = cfg };
}

/// Helper constructor for a Redis-backed cache (requires `Config.redis`).
pub fn RedisCache() CacheConfig {
    return .{ .redis = {} };
}

/// Helper constructor for `LiveKitConfig`.
pub fn LiveKit(cfg: LiveKitConfig) LiveKitConfig {
    return cfg;
}

/// Helper constructor for `RateLimitConfig`.
pub fn RateLimit(cfg: RateLimitConfig) RateLimitConfig {
    return cfg;
}

const std = @import("std");
const router_mod = @import("router.zig");
const Migration = @import("../db/migrate.zig").Migration;

pub const DocsConfig = struct {
    title: []const u8 = "Korent API",
    version: []const u8 = "0.1.0",
    path: []const u8 = "/docs",
    openapi_path: []const u8 = "/openapi.json",
};

pub const AuthConfig = struct {
    jwt_secret: []const u8,
    token_ttl_seconds: u64 = 3600,
};

pub const DatabaseConfig = struct {
    host: []const u8 = "127.0.0.1",
    port: u16 = 5432,
    username: []const u8 = "postgres",
    password: []const u8 = "",
    database: []const u8 = "postgres",
    pool_size: u16 = 10,
};

pub const LocalStorageConfig = struct {
    dir: []const u8 = "./uploads",
};

pub const S3Config = struct {
    bucket: []const u8,
    region: []const u8 = "auto",
    endpoint: []const u8,
    access_key: []const u8,
    secret_key: []const u8,
};

pub const StorageConfig = union(enum) {
    local: LocalStorageConfig,
    s3: S3Config,
};

pub const RedisConfig = struct {
    host: []const u8 = "127.0.0.1",
    port: u16 = 6379,
    password: ?[]const u8 = null,
};

pub const CorsConfig = struct {
    allow_origin: []const u8 = "*",
    allow_methods: []const u8 = "GET, POST, PUT, PATCH, DELETE, OPTIONS",
    allow_headers: []const u8 = "Content-Type, Authorization, X-Request-ID",
    max_age: []const u8 = "86400",
};

pub const RateLimitConfig = struct {
    max_requests: u64 = 100,
    window_seconds: u64 = 60,
};

pub const WorkerFn = *const fn (allocator: std.mem.Allocator, queue: []const u8, payload: []const u8) anyerror!void;

pub const Config = struct {
    port: u16 = 8080,
    bind_all: bool = false,
    debug: bool = false,
    docs: ?DocsConfig = null,
    auth: ?AuthConfig = null,
    db: ?DatabaseConfig = null,
    storage: ?StorageConfig = null,
    redis: ?RedisConfig = null,
    cors: ?CorsConfig = null,
    rate_limit: ?RateLimitConfig = null,
    routes: []const router_mod.Route = &.{},
    migrations: []const Migration = &.{},
    worker_queue: []const u8 = "default",
    worker_handler: ?WorkerFn = null,
};

pub fn Docs(cfg: DocsConfig) DocsConfig {
    return cfg;
}
pub fn Auth(cfg: AuthConfig) AuthConfig {
    return cfg;
}
pub fn Database(cfg: DatabaseConfig) DatabaseConfig {
    return cfg;
}
pub fn LocalStorage(cfg: LocalStorageConfig) StorageConfig {
    return .{ .local = cfg };
}
pub fn S3(cfg: S3Config) StorageConfig {
    return .{ .s3 = cfg };
}
pub fn Redis(cfg: RedisConfig) RedisConfig {
    return cfg;
}
pub fn Cors(cfg: CorsConfig) CorsConfig {
    return cfg;
}
pub fn RateLimit(cfg: RateLimitConfig) RateLimitConfig {
    return cfg;
}

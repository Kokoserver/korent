//! FastAPI-style application lifecycle (`*korent.AppState`) passed to every
//! `before_startup`, `after_startup`, and `before_shutdown` hook.
//!
//! Hooks receive the live application instance so they can connect, replace, or
//! skip built-in subsystems (database, Redis, cache, storage) and attach their own
//! application state, which handlers later read via `ctx.appState(T)`.

const std = @import("std");
const config = @import("config.zig");
const db_pool = @import("../db/pool.zig");
const redis_mod = @import("../jobs/redis.zig");
const cache_mod = @import("../cache/cache.zig");
const Storage = @import("../storage/storage.zig").Storage;
const JobQueue = @import("../jobs/queue.zig").JobQueue;
const template_mod = @import("../template/engine.zig");
const http_client = @import("http_client.zig");
const router_mod = @import("router.zig");
const observables = @import("observables.zig");

/// Lifecycle hook signature: receives the mutable application instance.
pub const LifecycleFn = *const fn (app: *AppState) anyerror!void;

/// Live application instance shared by lifecycle hooks and (read-only) by handlers.
pub const AppState = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    cfg: *const config.Config,
    debug: bool = false,

    /// Active database (set automatically when `auto_connect = true`, or manually via `connectDb` / `setDb`).
    db: ?db_pool.Database = null,
    /// Active Redis client used for background jobs and rate limiting.
    redis: ?*redis_mod.Client = null,
    /// Active cache backend (memory, shared Redis, or dedicated cache Redis).
    cache: ?cache_mod.Cache = null,
    storage: ?Storage = null,
    jobs: ?JobQueue = null,
    templates: ?*const template_mod.Engine = null,
    /// Reactive observable event bus (populated automatically by `server.run`).
    events: ?*observables.EventBus = null,

    user_state: ?*anyopaque = null,
    user_state_type: ?[]const u8 = null,

    owns_db: bool = false,
    owned_redis: ?redis_mod.Client = null,
    owned_cache_redis: ?redis_mod.Client = null,
    owned_mem_cache: ?cache_mod.MemoryCache = null,
    owned_templates: ?template_mod.Engine = null,
    http_pool: ?http_client.Pool = null,

    pub fn init(io: std.Io, allocator: std.mem.Allocator, cfg: *const config.Config) AppState {
        return .{
            .io = io,
            .allocator = allocator,
            .cfg = cfg,
            .debug = cfg.debug,
            .http_pool = http_client.Pool.init(io, allocator),
        };
    }

    /// Connects the database from `Config.db` and stores it on the app (Korent closes it on exit).
    pub fn connectDb(self: *AppState) !db_pool.Database {
        const db_cfg = self.cfg.db orelse return error.DatabaseNotConfigured;
        return self.connectDbWith(db_cfg);
    }

    /// Connects a database with an explicit config (e.g. read replica / runtime secrets).
    pub fn connectDbWith(self: *AppState, db_cfg: config.DatabaseConfig) !db_pool.Database {
        if (self.db) |existing| {
            if (self.owns_db) existing.deinit();
        }
        const db = try db_pool.connect(self.io, self.allocator, config.Database(db_cfg));
        self.db = db;
        self.owns_db = true;
        return db;
    }

    /// Attaches a user-managed database. Korent will NOT close it; close it in `before_shutdown`.
    pub fn setDb(self: *AppState, db: db_pool.Database) void {
        if (self.db) |existing| {
            if (self.owns_db) existing.deinit();
        }
        self.db = db;
        self.owns_db = false;
    }

    /// Connects the jobs / rate-limit Redis from `Config.redis`.
    pub fn connectRedis(self: *AppState) !*redis_mod.Client {
        const r_cfg = self.cfg.redis orelse return error.RedisNotConfigured;
        return self.connectRedisWith(r_cfg);
    }

    /// Connects the jobs / rate-limit Redis with an explicit config.
    pub fn connectRedisWith(self: *AppState, r_cfg: config.RedisConfig) !*redis_mod.Client {
        if (self.owned_redis) |*rc| rc.deinit();
        self.owned_redis = try redis_mod.Client.connect(self.io, config.Redis(r_cfg));
        self.redis = &self.owned_redis.?;
        self.jobs = .{ .client = self.redis.? };
        return self.redis.?;
    }

    /// Initializes the cache from `Config.cache`:
    /// - `MemoryCache(...)` -> in-process bounded TTL cache
    /// - `RedisCache()` -> reuses the jobs Redis (`Config.redis`)
    /// - `RedisCacheWith(.{ ... })` -> opens a dedicated, independent Redis connection
    pub fn connectCache(self: *AppState) !cache_mod.Cache {
        const c_cfg = self.cfg.cache orelse return error.CacheNotConfigured;
        switch (c_cfg) {
            .memory => |mc| {
                if (self.owned_mem_cache) |*existing| existing.deinit();
                self.owned_mem_cache = cache_mod.MemoryCache.init(self.io, self.allocator, mc.max_entries);
                self.cache = .{ .memory = &self.owned_mem_cache.? };
            },
            .redis => |maybe_cfg| {
                if (maybe_cfg) |dedicated| {
                    return self.connectCacheRedisWith(dedicated);
                }
                const rc = self.redis orelse (if (self.cfg.redis != null) try self.connectRedis() else return error.RedisNotConfigured);
                self.cache = .{ .redis = rc };
            },
        }
        return self.cache.?;
    }

    /// Connects a dedicated cache Redis (separate host / port / url / db index), independent of `Config.redis`.
    pub fn connectCacheRedisWith(self: *AppState, r_cfg: config.RedisConfig) !cache_mod.Cache {
        if (self.owned_cache_redis) |*rc| rc.deinit();
        self.owned_cache_redis = try redis_mod.Client.connect(self.io, config.Redis(r_cfg));
        self.cache = .{ .redis = &self.owned_cache_redis.? };
        return self.cache.?;
    }

    /// Initializes storage from `Config.storage`.
    pub fn connectStorage(self: *AppState) !Storage {
        const s_cfg = self.cfg.storage orelse return error.StorageNotConfigured;
        self.storage = try Storage.init(self.io, s_cfg);
        return self.storage.?;
    }

    /// Initializes the template engine from `Config.templates` and registers all named routes
    /// from `Config.routes` for `url_for(...)` in templates and `ctx.urlFor(...)` in handlers.
    pub fn initTemplates(self: *AppState) !void {
        const t_cfg = self.cfg.templates orelse return;
        var eng = try template_mod.Engine.initEmbedded(self.allocator, t_cfg.embedded);
        errdefer eng.deinit();
        eng.io = self.io;
        eng.dir = t_cfg.dir;
        eng.dirs = t_cfg.dirs;
        if (!self.debug) {
            for (t_cfg.precompile) |name| try eng.precompile(name);
        }
        for (t_cfg.globals) |g| try eng.addGlobal(g.key, g.value);
        for (t_cfg.helpers) |h| try eng.addHelper(h.name, h.func);
        if (self.cfg.routes.len > 0) {
            var collected: std.StringHashMapUnmanaged([]const u8) = .empty;
            defer {
                var it = collected.iterator();
                while (it.next()) |kv| {
                    self.allocator.free(kv.key_ptr.*);
                    self.allocator.free(kv.value_ptr.*);
                }
                collected.deinit(self.allocator);
            }
            try router_mod.collectNamedRoutes(self.allocator, self.cfg.routes, "", null, &collected);
            var it = collected.iterator();
            while (it.next()) |kv| {
                try eng.addRoute(kv.key_ptr.*, kv.value_ptr.*);
            }
        }
        if (self.owned_templates) |*t| t.deinit();
        self.owned_templates = eng;
        self.templates = &self.owned_templates.?;
    }

    /// Connects every configured subsystem that is not already set (used when `auto_connect = true`).
    pub fn connectConfigured(self: *AppState) !void {
        if (self.db == null and self.cfg.db != null) _ = try self.connectDb();
        if (self.storage == null and self.cfg.storage != null) _ = try self.connectStorage();
        if (self.redis == null and self.cfg.redis != null) _ = try self.connectRedis();
        if (self.cache == null and self.cfg.cache != null) _ = try self.connectCache();
    }

    /// Attaches a typed application state pointer (e.g. HTTP clients, feature flags, a custom pool).
    pub fn setState(self: *AppState, comptime T: type, ptr: *T) void {
        self.user_state = @ptrCast(ptr);
        self.user_state_type = @typeName(T);
    }

    /// Returns the typed application state, or `null` if unset or a different type.
    pub fn state(self: *const AppState, comptime T: type) ?*T {
        const ptr = self.user_state orelse return null;
        const tid = self.user_state_type orelse return null;
        if (!std.mem.eql(u8, tid, @typeName(T))) return null;
        return @ptrCast(@alignCast(ptr));
    }

    /// Emits an observable event with an optional raw/JSON payload to all matching listeners.
    pub fn emit(self: *const AppState, event_name: []const u8, payload: []const u8) !void {
        if (self.events) |bus| {
            try bus.emit(event_name, payload);
        }
    }

    /// Emits an observable event with a JSON-serialized Zig value `value` to all matching listeners.
    pub fn emitJson(self: *const AppState, event_name: []const u8, value: anytype) !void {
        if (self.events) |bus| {
            try bus.emitJson(event_name, value);
        }
    }

    /// Releases every resource Korent opened (user-managed resources set via `setDb` are left alone).
    pub fn deinit(self: *AppState) void {
        if (self.http_pool) |*pool| pool.deinit();
        self.http_pool = null;
        if (self.owned_templates) |*t| t.deinit();
        self.owned_templates = null;
        if (self.owned_mem_cache) |*mc| mc.deinit();
        self.owned_mem_cache = null;
        if (self.owned_cache_redis) |*rc| rc.deinit();
        self.owned_cache_redis = null;
        if (self.owned_redis) |*rc| rc.deinit();
        self.owned_redis = null;
        if (self.owns_db) {
            if (self.db) |d| d.deinit();
        }
        self.db = null;
        self.owns_db = false;
        self.cache = null;
        self.redis = null;
        self.jobs = null;
        self.templates = null;
    }
};

/// Runs `before_startup` hooks, auto-connects (if enabled), then runs `after_startup` hooks.
pub fn startup(app: *AppState) !void {
    try app.initTemplates();
    for (app.cfg.before_startup) |hook| try hook(app);
    if (app.cfg.auto_connect) try app.connectConfigured();
    for (app.cfg.after_startup) |hook| try hook(app);
}

/// Runs `before_shutdown` hooks in reverse registration order; errors are logged, not propagated.
pub fn shutdown(app: *AppState) void {
    var i: usize = app.cfg.before_shutdown.len;
    while (i > 0) {
        i -= 1;
        app.cfg.before_shutdown[i](app) catch |err| {
            std.log.err("before_shutdown hook #{d} failed: {}", .{ i, err });
        };
    }
}

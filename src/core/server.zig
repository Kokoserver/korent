//! HTTP server bootstrap, route mounting, built-in probes (`/health`, `/ready`),
//! OpenAPI/Docs endpoints, middleware dispatch, and graceful POSIX signal shutdown.

const std = @import("std");
const builtin = @import("builtin");
const httpz = @import("httpz");
const config = @import("config.zig");
const router_mod = @import("router.zig");
const openapi = @import("../docs/openapi.zig");
const context_mod = @import("context.zig");
const Context = context_mod.Context;
const db_pool = @import("../db/pool.zig");
const Storage = @import("../storage/storage.zig").Storage;
const redis_mod = @import("../jobs/redis.zig");
const cache_mod = @import("../cache/cache.zig");
const JobQueue = @import("../jobs/queue.zig").JobQueue;
const middleware = @import("middleware.zig");
const ws = @import("../realtime/websocket.zig");
const template_mod = @import("../template/engine.zig");

/// Shared server state passed by `http.zig` into every route action and WebSocket upgrade.
pub const Handler = struct {
    pub const WebsocketHandler = ws.Client;

    io: std.Io,
    debug: bool = false,
    auth: ?config.AuthConfig = null,
    db: ?db_pool.Database = null,
    storage: ?Storage = null,
    redis: ?*redis_mod.Client = null,
    cache: ?cache_mod.Cache = null,
    jobs: ?JobQueue = null,
    cors: ?config.CorsConfig = null,
    csrf: ?config.CsrfConfig = null,
    rate_limit: ?config.RateLimitConfig = null,
    middleware: []const config.MiddlewareFn = &.{},
    hub: ?*ws.Hub = null,
    livekit: ?config.LiveKitConfig = null,
    templates: ?*const template_mod.Engine = null,
    openapi_json: ?[]const u8 = null,
    docs_html: ?[]const u8 = null,

    /// Wraps every matched route with middleware and structured request timing logs.
    pub fn dispatch(
        self: *Handler,
        action: httpz.Action(*Handler),
        req: *httpz.Request,
        res: *httpz.Response,
    ) !void {
        // Step 1: Reset thread-local request user slot and record monotonic start timestamp.
        context_mod.resetRequestUser();
        defer context_mod.resetRequestUser();
        const start = std.Io.Clock.awake.now(self.io).toMilliseconds();

        // Step 2: Run built-in middleware, then any user-configured global middleware.
        var should_continue = try middleware.beforeRequest(
            self.io,
            req,
            res,
            self.cors,
            self.csrf,
            self.rate_limit,
            self.redis,
            self.debug,
        );
        if (should_continue and self.middleware.len > 0) {
            var ctx = Context{
                .req = req,
                .res = res,
                .arena = req.arena,
                .io = self.io,
                .debug = self.debug,
                .auth = self.auth,
                .db = if (self.db) |db| db.forRequest(req.arena) else null,
                .storage = self.storage,
                .redis = self.redis,
                .cache = self.cache,
                .jobs = self.jobs,
                .hub = self.hub,
                .livekit = self.livekit,
                .templates = self.templates,
            };
            for (self.middleware) |mw| {
                if (!(try mw(&ctx))) {
                    should_continue = false;
                    break;
                }
            }
        }
        if (should_continue) {
            try action(self, req, res);
        }

        // Step 3: Log method, path, status code, and latency in milliseconds.
        const elapsed_ms = std.Io.Clock.awake.now(self.io).toMilliseconds() - start;
        std.log.info("{s} {s} -> {d} ({d}ms)", .{
            @tagName(req.method),
            req.url.path,
            res.status,
            elapsed_ms,
        });
    }

    /// Default JSON 404 handler for unmatched paths.
    pub fn notFound(_: *Handler, _: *httpz.Request, res: *httpz.Response) !void {
        res.status = 404;
        try res.json(.{ .detail = "Not Found" }, .{});
    }

    /// Default JSON 500 handler for uncaught errors returned by route actions.
    pub fn uncaughtError(_: *Handler, req: *httpz.Request, res: *httpz.Response, err: anyerror) void {
        std.log.err("500 on {s}: {}", .{ req.url.path, err });
        res.status = 500;
        res.json(.{ .detail = "Internal Server Error" }, .{}) catch {};
    }
};

fn serveOpenApi(h: *Handler, _: *httpz.Request, res: *httpz.Response) !void {
    res.status = 200;
    res.content_type = .JSON;
    res.body = h.openapi_json orelse "{}";
}

fn serveDocs(h: *Handler, _: *httpz.Request, res: *httpz.Response) !void {
    res.status = 200;
    res.content_type = .HTML;
    res.body = h.docs_html orelse openapi.ui_html;
}

/// Liveness probe handler (`GET /health`).
pub fn serveHealth(_: *Handler, _: *httpz.Request, res: *httpz.Response) !void {
    res.status = 200;
    try res.json(.{ .status = "ok" }, .{});
}

/// Readiness probe handler (`GET /ready`) that verifies Postgres and Redis connectivity.
pub fn serveReady(h: *Handler, _: *httpz.Request, res: *httpz.Response) !void {
    // Step 1: Ping database if configured.
    var db_ok = true;
    if (h.db) |db| {
        db_ok = db.ping(res.arena);
    }

    // Step 2: Ping Redis if configured.
    var redis_ok = true;
    if (h.redis) |rc| {
        if (rc.get(res.arena, "__korent_ping__")) |val| {
            if (val) |v| res.arena.free(v);
        } else |_| {
            redis_ok = false;
        }
    }

    // Step 3: Return 200 when all configured dependencies are healthy, otherwise 503.
    const healthy = db_ok and redis_ok;
    res.status = if (healthy) 200 else 503;
    try res.json(.{
        .status = if (healthy) "ready" else "degraded",
        .db = db_ok,
        .redis = redis_ok,
    }, .{});
}

var active_server: ?*httpz.Server(*Handler) = null;

fn installSignalHandlers(srv: *httpz.Server(*Handler)) void {
    active_server = srv;
    if (builtin.os.tag != .windows) {
        const S = struct {
            fn handle(_: std.posix.SIG) callconv(.c) void {
                if (active_server) |s| {
                    std.debug.print("\nShutting down Korent gracefully...\n", .{});
                    s.stop();
                }
            }
        };
        const act = std.posix.Sigaction{
            .handler = .{ .handler = S.handle },
            .mask = std.posix.sigemptyset(),
            .flags = 0,
        };
        std.posix.sigaction(std.posix.SIG.INT, &act, null);
        std.posix.sigaction(std.posix.SIG.TERM, &act, null);
    }
}

/// Initializes all configured subsystems, mounts routes, and starts the blocking HTTP server.
pub fn run(io: std.Io, allocator: std.mem.Allocator, cfg: config.Config) !void {
    if (cfg.auth) |auth_cfg| try auth_cfg.validate();

    // Step 1: Pre-generate OpenAPI spec and docs HTML once at startup if enabled.
    var openapi_json: ?[]u8 = null;
    defer if (openapi_json) |buf| allocator.free(buf);

    var docs_html: ?[]u8 = null;
    defer if (docs_html) |buf| allocator.free(buf);

    if (cfg.docs) |d| {
        openapi_json = try openapi.buildSpecJson(allocator, d, cfg.routes, cfg.auth != null);
        if (!std.mem.eql(u8, d.openapi_path, "/openapi.json")) {
            docs_html = try openapi.buildDocsHtml(allocator, d);
        }
    }

    // Step 2: Connect optional subsystems (Database, Storage, Redis, WebSocket Hub).
    var db_conn: ?db_pool.Database = null;
    if (cfg.db) |db_cfg| {
        db_conn = try db_pool.connect(io, allocator, db_cfg);
    }
    defer if (db_conn) |d| d.deinit();

    const storage_inst: ?Storage = if (cfg.storage) |s_cfg| try Storage.init(io, s_cfg) else null;

    var redis_client: ?redis_mod.Client = null;
    if (cfg.redis) |r_cfg| {
        redis_client = try redis_mod.Client.connect(io, r_cfg);
    }
    defer if (redis_client) |*rc| rc.deinit();

    const redis_ptr: ?*redis_mod.Client = if (redis_client != null) &redis_client.? else null;
    const jobs_inst: ?JobQueue = if (redis_ptr) |rp| .{ .client = rp } else null;

    var mem_cache: ?cache_mod.MemoryCache = null;
    defer if (mem_cache) |*mc| mc.deinit();
    const cache_inst: ?cache_mod.Cache = if (cfg.cache) |c_cfg| switch (c_cfg) {
        .memory => |mc| blk: {
            mem_cache = cache_mod.MemoryCache.init(io, allocator, mc.max_entries);
            break :blk .{ .memory = &mem_cache.? };
        },
        .redis => if (redis_ptr) |rp| .{ .redis = rp } else return error.RedisNotConfigured,
    } else null;

    var hub = ws.Hub.init(io, allocator);
    defer hub.deinit();

    var template_inst: ?template_mod.Engine = null;
    if (cfg.templates) |t_cfg| {
        var eng = try template_mod.Engine.initEmbedded(allocator, t_cfg.embedded);
        eng.io = io;
        eng.dir = t_cfg.dir;
        template_inst = eng;
    }
    defer if (template_inst) |*t| t.deinit();
    const templates_ptr: ?*const template_mod.Engine = if (template_inst != null) &template_inst.? else null;

    // Step 3: Resolve auto cookie_secure based on cfg.debug and initialize the http.zig server.
    var resolved_auth = cfg.auth;
    if (resolved_auth) |*a| {
        if (a.cookie_secure == null) a.cookie_secure = !cfg.debug;
    }

    var handler = Handler{
        .io = io,
        .debug = cfg.debug,
        .auth = resolved_auth,
        .db = db_conn,
        .storage = storage_inst,
        .redis = redis_ptr,
        .cache = cache_inst,
        .jobs = jobs_inst,
        .cors = cfg.cors,
        .csrf = cfg.csrf,
        .rate_limit = cfg.rate_limit,
        .middleware = cfg.middleware,
        .hub = &hub,
        .livekit = cfg.livekit,
        .templates = templates_ptr,
        .openapi_json = openapi_json,
        .docs_html = docs_html,
    };
    var server = try httpz.Server(*Handler).init(
        io,
        allocator,
        .{ .address = if (cfg.bind_all) .all(cfg.port) else .localhost(cfg.port) },
        &handler,
    );
    defer {
        server.stop();
        server.deinit();
    }

    // Step 4: Mount user routes, built-in health probes, and optional docs endpoints.
    var router = try server.router(.{});
    try mountRoutes(allocator, router, "", cfg.routes);
    router.get("/health", serveHealth, .{});
    router.get("/ready", serveReady, .{});

    if (cfg.docs) |d| {
        router.get(d.openapi_path, serveOpenApi, .{});
        router.get(d.path, serveDocs, .{});
        std.debug.print("Korent docs available at http://127.0.0.1:{d}{s}\n", .{ cfg.port, d.path });
    }

    // Step 5: Install SIGINT/SIGTERM handlers and start serving requests.
    installSignalHandlers(&server);
    defer active_server = null;

    if (cfg.on_shutdown) |shutdown| {
        defer _ = shutdown(io, allocator) catch |err| {
            std.log.err("Application shutdown callback failed: {}", .{err});
        };
    }
    if (cfg.on_startup) |startup| {
        try startup(io, allocator);
    }

    std.debug.print("Korent listening on http://127.0.0.1:{d}\n", .{cfg.port});
    try server.listen();
}

fn mountRoutes(
    allocator: std.mem.Allocator,
    router: *httpz.Router(*Handler, router_mod.ActionFn),
    prefix: []const u8,
    routes: []const router_mod.Route,
) !void {
    for (routes) |route| {
        switch (route) {
            .path => |p| {
                const full = try std.fmt.allocPrint(allocator, "{s}{s}", .{ prefix, p.pattern });
                switch (p.method) {
                    .GET => router.get(full, p.action, .{}),
                    .POST => router.post(full, p.action, .{}),
                    .PUT => router.put(full, p.action, .{}),
                    .PATCH => router.patch(full, p.action, .{}),
                    .DELETE => router.delete(full, p.action, .{}),
                    .HEAD => router.head(full, p.action, .{}),
                    .OPTIONS => router.options(full, p.action, .{}),
                    else => {},
                }
            },
            .include => |inc| {
                const next = try std.fmt.allocPrint(allocator, "{s}{s}", .{ prefix, inc.prefix });
                try mountRoutes(allocator, router, next, inc.routes);
            },
        }
    }
}

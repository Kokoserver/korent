//! HTTP server bootstrap, route mounting, built-in probes (`/health`, `/ready`),
//! OpenAPI/Docs endpoints, middleware dispatch, and graceful POSIX signal shutdown.
//!
//! Zig 0.17.0 learning references:
//! - `std.Io.Clock` monotonic timestamps: https://ziglang.org/documentation/0.17.0/std/#std.Io.Clock
//! - `std.heap.ArenaAllocator`: https://ziglang.org/documentation/0.17.0/std/#std.heap.ArenaAllocator
//! - `std.atomic.Value`: https://ziglang.org/documentation/0.17.0/std/#std.atomic.Value
//!
//! Assumptions & invariants:
//! - `req.arena` is a per-request arena reset by `http.zig` after sending the response;
//!   handlers and middleware allocate request-scoped state from it freely.
//! - Signal shutdown hooks (`active_server`) are single-process global atomics and keep
//!   the signal handler strictly async-signal-safe (no heap allocation or stdio).
//!
//! Contributor notes (Request Lifecycle):
//! Every incoming HTTP request flows through `Handler.dispatch` in this order:
//!   1. Reset the thread-local request user slot (`context.resetRequestUser`).
//!   2. Run built-in middleware (`middleware.beforeRequest`: Request-ID, OWASP headers,
//!      CORS preflight, CSRF Origin/Referer check, Redis fixed-window rate limit).
//!   3. Run user-configured global middleware (`Config.middleware`) in declaration order.
//!   4. Invoke the comptime-generated `httpz.Action(*Handler)` created by `router.zig`.
//!   5. Emit structured method/path/status/latency access log.
//! Returning `false` from any middleware short-circuits subsequent middleware and the action.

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
const lifecycle = @import("lifecycle.zig");
const metrics_mod = @import("metrics.zig");
const errors_mod = @import("errors.zig");
const observables = @import("observables.zig");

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
    compression: ?config.CompressionConfig = null,
    rate_limit: ?config.RateLimitConfig = null,
    rate_limiter: ?*middleware.MemoryRateLimiter = null,
    middleware: []const config.MiddlewareFn = &.{},
    not_found_handler: ?config.NotFoundFn = null,
    error_handler: ?config.ErrorHandlerFn = null,
    hub: ?*ws.Hub = null,
    livekit: ?config.LiveKitConfig = null,
    templates: ?*const template_mod.Engine = null,
    app: ?*lifecycle.AppState = null,
    events: ?*observables.EventBus = null,
    openapi_json: ?[]const u8 = null,
    docs_html: ?[]const u8 = null,
    metrics: ?*metrics_mod.Metrics = null,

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
        var uncaught = false;
        var elapsed_ms_cached: ?i64 = null;
        if (self.metrics) |m| m.beginRequest();
        defer if (self.metrics) |m| {
            const dur = elapsed_ms_cached orelse (std.Io.Clock.awake.now(self.io).toMilliseconds() - start);
            m.endRequest(if (uncaught) 500 else res.status, dur);
        };

        // Step 2: Run built-in middleware, then any user-configured global middleware.
        var should_continue = try middleware.beforeRequestWithLimiter(
            self.io,
            req,
            res,
            self.cors,
            self.csrf,
            self.rate_limit,
            self.redis,
            self.rate_limiter,
            self.debug,
        );
        if (should_continue and self.middleware.len > 0) {
            var ctx = self.makeContext(req, res);
            for (self.middleware) |mw| {
                if (!(try mw(&ctx))) {
                    should_continue = false;
                    break;
                }
            }
        }
        if (should_continue) {
            action(self, req, res) catch |err| {
                uncaught = true;
                return err;
            };
        }

        // Step 2b: Apply optional gzip response compression when eligible.
        try middleware.afterRequestCompress(req, res, self.compression);

        // Step 3: Log method, path, status code, and latency in milliseconds.
        const elapsed_ms = std.Io.Clock.awake.now(self.io).toMilliseconds() - start;
        elapsed_ms_cached = elapsed_ms;
        std.log.info("{s} {s} -> {d} ({d}ms)", .{
            @tagName(req.method),
            req.url.path,
            res.status,
            elapsed_ms,
        });
    }

    /// Constructs a per-request `Context` bound to `req.arena`.
    pub fn makeContext(self: *Handler, req: *httpz.Request, res: *httpz.Response) Context {
        return .{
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
            .app = self.app,
            .events = self.events,
        };
    }

    /// Default 404 handler with automatic HTML/JSON negotiation (or user-configured `not_found_handler`).
    pub fn notFound(self: *Handler, req: *httpz.Request, res: *httpz.Response) !void {
        if (self.not_found_handler) |custom| {
            var ctx = self.makeContext(req, res);
            res.status = 404;
            try custom(&ctx);
            return;
        }
        errors_mod.sendError(req, res, self.templates, self.debug, 404, null, null);
    }

    /// Default 500 handler with automatic HTML/JSON negotiation (or user-configured `error_handler`).
    pub fn uncaughtError(self: *Handler, req: *httpz.Request, res: *httpz.Response, err: anyerror) void {
        if (!builtin.is_test) {
            std.log.err("500 on {s}: {}", .{ req.url.path, err });
        }
        if (self.error_handler) |custom| {
            var ctx = self.makeContext(req, res);
            res.status = 500;
            custom(&ctx, err);
            return;
        }
        errors_mod.sendError(req, res, self.templates, self.debug, 500, null, err);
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

/// Liveness probe handler (`GET /health`, zero-allocation static payload).
pub fn serveHealth(_: *Handler, _: *httpz.Request, res: *httpz.Response) !void {
    res.status = 200;
    res.content_type = .JSON;
    res.body = "{\"status\":\"ok\"}";
}

/// Prometheus text exposition handler (`GET /metrics`).
pub fn serveMetrics(h: *Handler, req: *httpz.Request, res: *httpz.Response) !void {
    const m = h.metrics orelse {
        res.status = 404;
        res.content_type = .JSON;
        res.body = "{\"detail\":\"Metrics not enabled\"}";
        return;
    };
    res.status = 200;
    res.header("Content-Type", "text/plain; version=0.0.4; charset=utf-8");
    res.body = try m.formatPrometheus(req.arena);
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
        redis_ok = rc.ping(res.arena) catch false;
    }

    // Step 3: Return 200 when all configured dependencies are healthy, otherwise 503.
    res.content_type = .JSON;
    if (db_ok and redis_ok) {
        res.status = 200;
        res.body = "{\"status\":\"ready\",\"db\":true,\"redis\":true}";
    } else if (db_ok) {
        res.status = 503;
        res.body = "{\"status\":\"degraded\",\"db\":true,\"redis\":false}";
    } else if (redis_ok) {
        res.status = 503;
        res.body = "{\"status\":\"degraded\",\"db\":false,\"redis\":true}";
    } else {
        res.status = 503;
        res.body = "{\"status\":\"degraded\",\"db\":false,\"redis\":false}";
    }
}

var active_server: std.atomic.Value(?*httpz.Server(*Handler)) = .init(null);
var stop_in_progress: std.atomic.Value(bool) = .init(false);

fn installSignalHandlers(srv: *httpz.Server(*Handler)) void {
    stop_in_progress.store(false, .release);
    active_server.store(srv, .release);
    if (builtin.os.tag == .windows) {
        const S = struct {
            extern "kernel32" fn SetConsoleCtrlHandler(
                HandlerRoutine: ?*const fn (dwCtrlType: std.os.windows.DWORD) callconv(.winapi) std.os.windows.BOOL,
                Add: std.os.windows.BOOL,
            ) callconv(.winapi) std.os.windows.BOOL;

            fn handle(_: std.os.windows.DWORD) callconv(.winapi) std.os.windows.BOOL {
                if (active_server.swap(null, .acq_rel)) |s| {
                    stop_in_progress.store(true, .release);
                    defer stop_in_progress.store(false, .release);
                    s.stop();
                    return .TRUE;
                }
                return .TRUE;
            }
        };
        _ = S.SetConsoleCtrlHandler(S.handle, .TRUE);
    } else {
        const S = struct {
            // Keep signal handler async-signal-safe: avoid stdio/allocations here.
            fn handle(_: std.posix.SIG) callconv(.c) void {
                if (active_server.swap(null, .acq_rel)) |s| {
                    stop_in_progress.store(true, .release);
                    defer stop_in_progress.store(false, .release);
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

    // Step 2: Run FastAPI-style lifecycle: before_startup hooks -> optional auto-connect -> after_startup hooks.
    var event_bus = observables.EventBus.init(io, allocator, cfg.listeners);
    defer event_bus.deinit();

    var app_state = lifecycle.AppState.init(io, allocator, &cfg);
    app_state.events = &event_bus;
    event_bus.app = &app_state;
    defer app_state.deinit();
    try lifecycle.startup(&app_state);
    defer lifecycle.shutdown(&app_state);

    var hub = ws.Hub.init(io, allocator);
    defer hub.deinit();

    var mem_limiter: ?middleware.MemoryRateLimiter = if (cfg.rate_limit) |rl|
        if (app_state.redis == null) middleware.MemoryRateLimiter.init(io, allocator, rl.max_memory_keys) else null
    else
        null;
    defer if (mem_limiter) |*ml| ml.deinit();

    // Step 3: Resolve auto cookie_secure based on cfg.debug and initialize the http.zig server.
    var resolved_auth = cfg.auth;
    if (resolved_auth) |*a| {
        if (a.cookie_secure == null) a.cookie_secure = !cfg.debug;
    }

    var metrics_store = metrics_mod.Metrics{};

    var handler = Handler{
        .io = io,
        .debug = cfg.debug,
        .auth = resolved_auth,
        .db = app_state.db,
        .storage = app_state.storage,
        .redis = app_state.redis,
        .cache = app_state.cache,
        .jobs = app_state.jobs,
        .cors = cfg.cors,
        .csrf = cfg.csrf,
        .compression = cfg.compression,
        .rate_limit = cfg.rate_limit,
        .rate_limiter = if (mem_limiter) |*ml| ml else null,
        .middleware = cfg.middleware,
        .not_found_handler = cfg.not_found_handler,
        .error_handler = cfg.error_handler,
        .hub = &hub,
        .livekit = cfg.livekit,
        .templates = app_state.templates,
        .app = &app_state,
        .events = &event_bus,
        .openapi_json = openapi_json,
        .docs_html = docs_html,
        .metrics = if (cfg.metrics_path != null) &metrics_store else null,
    };
    // Declare route_arena before server so LIFO defer destroys server before freeing route patterns.
    var route_arena = std.heap.ArenaAllocator.init(allocator);
    defer route_arena.deinit();

    var server = try httpz.Server(*Handler).init(
        io,
        allocator,
        .{
            .address = if (cfg.bind_all) .all(cfg.port) else .localhost(cfg.port),
            .request = .{ .max_body_size = cfg.max_body_size },
            .timeout = .{
                .request = cfg.request_timeout_seconds,
                .keepalive = cfg.keepalive_timeout_seconds,
            },
            .thread_pool = .{ .count = cfg.worker_threads },
            .workers = .{ .count = cfg.io_workers },
        },
        &handler,
    );
    defer {
        // Ensure `server.stop()` is called at most once (http.zig's `stop()` is not idempotent)
        // and wait for any in-flight signal-handler `stop()` to finish before `server.deinit()`.
        if (active_server.swap(null, .acq_rel)) |s| {
            s.stop();
        }
        while (stop_in_progress.load(.acquire)) {
            std.atomic.spinLoopHint();
        }
        server.deinit();
    }

    // Step 4: Mount user routes, built-in health probes, and optional docs endpoints.
    var router = try server.router(.{});
    try mountRoutes(route_arena.allocator(), router, "", cfg.routes);
    router.get("/health", serveHealth, .{});
    router.get("/ready", serveReady, .{});
    if (cfg.metrics_path) |mpath| {
        router.get(mpath, serveMetrics, .{});
    }

    if (cfg.docs) |d| {
        router.get(d.openapi_path, serveOpenApi, .{});
        router.get(d.path, serveDocs, .{});
        std.debug.print("Korent docs available at http://127.0.0.1:{d}{s}\n", .{ cfg.port, d.path });
    }

    // Step 5: Install SIGINT/SIGTERM (or Windows Ctrl+C) handlers and start serving requests.
    installSignalHandlers(&server);

    defer if (cfg.on_shutdown) |legacy_shutdown| {
        legacy_shutdown(io, allocator) catch |err| {
            std.log.err("Application shutdown callback failed: {}", .{err});
        };
    };
    if (cfg.on_startup) |legacy_startup| {
        try legacy_startup(io, allocator);
    }

    std.debug.print("Korent listening on http://127.0.0.1:{d}\n", .{cfg.port});
    try server.listen();
}

/// Recursively mounts declarative `Route` trees onto the `http.zig` router.
/// Note: `httpz.Router` stores route pattern slices for the lifetime of the server, so
/// concatenated leaf patterns (`full`) are only allocated when `prefix.len > 0`, while
/// intermediate `.include` prefix buffers (`next`) are freed immediately after recursing.
fn mountRoutes(
    allocator: std.mem.Allocator,
    router: *httpz.Router(*Handler, router_mod.ActionFn),
    prefix: []const u8,
    routes: []const router_mod.Route,
) !void {
    for (routes) |route| {
        switch (route) {
            .path => |p| {
                const full = if (prefix.len == 0)
                    p.pattern
                else
                    try std.fmt.allocPrint(allocator, "{s}{s}", .{ prefix, p.pattern });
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
                if (prefix.len == 0) {
                    try mountRoutes(allocator, router, inc.prefix, inc.routes);
                } else {
                    const next = try std.fmt.allocPrint(allocator, "{s}{s}", .{ prefix, inc.prefix });
                    defer allocator.free(next);
                    try mountRoutes(allocator, router, next, inc.routes);
                }
            },
        }
    }
}

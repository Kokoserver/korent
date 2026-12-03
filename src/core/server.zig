const std = @import("std");
const builtin = @import("builtin");
const httpz = @import("httpz");
const config = @import("config.zig");
const router_mod = @import("router.zig");
const openapi = @import("../docs/openapi.zig");
const db_pool = @import("../db/pool.zig");
const Storage = @import("../storage/storage.zig").Storage;
const redis_mod = @import("../jobs/redis.zig");
const JobQueue = @import("../jobs/queue.zig").JobQueue;
const middleware = @import("middleware.zig");
const ws = @import("../realtime/websocket.zig");

pub const Handler = struct {
    pub const WebsocketHandler = ws.Client;

    io: std.Io,
    auth: ?config.AuthConfig = null,
    db: ?*db_pool.Pool = null,
    storage: ?Storage = null,
    redis: ?*redis_mod.Client = null,
    jobs: ?JobQueue = null,
    cors: ?config.CorsConfig = null,
    rate_limit: ?config.RateLimitConfig = null,
    hub: ?*ws.Hub = null,
    openapi_json: ?[]const u8 = null,
    docs_html: ?[]const u8 = null,

    pub fn dispatch(
        self: *Handler,
        action: httpz.Action(*Handler),
        req: *httpz.Request,
        res: *httpz.Response,
    ) !void {
        const start = std.Io.Clock.awake.now(self.io).toMilliseconds();

        const should_continue = try middleware.beforeRequest(
            self.io,
            req,
            res,
            self.cors,
            self.rate_limit,
            self.redis,
        );
        if (should_continue) {
            try action(self, req, res);
        }

        const elapsed_ms = std.Io.Clock.awake.now(self.io).toMilliseconds() - start;
        std.log.info("{s} {s} -> {d} ({d}ms)", .{
            @tagName(req.method),
            req.url.path,
            res.status,
            elapsed_ms,
        });
    }

    pub fn notFound(_: *Handler, _: *httpz.Request, res: *httpz.Response) !void {
        res.status = 404;
        try res.json(.{ .detail = "Not Found" }, .{});
    }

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

pub fn serveHealth(_: *Handler, _: *httpz.Request, res: *httpz.Response) !void {
    res.status = 200;
    try res.json(.{ .status = "ok" }, .{});
}

pub fn serveReady(h: *Handler, _: *httpz.Request, res: *httpz.Response) !void {
    var db_ok = true;
    if (h.db) |pool| {
        if (pool.row("SELECT 1", .{})) |maybe_row| {
            if (maybe_row) |r| {
                var row = r;
                row.deinit() catch {};
            }
        } else |_| {
            db_ok = false;
        }
    }

    var redis_ok = true;
    if (h.redis) |rc| {
        if (rc.get(res.arena, "__korent_ping__")) |val| {
            if (val) |v| res.arena.free(v);
        } else |_| {
            redis_ok = false;
        }
    }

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

pub fn run(io: std.Io, allocator: std.mem.Allocator, cfg: config.Config) !void {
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

    var pool: ?*db_pool.Pool = null;
    if (cfg.db) |db_cfg| {
        pool = try db_pool.connect(io, allocator, db_cfg);
    }
    defer if (pool) |p| p.deinit();

    const storage_inst: ?Storage = if (cfg.storage) |s_cfg| try Storage.init(io, s_cfg) else null;

    var redis_client: ?redis_mod.Client = null;
    if (cfg.redis) |r_cfg| {
        redis_client = try redis_mod.Client.connect(io, r_cfg);
    }
    defer if (redis_client) |*rc| rc.deinit();

    const redis_ptr: ?*redis_mod.Client = if (redis_client != null) &redis_client.? else null;
    const jobs_inst: ?JobQueue = if (redis_ptr) |rp| .{ .client = rp } else null;

    var hub = ws.Hub.init(io, allocator);
    defer hub.deinit();

    var handler = Handler{
        .io = io,
        .auth = cfg.auth,
        .db = pool,
        .storage = storage_inst,
        .redis = redis_ptr,
        .jobs = jobs_inst,
        .cors = cfg.cors,
        .rate_limit = cfg.rate_limit,
        .hub = &hub,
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

    var router = try server.router(.{});
    try mountRoutes(allocator, router, "", cfg.routes);
    router.get("/health", serveHealth, .{});
    router.get("/ready", serveReady, .{});

    if (cfg.docs) |d| {
        router.get(d.openapi_path, serveOpenApi, .{});
        router.get(d.path, serveDocs, .{});
        std.debug.print("Korent docs available at http://127.0.0.1:{d}{s}\n", .{ cfg.port, d.path });
    }

    installSignalHandlers(&server);
    defer active_server = null;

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

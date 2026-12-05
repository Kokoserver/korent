const std = @import("std");
const korent = @import("korent");

const Services = struct {
    greeting: []const u8,
    started: bool = false,
};

var services_store: Services = .{ .greeting = "hello from app state" };
var call_log: [8]u8 = undefined;
var call_len: usize = 0;

fn record(c: u8) void {
    call_log[call_len] = c;
    call_len += 1;
}

fn beforeA(app: *korent.AppState) anyerror!void {
    record('a');
    app.setState(Services, &services_store);
}

fn beforeB(_: *korent.AppState) anyerror!void {
    record('b');
}

fn afterC(app: *korent.AppState) anyerror!void {
    record('c');
    // auto_connect = true with a memory cache configured -> cache must be live here.
    if (app.cache == null) return error.CacheNotReady;
    app.state(Services).?.started = true;
}

fn shutdownD(_: *korent.AppState) anyerror!void {
    record('d');
}

fn shutdownE(_: *korent.AppState) anyerror!void {
    record('e');
}

test "lifecycle runs before_startup, auto_connect, after_startup, and reverse before_shutdown" {
    call_len = 0;
    const cfg = korent.Config{
        .cache = korent.MemoryCache(.{ .max_entries = 16 }),
        .before_startup = &.{ beforeA, beforeB },
        .after_startup = &.{afterC},
        .before_shutdown = &.{ shutdownD, shutdownE },
    };

    var app = korent.AppState.init(std.testing.io, std.testing.allocator, &cfg);
    defer app.deinit();

    try korent.lifecycle.startup(&app);
    korent.lifecycle.shutdown(&app);

    try std.testing.expectEqualStrings("abced", call_log[0..call_len]);
    try std.testing.expect(app.state(Services).?.started);
    try std.testing.expect(app.cache != null);
}

test "auto_connect = false leaves subsystems to the user" {
    const cfg = korent.Config{
        .auto_connect = false,
        .cache = korent.MemoryCache(.{}),
        .db = korent.Database(.{ .url = "postgres://u:p@127.0.0.1:1/none" }),
    };
    var app = korent.AppState.init(std.testing.io, std.testing.allocator, &cfg);
    defer app.deinit();

    try korent.lifecycle.startup(&app);
    try std.testing.expect(app.db == null);
    try std.testing.expect(app.cache == null);

    // User connects manually when they decide to.
    _ = try app.connectCache();
    try std.testing.expect(app.cache != null);
}

test "ctx.appState(T) exposes lifecycle state to handlers" {
    const cfg = korent.Config{};
    var app = korent.AppState.init(std.testing.io, std.testing.allocator, &cfg);
    defer app.deinit();
    app.setState(Services, &services_store);

    const H = struct {
        fn hello(ctx: *korent.Context) !void {
            const svc = ctx.appState(Services) orelse return ctx.serverError("missing state");
            try ctx.ok(.{ .msg = svc.greeting });
        }
    };

    var client = korent.TestClient.init(std.testing.allocator, .{ .io = std.testing.io, .app = &app });
    const res = try client.call(korent.Get("/hello", H.hello), .{});
    defer std.testing.allocator.free(res.body);
    try std.testing.expectEqual(@as(u16, 200), res.status);
    try std.testing.expect(std.mem.indexOf(u8, res.body, "hello from app state") != null);
}

test "RedisCacheWith uses a dedicated Redis config independent of Config.redis" {
    const shared = korent.RedisCache();
    try std.testing.expect(shared.redis == null);

    const dedicated = korent.RedisCacheWith(.{ .url = "redis://:cachepw@cache.internal:6380/2" });
    const r = dedicated.redis.?;
    try std.testing.expectEqualStrings("cache.internal", r.host);
    try std.testing.expectEqual(@as(u16, 6380), r.port);
    try std.testing.expectEqualStrings("cachepw", r.password.?);
    try std.testing.expectEqual(@as(u8, 2), r.db);

    const jobs = korent.Redis(.{ .url = "redis://127.0.0.1:6379/0" });
    try std.testing.expectEqual(@as(u8, 0), jobs.db);
}

test "Config and App expose beforeStartup, afterStartup, and beforeShutdown builder methods" {
    const cfg = (korent.Config{ .auto_connect = false })
        .beforeStartup(&.{ beforeA, beforeB })
        .afterStartup(&.{afterC})
        .beforeShutdown(&.{ shutdownD, shutdownE });
    try std.testing.expectEqual(@as(usize, 2), cfg.before_startup.len);
    try std.testing.expectEqual(@as(usize, 1), cfg.after_startup.len);
    try std.testing.expectEqual(@as(usize, 2), cfg.before_shutdown.len);

    var app = korent.Korent(.{ .auto_connect = false });
    _ = app.beforeStartup(&.{beforeA})
        .afterStartup(&.{afterC})
        .beforeShutdown(&.{shutdownD});
    try std.testing.expectEqual(@as(usize, 1), app.cfg.before_startup.len);
    try std.testing.expectEqual(@as(usize, 1), app.cfg.after_startup.len);
    try std.testing.expectEqual(@as(usize, 1), app.cfg.before_shutdown.len);
}

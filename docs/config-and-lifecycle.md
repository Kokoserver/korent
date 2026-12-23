# Configuration and lifecycle

## Loading Environment Variables (`korent.Env`)

Load `.env` files (with OS environment variables taking precedence):

```zig
const std = @import("std");
const korent = @import("korent");

pub fn main(init: std.process.Init) !void {
    var env = try korent.Env.load(init, ".env");
    defer env.deinit();

    const port = env.getInt(u16, "PORT", 8080);
    const debug = env.getBool("DEBUG", false);
    const db_url = env.getAny(&.{ "DATABASE_URL", "POSTGRES_URL" }, "sqlite://./dev.db");

    var app = korent.Korent(.{
        .port = port,
        .debug = debug,
        .db = korent.Database(.{ .url = db_url }),
        .routes = korent.Routes(.{}),
    });
    defer app.deinit();
    try app.run(init);
}
```

Use `korent.Env.loadFiles(init, &.{ "../../.env", ".env" })` in monorepos to layer fallback `.env` files.

For example, put shared values in `../../.env` and service overrides in `.env`. A variable supplied by the operating system takes precedence over either file. The [website lifecycle example](https://kokoserver.github.io/korent/docs/configuration#lifecycle) shows how to attach shared state. Shutdown hooks run in reverse order.

## `Config` Overview

All subsystems on `korent.Config` are opt-in:

- **HTTP server**: `port`, `bind_all`, `debug`, `max_body_size`, `request_timeout_seconds`, `keepalive_timeout_seconds`, `worker_threads`, `io_workers`.
- **Subsystems**: `docs`, `auth`, `db`, `storage`, `redis`, `cache`, `cors`, `csrf`, `compression`, `rate_limit`, `livekit`, `templates`, `metrics_path`.
- **App wiring**: `routes`, `middleware`, `not_found_handler`, `error_handler`, `listeners` (Observables), `models`, `migrations`, `seeders`, `workers`, `schedules`.

## Lifecycle Hooks & Custom Application State (`AppState`)

Register hooks with `before_startup`, `after_startup`, and `before_shutdown` (or chainable `app.beforeStartup(...)` / `app.afterStartup(...)` / `app.beforeShutdown(...)`):

```zig
const MyServices = struct {
    feature_flag: bool = true,
};

var services = MyServices{};

fn onAfterStartup(app: *korent.AppState) !void {
    app.setState(MyServices, &services);
}

fn onBeforeShutdown(app: *korent.AppState) !void {
    _ = app.state(MyServices);
    // Flush custom buffers before Korent closes DB/Redis pools
}
```

Inside any route handler, read custom state with `ctx.appState(MyServices)`.

Set `.auto_connect = false` on `Config` if you want to connect subsystems manually inside `before_startup` using `app.connectDb()`, `app.connectDbWith(cfg)`, `app.setDb(db)`, `app.connectRedis()`, `app.connectCache()`, `app.connectCacheRedisWith(cfg)`, or `app.connectStorage()`.

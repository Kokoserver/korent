<div align="center">

<h1>
  <a href="https://kokoserver.github.io/korent/">
    <img src="./website/static/logo.svg" alt="Korent" width="104" height="104" />
  </a>
  <br />
  Korent
</h1>

<p>
  <a href="https://kokoserver.github.io/korent/"><img src="https://img.shields.io/badge/docs-kokoserver.github.io-f59e0b?style=flat-square" alt="Documentation" /></a>
  <a href="https://ziglang.org/"><img src="https://img.shields.io/badge/Zig-0.17.0-f7a41d?style=flat-square&logo=zig&logoColor=white" alt="Zig 0.17.0" /></a>
  <a href="https://github.com/Kokoserver/korent/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/Kokoserver/korent/ci.yml?branch=main&style=flat-square&label=CI" alt="CI" /></a>
  <a href="https://github.com/Kokoserver/korent/releases"><img src="https://img.shields.io/badge/version-v0.16.11-blue?style=flat-square" alt="Version v0.16.11" /></a>
  <a href="https://github.com/Kokoserver/korent/blob/main/LICENSE"><img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="MIT License" /></a>
  <img src="https://img.shields.io/badge/platforms-linux%20%7C%20windows%20%7C%20macos-52525b?style=flat-square" alt="Supported Platforms" />
</p>

<p>
  <em>A batteries-included, compile-time-typed web framework for Zig.<br />
  Routing, validation, ORM (Postgres, SQLite &amp; MySQL), auth, Kora templates, realtime, and background jobs in one fast static binary.</em>
</p>

<p>
  <b>
    <a href="https://kokoserver.github.io/korent/">Documentation</a> &nbsp;|&nbsp;
    <a href="https://kokoserver.github.io/korent/docs/quickstart">Quick Start</a> &nbsp;|&nbsp;
    <a href="https://kokoserver.github.io/korent/docs/orm">ORM &amp; Migrations</a> &nbsp;|&nbsp;
    <a href="https://kokoserver.github.io/korent/playground">Playground</a> &nbsp;|&nbsp;
    <a href="https://kokoserver.github.io/korent/releases">Releases</a> &nbsp;|&nbsp;
    <a href="./examples/blog-api">Blog API Example</a> &nbsp;|&nbsp;
    <a href="./CONTRIBUTING.md">Contributing</a>
  </b>
</p>

</div>

---

## Features

- Typed routing, request validation, and automatic OpenAPI, TypeScript, and Valibot generation.
- Postgres, built-in SQLite3, and pooled/TLS MySQL ORM, schema-diff migrations, seeding, plus JWT, OAuth2, and server-side sessions.
- Kora HTML templates (with `{! csrf_field() !}`) and built-in SMTP for sending email over TLS. [SMTP guide](docs/smtp.md)
- Local and S3 storage, caching, `zstd`/`gzip`/`deflate` (+ pluggable Brotli) compression, and Redis background jobs with retries, DLQ, and cron schedules.
- WebSockets, server-sent events, and an outbound HTTP client.
- Health checks, metrics, and single-binary deploys. [Deployment guide](docs/deployment.md)

---

## Installation

### 1. Install the CLI (optional)

```bash
# macOS / Linux
curl -fsSL https://kokoserver.github.io/korent/install.sh | sh

# Windows (PowerShell)
irm https://kokoserver.github.io/korent/install.ps1 | iex
```

Then scaffold a new project:

```bash
korent new my-api          # Full modular layout (models/, routes/, services/)
korent new .               # Scaffold directly into the current directory
korent new my-api --simple # Minimal single-file starter
```

To update or uninstall the CLI:

```bash
# Update to the latest CLI release
korent update

# Uninstall (macOS / Linux)
curl -fsSL https://kokoserver.github.io/korent/uninstall.sh | sh

# Uninstall (Windows PowerShell)
irm https://kokoserver.github.io/korent/uninstall.ps1 | iex
```

### 2. Add Korent to an existing Zig project

Requires a [compatible Zig version](#versions) (currently **Zig 0.17.0**). Add Korent to your `build.zig.zon`:

```bash
# Zig 0.17.x (latest)
zig fetch --save "git+https://github.com/Kokoserver/korent#v0.16.11"

# Zig 0.16.0
zig fetch --save "git+https://github.com/Kokoserver/korent#v0.10.0"
```

Wire the module in your `build.zig`:

```zig
const korent_dep = b.dependency("korent", .{
    .target = target,
    .optimize = optimize,
});

exe.root_module.addImport("korent", korent_dep.module("korent"));
```

## Versions

| Zig | Korent | Branch | Status |
| --- | --- | --- | --- |
| `0.17.x` | | `main` | Development |
| `0.17.x` | [`v0.16.11`](https://github.com/Kokoserver/korent/releases/tag/v0.16.11) | | **Latest** |
| `0.16.0` | [`v0.10.0`](https://github.com/Kokoserver/korent/releases/tag/v0.10.0) | [`zig-0.16.0`](https://github.com/Kokoserver/korent/tree/zig-0.16.0) | Legacy |

---

## Quick Start

```zig
const std = @import("std");
const korent = @import("korent");
const v = korent.validation;

const CreateUser = struct {
    username: v.StringField(.{ .min_len = 3, .max_len = 30, .alphanumeric = true }),
    email: v.EmailField,
};

const ListQuery = struct {
    page: usize = 1,
    per_page: usize = 20,
    q: ?[]const u8 = null,
};

fn health(ctx: *korent.Context) !void {
    try ctx.ok(.{ .framework = "Korent", .status = "running" });
}

fn listUsers(ctx: *korent.Context, query: korent.QueryParams(ListQuery)) !void {
    try ctx.ok(.{
        .page = query.data.page,
        .per_page = query.data.per_page,
        .search = query.data.q,
    });
}

fn createUser(ctx: *korent.Context, body: korent.Body(CreateUser)) !void {
    try ctx.created(.{
        .username = body.data.username.value,
        .email = body.data.email.value,
    });
}

fn adminOnly(ctx: *korent.Context, admin: korent.RequireRole("admin")) !void {
    try ctx.ok(.{ .admin_id = admin.sub });
}

pub fn main(init: std.process.Init) !void {
    var env = try korent.Env.load(init, ".env");
    defer env.deinit();

    var app = korent.Korent(.{
        .port = env.getInt(u16, "PORT", 8080),
        .cors = korent.Cors(.{}),
        .docs = korent.Docs(.{ .title = "My Korent API", .version = "0.1.0" }),
        .metrics_path = "/metrics",
        .auth = korent.Auth(.{ .jwt_secret = env.get("JWT_SECRET", "dev-secret-change-me-in-production-32b") }),
        .routes = korent.Routes(.{
            korent.Get("/", health),
            korent.Include("/users", korent.Routes(.{
                korent.Get("", listUsers),
                korent.Post("", createUser),
            })).tag("Users"),
            korent.Get("/admin", adminOnly).tag("Admin"),
        }),
    });
    defer app.deinit();

    try app.run(init);
}
```

Start the server:

```bash
zig build run
```

Then open:

| Endpoint | Description |
| :--- | :--- |
| `http://127.0.0.1:8080/` | Your JSON API |
| `http://127.0.0.1:8080/docs` | Interactive Scalar OpenAPI 3.1 Docs |
| `http://127.0.0.1:8080/openapi.json` | Raw OpenAPI 3.1 Specification |
| `http://127.0.0.1:8080/health` | Liveness probe (`200 OK`) |
| `http://127.0.0.1:8080/ready` | Readiness probe (pings Postgres) |
| `http://127.0.0.1:8080/metrics` | Prometheus text metrics (when `metrics_path` is set) |

---

## Declarative Models, ORM & Migrations

Define tables directly as Zig structs. Korent generates `CREATE TABLE IF NOT EXISTS` DDL at comptime, supports `.default` on primary keys (so `Model(T).create` lets you omit `id`), strips `hidden` columns by default, and batch-loads relations without N+1 queries via `ModelRegistry`:

```zig
const m = korent.models;

const User = struct {
    pub const table_name = "users";
    pub const hidden = &.{"password_hash"};

    id: m.UuidField(.{ .primary_key = true, .default = "gen_random_uuid()" }),
    username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
    email: m.EmailField(.{ .unique = true }),
    password_hash: m.TextField(.{}),
    bio: ?m.TextField(.{}) = null,
};

const Post = struct {
    pub const table_name = "posts";

    id: m.UuidField(.{ .primary_key = true, .default = "gen_random_uuid()" }),
    user_id: m.ForeignKey(User, .{ .on_delete = .cascade, .index = true }),
    title: m.CharField(.{ .max_len = 200 }),
};

// Register auto-migration in Korent(.{ ... }):
// .migrations = korent.Migrations(.{
//     korent.autoMigration(1, "init_schema", .{ User, Post }),
// }),

fn getUserWithPosts(ctx: *korent.Context, user_id: korent.Uuid) !void {
    // SQL: SELECT id, username, email, bio FROM users WHERE id = $1 LIMIT 1
    const user = (try korent.Model(User).findById(ctx.db, user_id)) orelse return ctx.notFound("User not found");

    const posts = try korent.Model(User).hasMany(ctx.db, Post, .user_id, user_id);
    try ctx.ok(.{ .user = user, .posts = posts });
}
```

---

## Single-Binary CLI & Production Deployment

Every Korent binary ships with a built-in CLI:

```bash
zig build run -- serve                       # Start HTTP server (default)
zig build run -- routes                      # List all mounted routes
zig build run -- migrate                     # Apply pending SQL migrations (advisory-locked)
zig build run -- migrate:rollback            # Roll back the most recent migration
zig build run -- seed [name]                 # Run registered database seeders
zig build run -- db:reset [--seed]           # Roll back and re-apply all migrations
korent make:migration create_posts_table     # Generate a Laravel-style Blueprint migration file
zig build run -- worker                      # Start Redis background job worker
zig build run -- gen:ts src/lib/api.ts       # Generate typed TypeScript API client
zig build run -- gen:valibot src/lib/v.ts    # Generate Valibot v1 schemas
korent dev --ts api.ts --valibot v.ts        # Auto-reload and sync frontend types
korent test                                  # Run project unit & integration tests
korent new my-api                            # Scaffold a full scalable codebase
korent new .                                 # Scaffold directly into the current directory
korent new my-api --simple                   # Scaffold a minimal single-file starter
korent make:app billing                      # Generate a new domain module in src/apps/
korent deploy fly --app my-api               # Generate Dockerfile + Fly.io / Railway / VPS config
```

Build a static Linux release binary:

```bash
zig build -Doptimize=ReleaseFast -Dtarget=x86_64-linux-musl
docker build -t my-korent-app .
```

Ready-to-use `systemd` units are included in [`deploy/korent-api.service`](./deploy/korent-api.service) and [`deploy/korent-worker.service`](./deploy/korent-worker.service).

---

## Testing & Benchmarks

Test routes, middleware, cookies, validation, and JWT auth in memory without binding TCP sockets using `korent.TestClient`:

```bash
zig build test
zig build bench -Doptimize=ReleaseFast
```

See the full starter app with Postgres, Redis, and MinIO in [`examples/blog-api/`](./examples/blog-api/).

---

## Architecture

| Module | Path | Responsibility |
| :--- | :--- | :--- |
| **Core** | `src/core/` | Config, router, extractors, middleware, server, CLI, `.env`, lifecycle `AppState`, errors, flash, metrics, HTTP client, `date`, `str`, `utils`, JSON logger, static/SPA, HTTP status codes |
| **Validation** | `src/validation/` | Comptime field, array, nested struct, cross-field, and dynamic JSON object validators |
| **Auth** | `src/auth/` | Argon2id password hashing, HS256 access/refresh JWTs, Redis token revocation, OAuth2/OIDC PKCE |
| **Database** | `src/db/` | `pg.zig` pool, driver-agnostic `Database`, comptime `Model(T)` ORM, `ModelRegistry`, `Query(T)` + `Page(T)`, `Schema`/`Blueprint`, advisory-locked migrations |
| **Templates** | `src/template/` | Kora HTML template engine (strict variables, escaped interpolation, `@if`/`@for`/`@with`, `@props` slot components, `url_for`) |
| **Cache** | `src/cache/` | Unified `Cache` interface over bounded in-memory `MemoryCache` and shared/dedicated Redis |
| **Docs & Codegen** | `src/docs/` | Auto OpenAPI 3.1 JSON generator, embedded Scalar UI, TypeScript client (`tsgen`), Valibot schemas (`valibot`) |
| **Storage** | `src/storage/` | Unified `LocalStorage` (path-traversal safe) and pure-Zig AWS SigV4 `S3` client |
| **Jobs** | `src/jobs/` | Pure-Zig RESP2 `RedisClient` and `JobQueue` background worker |
| **Realtime** | `src/realtime/` | WebSocket room `WsHub`, Server-Sent Events (`sse.Stream`), and LiveKit calls/recording/webhooks |
| **Types** | `src/types/` | RFC 4122 `Uuid` and dynamic JSON `Dict` |
| **Testing** | `src/testing/` | In-memory `TestClient` (`call` and full route-tree `request`) |

---

## Roadmap

Korent is approaching its stable **`v1.0.0`** release. All core `0.x` milestones (PostgreSQL/SQLite3/MySQL ORM, schema-diff migrations, `zstd`/`gzip`/`deflate` compression, streaming uploads/downloads, Observables, one-command Fly/Railway/VPS deploy generator, HTTP/2 proxy guides, and the interactive playground) have shipped. Remaining work before `v1.0.0`:

- **API Stability & Polish**: Final public API audit and semantic versioning guarantees for `v1.0.0`.
- **Ecosystem & Examples**: Additional full-stack starter templates and community middleware/driver adapters.

Track progress or propose features on [GitHub Issues](https://github.com/Kokoserver/korent/issues) and [GitHub Discussions](https://github.com/Kokoserver/korent/discussions).

---

## Contributing & License

Contributions are welcome. See [CONTRIBUTING.md](./CONTRIBUTING.md) and [CHANGELOG.md](./CHANGELOG.md).

Licensed under the [MIT License](./LICENSE).

<div align="center">

<h1>⚡ Korent</h1>

<p>
  <a href="https://kokoserver.github.io/korent/"><img src="https://img.shields.io/badge/docs-kokoserver.github.io-f59e0b?style=flat-square" alt="Documentation" /></a>
  <a href="https://ziglang.org/"><img src="https://img.shields.io/badge/Zig-0.16.0-f7a41d?style=flat-square&logo=zig&logoColor=white" alt="Zig 0.16.0" /></a>
  <a href="https://github.com/Kokoserver/korent/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/Kokoserver/korent/ci.yml?branch=main&style=flat-square&label=CI" alt="CI" /></a>
  <a href="https://github.com/Kokoserver/korent/releases"><img src="https://img.shields.io/badge/version-v0.8.0-blue?style=flat-square" alt="Version v0.8.0" /></a>
  <a href="https://github.com/Kokoserver/korent/blob/main/LICENSE"><img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="MIT License" /></a>
  <img src="https://img.shields.io/badge/platforms-linux%20%7C%20windows%20%7C%20macos-52525b?style=flat-square" alt="Supported Platforms" />
</p>

<p>
  <em>A complete, compile-time-typed web framework for Zig 0.16.0.<br />
  Routing, validation, Postgres models, HTML templates, caching, and workers in one static binary.</em>
</p>

<p>
  <b>
    <a href="https://kokoserver.github.io/korent/">Documentation</a> &nbsp;|&nbsp;
    <a href="https://kokoserver.github.io/korent/docs/quickstart">Quick Start</a> &nbsp;|&nbsp;
    <a href="https://kokoserver.github.io/korent/docs/orm">ORM &amp; Migrations</a> &nbsp;|&nbsp;
    <a href="https://kokoserver.github.io/korent/llms.txt">LLM Index</a> &nbsp;|&nbsp;
    <a href="https://kokoserver.github.io/korent/llms-full.txt">Full LLM Docs</a> &nbsp;|&nbsp;
    <a href="./examples/blog-api">Blog API Example</a> &nbsp;|&nbsp;
    <a href="./CONTRIBUTING.md">Contributing</a>
  </b>
</p>

</div>

---

## ⚙️ Features

- **Comptime Routing**: Zero-reflection route matching, typed extractors, route groups, and custom middleware
- **Built-in Validation**: Declarative field, array, and nested object validation with automatic `422` errors
- **Automatic OpenAPI**: Auto-generated OpenAPI 3.1 specification with embedded Scalar `/docs` UI
- **Comptime ORM & Migrations**: Declarative models, auto-DDL, column exclusion, pagination, and advisory-locked migrations
- **Auth & Security**: Argon2id passwords, HS256 JWT access/refresh tokens, HttpOnly cookies, Redis revocation, CORS, CSRF, and rate limiting
- **Kora Templates & Components**: Built-in HTML template engine (`.kora`, `.kora.html`, or `.html`) with strict variables, escaped interpolation, brace-delimited control flow, components and slots, `url_for`, and automatic user context
- **Storage, Cache & Background Jobs**: Local disk, pure-Zig SigV4 S3, in-memory or dedicated Redis cache, and JSON worker queues
- **Realtime & HTTP Client**: Native WebSocket rooms (`WsHub`), Server-Sent Events (`SSE`), LiveKit calls, and outbound `ctx.http()`
- **Single-Binary Deploy**: Built-in CLI (`serve`, `migrate`, `worker`, `gen:ts`, `gen:valibot`), health probes, JSON logs, and `FROM scratch` Docker support
- **Cross-Platform**: Linux, Windows, and macOS on Zig 0.16.0

---

## 📦 Installation

Requires **Zig 0.16.0**. Add Korent to your `build.zig.zon`:

```bash
zig fetch --save "git+https://github.com/Kokoserver/korent#v0.3.0"
```

Wire the module in your `build.zig`:

```zig
const korent_dep = b.dependency("korent", .{
    .target = target,
    .optimize = optimize,
});

exe.root_module.addImport("korent", korent_dep.module("korent"));
```

---

## 🚀 Quick Start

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
        .auth = korent.Auth(.{ .jwt_secret = env.get("JWT_SECRET", "") }),
        .routes = korent.Routes(.{
            korent.Get("/", health),
            korent.Include("/users", korent.Routes(.{
                korent.Get("", listUsers),
                korent.Post("", createUser),
            })),
            korent.Get("/admin", adminOnly),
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
| `http://127.0.0.1:8080/ready` | Readiness probe (pings Postgres & Redis) |

---

## 🗄️ Declarative Models, ORM & Migrations

Define PostgreSQL tables directly as Zig structs. Korent auto-generates the `CREATE TABLE IF NOT EXISTS` DDL at comptime, omits `hidden` fields from reads and JSON by default, and supports explicit full-column reads with `includeAll()`:

```zig
const m = korent.models;

const User = struct {
    pub const table_name = "users";
    pub const hidden = &.{"password_hash"};

    id: m.UuidField(.{ .primary_key = true }),
    username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
    email: m.EmailField(.{ .unique = true }),
    password_hash: m.TextField(.{}),
    bio: ?m.TextField(.{}), // optional -> nullable column
};

const Post = struct {
    pub const table_name = "posts";

    id: m.UuidField(.{ .primary_key = true }),
    user_id: m.ForeignKey(User, .{ .on_delete = .cascade }),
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

## 🛠️ Single-Binary CLI & Production Deployment

Every Korent binary ships with a built-in CLI:

```bash
zig build run -- serve             # Start HTTP server (default)
zig build run -- routes            # List all mounted routes
zig build run -- migrate           # Apply pending SQL migrations (advisory-locked)
zig build run -- migrate:rollback  # Roll back the most recent migration
zig build run -- worker            # Start Redis background job worker
zig build run -- new my-api        # Scaffold a full scalable codebase (models/routes/services/migrations/tests)
zig build run -- new my-api --simple  # Scaffold a minimal single-file starter
```

Build a static Linux release binary (10 to 15 MB inside `FROM scratch`):

```bash
zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl
docker build -t my-korent-app .
```

Ready-to-use `systemd` units are included in [`deploy/korent-api.service`](./deploy/korent-api.service) and [`deploy/korent-worker.service`](./deploy/korent-worker.service).

---

## 🧪 Testing

Test routes, middleware, cookies, validation, and JWT auth in-memory with zero TCP sockets using `korent.TestClient`:

```bash
zig build test
```

See the full starter app with Postgres, Redis, and MinIO in [`examples/blog-api/`](./examples/blog-api/).

---

## 🏗️ Architecture

| Module | Path | Responsibility |
| :--- | :--- | :--- |
| **Core** | `src/core/` | Config, router, extractors, middleware, server, CLI, `.env`, JSON logger, static files, HTTP status codes |
| **Validation** | `src/validation/` | Comptime field, array, nested struct, and dynamic JSON object validators |
| **Auth** | `src/auth/` | Argon2id password hashing, HS256 access/refresh JWTs, Redis token revocation |
| **Database** | `src/db/` | `pg.zig` pool, comptime `Model(T)` ORM, `Query(T)` + `Page(T)`, `Schema`/`Blueprint`, migrations |
| **Docs** | `src/docs/` | Auto OpenAPI 3.1 JSON generator & embedded Scalar UI |
| **Storage** | `src/storage/` | Unified `LocalStorage` and pure-Zig AWS SigV4 `S3` client |
| **Jobs** | `src/jobs/` | Pure-Zig RESP2 Redis client and `JobQueue` background worker |
| **Realtime** | `src/realtime/` | WebSocket room `WsHub` and Server-Sent Events (`sse.Stream`) |
| **Testing** | `src/testing/` | In-memory `TestClient` |

---

## 🤝 Contributing & License

Contributions are welcome. See [CONTRIBUTING.md](./CONTRIBUTING.md) and [CHANGELOG.md](./CHANGELOG.md).

Licensed under the [MIT License](./LICENSE).

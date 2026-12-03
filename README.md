<div align="center">

<h1>⚡ Korent</h1>

<p>
  <a href="https://kokoserver.github.io/korent/"><img src="https://img.shields.io/badge/docs-kokoserver.github.io-f59e0b?style=flat-square" alt="Documentation" /></a>
  <a href="https://ziglang.org/"><img src="https://img.shields.io/badge/Zig-0.16.0-f7a41d?style=flat-square&logo=zig&logoColor=white" alt="Zig 0.16.0" /></a>
  <a href="https://github.com/Kokoserver/korent/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/Kokoserver/korent/ci.yml?branch=main&style=flat-square&label=CI" alt="CI" /></a>
  <a href="https://github.com/Kokoserver/korent/releases"><img src="https://img.shields.io/badge/version-v0.3.0-blue?style=flat-square" alt="Version v0.3.0" /></a>
  <a href="https://github.com/Kokoserver/korent/blob/main/LICENSE"><img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="MIT License" /></a>
  <img src="https://img.shields.io/badge/platforms-linux%20%7C%20windows%20%7C%20macos-52525b?style=flat-square" alt="Supported Platforms" />
</p>

<p>
  <em>Batteries-included, compile-time-typed web framework for Zig 0.16.0.<br />
  FastAPI ergonomics, Django-style models, and a single static binary.</em>
</p>

<p>
  <b>
    <a href="https://kokoserver.github.io/korent/">Documentation</a> &nbsp;|&nbsp;
    <a href="https://kokoserver.github.io/korent/docs/quickstart">Quick Start</a> &nbsp;|&nbsp;
    <a href="https://kokoserver.github.io/korent/docs/orm">ORM &amp; Migrations</a> &nbsp;|&nbsp;
    <a href="./examples/blog-api">Blog API Example</a> &nbsp;|&nbsp;
    <a href="./CONTRIBUTING.md">Contributing</a>
  </b>
</p>

</div>

---

## ✨ Features

- **Comptime Routing & Extractors** — Declarative `Korent(.{ ... })` config with `Get`, `Post`, `Put`, `Patch`, `Delete`, `Include`, `Guard`, `Static`, and `Ws`. Typed path params, `Body(T)`, `QueryParams(T)`, `AuthUser`, and `RequireRole("admin")` are resolved at compile time.
- **Django & Pydantic-Style Validation** — Nested structs, optionals (`?T`), `ArrayField`, `ObjectField`, `StringField`, `EmailField`, `UrlField`, `SlugField`, `PasswordField`, `PhoneField`, `DateField`, `ChoiceField`, `IntField`, and `FloatField` with automatic `422` dotted/indexed error responses.
- **Auto OpenAPI 3.1 & Interactive `/docs`** — Automatically generates `/openapi.json` and embeds Scalar UI at `/docs` directly from your handler signatures.
- **Django-Style Models & Comptime ORM** — Auto-generate PostgreSQL `CREATE TABLE` DDL from Zig structs (`korent.models` + `korent.autoMigration`), run advisory-locked transactional migrations + `migrate:rollback`, evolve schemas with `Schema.alter` / `createIndex`, exclude sensitive columns at the SQL level (`Model(T).exclude` / `select` + `pub const hidden`), paginate (`Page(T)`), and query comptime-verified relations (`hasMany`, `hasOne`, `belongsTo`).
- **Authentication & Security** — Argon2id password hashing, HS256 access & refresh JWTs with `jti` + Redis token revocation, secure `HttpOnly` cookie helpers, complete FastAPI/IANA `korent.status` constants, sanitized `X-Request-ID`, OWASP security headers, CORS, and Redis rate limiting.
- **Storage, Jobs & Realtime** — Unified `Storage` interface (`LocalStorage` + pure-Zig AWS SigV4 `S3` for AWS S3, Cloudflare R2, MinIO, Contabo), pure-Zig RESP2 Redis client, JSON `JobQueue` worker, WebSocket `WsHub` rooms, and Server-Sent Events (`korent.sse.Stream`).
- **Production Operations** — `.env` loader (12-factor OS precedence), `/health` & `/ready` probes, graceful `SIGINT`/`SIGTERM` shutdown, zero-allocation JSON logs, in-memory `TestClient`, multi-stage `FROM scratch` Dockerfile, and `systemd` service units.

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
        .auth = korent.Auth(.{ .jwt_secret = env.get("JWT_SECRET", "dev-secret") }),
        .routes = &.{
            korent.Get("/", health),
            korent.Include("/users", &.{
                korent.Get("", listUsers),
                korent.Post("", createUser),
            }),
            korent.Get("/admin", adminOnly),
        },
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

Define PostgreSQL tables directly as Zig structs. Korent auto-generates the `CREATE TABLE IF NOT EXISTS` DDL at comptime, strips `hidden` fields from JSON, and lets you exclude columns at the SQL `SELECT` level:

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
// .migrations = &.{ korent.autoMigration(1, "init_schema", .{ User, Post }) },

fn getUserWithPosts(ctx: *korent.Context, user_id: korent.Uuid) !void {
    const db = ctx.db orelse return ctx.serverError(null);

    // SQL: SELECT id, username, email, bio FROM users WHERE id = $1 LIMIT 1
    const user = (try korent.Model(User)
        .exclude(&.{.password_hash})
        .findById(db, ctx.arena, user_id)) orelse return ctx.notFound("User not found");

    const posts = try korent.Model(User).hasMany(db, ctx.arena, Post, .user_id, user_id);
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
zig build run -- new my-api        # Scaffold a new Korent app
```

Build a static Linux release binary (~10–15 MB inside `FROM scratch`):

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

Contributions are welcome—see [CONTRIBUTING.md](./CONTRIBUTING.md) and [CHANGELOG.md](./CHANGELOG.md).

Licensed under the [MIT License](./LICENSE).

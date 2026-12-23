---
name: korent
description: Build, debug, and deploy web APIs and full-stack apps with Korent, the batteries-included compile-time-typed web framework for Zig 0.17.0.
---

# Korent (Zig 0.17.0 Web Framework)

The [repository guide index](https://github.com/Kokoserver/korent/blob/main/docs/README.md) includes the CLI reference, the modular starter, and the LiveKit walkthrough.

Use this skill when writing or modifying applications built with **Korent** (`https://github.com/Kokoserver/korent`).

## Critical Zig 0.17.0 & Korent Rules

- **Target compiler**: **Zig 0.17.0**. Entrypoint is `pub fn main(init: std.process.Init) !void` using `init.gpa`, `init.io`, and `korent.Env.load(init, ".env")`.
- **ArrayLists**: `std.ArrayList(T) = .empty` (pass allocator to methods like `.append(allocator, item)`).
- **Validated inputs**: Call `.unwrap()` on `Body(T)`, `Form(T)`, `QueryParams(T)`, or `XmlBody(T)` to work with plain Zig values. Use `korent.unwrap(value)` for a single field or struct.
- **Routing & typed returns**: Return `!User`, `![]Post`, `!?User`, `!korent.Created(User)`, `!korent.NoContent`, or `!korent.Result(User)`. Use `korent.Param("slug", []const u8)` and `korent.Guard(mw, korent.Include("/api/v1/...", ...))`.
- **Observables (reactive events)**: Register listeners in `Config.listeners = korent.Listeners(.{ korent.Listen("user_registered", fn), korent.ListenSync("user.*", fn) })`. Attach `.emit("event")` / `.send("event")` / `.emitMany(&.{ ... })` to routes for auto-emit on `status < 400`, or emit manually via `ctx.emit` / `ctx.emitJson` / `app.emitJson`.
- **Database & ORM**: Supports PostgreSQL (`korent.Database(.{ .url = ... })`), built-in SQLite3 (`korent.Sqlite("./dev.db")`), and pure-Zig MySQL (`korent.Mysql(.{ ... })`). `UuidField`, `IntField`, `CharField`, `TextField`, and `BoolField` accept `.default` as either a SQL expression/literal (`"gen_random_uuid()"`, `"member"`) **or a Zig generator function** (e.g. `korent.Uuid.v4`, `fn () T`, `fn (std.Io) T`, `fn (std.mem.Allocator) !T`).
- **Migrations & Seeders**: `Config.models = korent.Models(.{ User, Post })` enables `make:migration <name> --diff`. `Config.seeders = korent.Seeders(.{ korent.Seed("name", fn) })` enables `seed [name]` and `db:reset [--seed]`.
- **Jobs, sessions, compression, and files**: `Worker.withRetry(...)`, `Config.schedules = korent.Schedules(...)`, `try ctx.session()`, `Config.compression = korent.Compression(.{})`, `ctx.saveMultipartTo(dir, opts)`, and `ctx.streamFile(path)`.
- **Deployment CLI**: `korent deploy <fly|railway|vps> [--app] [--bin] [--region] [--domain]` generates `Dockerfile` + platform config.

## Per-Page Markdown Documentation

Prefer fetching individual `.md` guides over scraping HTML:

- Index: `https://kokoserver.github.io/korent/llms.txt`
- Full bundle: `https://kokoserver.github.io/korent/llms-full.txt`
- Structured JSON index: `https://kokoserver.github.io/korent/docs-index.json`
- Single page pattern: `https://kokoserver.github.io/korent/docs/<slug>.md` (e.g. `quickstart.md`, `routing.md`, `orm.md`, `observables.md`, `deployment.md`)

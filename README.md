# Korent

Batteries-included, compile-time-typed web framework for Zig 0.16.0.

## Features

- **Core**: Declarative `Korent(.{ ... })` config, `http.zig` routing, `Include` grouping, hidden-arena `Context`, `Dict`, `Uuid`, and typed path parameters.
- **Validation & Docs**: Nested comptime field validation (`422` dotted error paths), auto OpenAPI 3.1 (`/openapi.json`), and embedded Scalar UI (`/docs`).
- **Auth**: Argon2id password hashing (`korent.password`), HS256 JWT (`korent.jwt`), and automatic `korent.AuthUser` extraction.
- **Database**: `pg.zig` connection pool, comptime `Model(T)` ORM, and advisory-locked transactional migrations.
- **Storage**: Unified `Storage` interface supporting `LocalStorage` and pure-Zig SigV4 `S3` (AWS S3, R2, MinIO, Contabo).
- **Jobs & Realtime**: Pure-Zig RESP2 Redis client, JSON `JobQueue` worker, WebSocket `WsHub` rooms (`korent.Ws`), and `Static` file serving.
- **Operations**: Request ID, security headers, CORS, Redis rate limiting, `.env` loader, `/health` & `/ready` probes, graceful shutdown, structured JSON logging, in-memory `TestClient`, and built-in CLI (`serve | worker | migrate | routes`).

## Install

```bash
zig fetch --save "git+https://github.com/<your-username>/korent#v0.1.0"
```

In your `build.zig`:

```zig
const korent_dep = b.dependency("korent", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("korent", korent_dep.module("korent"));
```

## Development

```bash
zig build test
zig build run -- routes
zig build run -- serve
zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl
```

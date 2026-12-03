# Contributing to Korent

Thanks for contributing to Korent!

## Prerequisites

- **Zig 0.16.0**
- Optional for live integration runs: Docker (`examples/blog-api/docker-compose.yml` starts Postgres 16, Redis 7, and MinIO).

## Project Layout

- `src/core/` — Config, router, extractors, middleware, server, CLI, `.env` loader, JSON logger, static files, HTTP status constants.
- `src/auth/` — Argon2id password hashing and HS256 JWT.
- `src/db/` — `pg.zig` pool, comptime `Model(T)` ORM, `Query(T)` builder, `Schema`/`Blueprint`, and transactional migrations.
- `src/validation/` — Comptime field, array, and object validators.
- `src/docs/` — OpenAPI 3.1 generator and embedded Scalar UI.
- `src/storage/` — `LocalBackend`, pure-Zig SigV4 `S3Backend`, and unified `Storage`.
- `src/jobs/` — Pure-Zig RESP2 Redis client and `JobQueue` worker.
- `src/realtime/` — WebSocket `Hub` and `Client`.
- `src/testing/` — In-memory `TestClient`.
- `tests/` — All unit and integration tests (imported via `tests/root.zig`).
- `examples/` — `minimal` and `blog-api` starter apps.

## Workflow

1. Add or update tests in `tests/` for any new feature or bug fix.
2. Run the full test suite and Linux musl cross-build before opening a PR:
   ```bash
   zig build test
   zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl
   ```
3. Use clear, small commits (`feat(scope): ...`, `fix(scope): ...`, `docs: ...`, `test: ...`).

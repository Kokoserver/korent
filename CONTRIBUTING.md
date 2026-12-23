# Contributing to Korent

Thanks for contributing to Korent!

## Prerequisites

- **Zig 0.17.0**
- Optional for live integration runs: Docker (`examples/blog-api/docker-compose.yml` starts Postgres 16, Redis 7, and MinIO).

## Project Layout

- `src/root.zig`: Public API facade re-exporting all subsystems.
- `src/core/`: Config, shared encoding/lookup helpers (`encoding.zig`), comptime router & extractors (`router.zig`, `router_meta.zig`), request context (`context.zig`), middleware pipeline (`middleware.zig`), server bootstrap (`server.zig`), CLI, `.env` loader, JSON logger, static asset routes (`static.zig`), XML codec (`xml.zig`), pure-Zig `zstd` (`zstd.zig`), HTTP status constants.
- `src/auth/`: Argon2id password hashing (`password.zig`), HS256 JWT (`jwt.zig`), and OAuth2 helpers (`oauth2.zig`).
- `src/cache/`: Unified `Cache` interface over bounded in-memory `MemoryCache` and Redis.
- `src/db/`: `pg.zig` pool (`pool.zig`), driver-agnostic `Database` vtable (`database.zig`), SQLite3 (`sqlite.zig`), pooled/TLS MySQL (`mysql.zig`), comptime projection & column-list builders (`projection.zig`), comptime `Model(T)` ORM (`model.zig`), `Query(T)` builder (`query.zig`), `Schema`/`Blueprint` (`schema.zig`), and transactional migrations (`migrate.zig`).
- `src/template/`: **Kora** HTML template engine (`lexer.zig` -> `parser.zig` -> `ast.zig` -> `engine.zig` / `expr.zig` / `filters.zig` / `value.zig`).
- `src/validation/`: Comptime field, array, and object validators (`fields.zig`).
- `src/docs/`: Shared docgen helpers (`common.zig`), OpenAPI 3.1 generator (`openapi.zig`), TypeScript client generator (`tsgen.zig`), Valibot schema generator (`valibot.zig`), and embedded Scalar UI.
- `src/storage/`: `LocalBackend`, pure-Zig SigV4 `S3Backend`, and unified `Storage`.
- `src/jobs/`: Pure-Zig RESP2 Redis client (`redis.zig`) and `JobQueue` worker + UTC cron (`queue.zig`).
- `src/realtime/`: WebSocket `Hub`/`Client` (`websocket.zig`), SSE (`sse.zig`), and LiveKit (`livekit.zig`).
- `src/types/`: `Uuid` (RFC 4122) and `Dict`.
- `src/testing/`: In-memory `TestClient`.
- `tests/`: All unit and integration tests (imported via `tests/root.zig`).
- `examples/`: `minimal` and `blog-api` starter apps.

## Architecture & Request Lifecycle

Understanding how a request flows through Korent makes it much easier to contribute:

1. **HTTP dispatch (`src/core/server.zig`)**: `Handler.dispatch` resets the thread-local request user slot, runs built-in middleware (`middleware.beforeRequest`), executes user `Config.middleware`, calls the matched `http.zig` action, and logs request latency.
2. **Comptime route wrapping (`src/core/router.zig`)**: Every `Get`/`Post`/`Put`/`Patch`/`Delete` inspects the handler's signature at comptime twice:
   - `wrap()` emits the runtime `ActionFn` (extractors, validation, error mapping, JSON serialization).
   - `extractMeta()` emits `RouteMeta` for OpenAPI, `gen:ts`, and `gen:valibot`.
3. **Memory ownership & critical invariants**:
   - **Per-request**: `ctx.arena` (`req.arena`) is freed automatically after each response. Never store slices allocated from `ctx.arena` in long-lived state (`AppState`, `MemoryCache`, `WsHub`). Use `jwt.verifyLeaky` on arena-backed request handlers so parsed claim strings don't require extra heap churn.
   - **Long-lived**: Subsystems initialized at startup (`Engine`, `MemoryCache`, `WsHub`, `PgDriver`) own their allocations and release them in `deinit()`.
   - **Concurrency & locking**: `MemoryCache` protects its entries with `std.Io.RwLock` (shared reads, exclusive writes with TOCTOU expired-entry recheck after upgrade). `WsHub` enforces lock order `Hub.mutex` -> `Room.mutex` and holds `Room.mutex` across broadcasts so `leave` cannot free a `*WsConn` mid-write. `redis.Client` serializes on `mutex` and resets `stream = null` on any partial-frame error to prevent RESP desynchronization.
   - **Hidden fields & immutability**: Both JSON (`PublicView`) and Kora (`Value.fromPublic`) strip `pub const hidden` and `projection.hidden_fields_marker` fields recursively. Chained `Route` builders (`.name().tag().returns()`) must forward every `RouteMeta` field.
   - **Stack fast paths**: `validation.validateStruct` allocates zero heap memory on valid structs; `Query` caps structured `.whereEq`/filter chains at 16 filters (`error.TooManyQueryFilters`).

## Zig 0.17.0 Language & Stdlib References

- Language Reference: https://ziglang.org/documentation/0.17.0/
- Standard Library Docs: https://ziglang.org/documentation/0.17.0/std/
- `comptime` & `@Type` / `@typeInfo`: https://ziglang.org/documentation/0.17.0/#comptime
- `std.heap.stackFallback` & `ArenaAllocator`: https://ziglang.org/documentation/0.17.0/std/#std.heap.stackFallback
- `std.Io.RwLock`, `Mutex`, and Networking: https://ziglang.org/documentation/0.17.0/std/#std.Io

## Performance Guidelines for Contributors

Korent targets low-latency, low-allocation hot paths:

- **Prefer comptime work**: Precompute static strings, column lists, lookup tables (`StaticStringMap`, hex tables), and base64 headers at comptime whenever possible.
- **Avoid per-request heap churn**:
  - Format small fixed-bound strings (Redis keys, `Max-Age`, numbers, UUIDs) on the stack with `std.fmt.bufPrint` before falling back to `allocPrint`.
  - Use static JSON literals for fixed error/health payloads (`res.content_type = .JSON; res.body = ...`) instead of `res.json(...)`.
  - Pre-size `ArrayList` or allocate exact lengths when building SQL, headers, or rendered templates.
  - Scan strings in chunks (`appendSlice`) rather than byte-by-byte (`append`) in escapers and parsers.
- **Benchmark hot paths**: Run `zig build bench -Doptimize=ReleaseFast` before and after performance-sensitive changes.

## Workflow

1. Add or update tests in `tests/` for any new feature or bug fix.
2. Document public APIs with `///` doc comments and explain non-obvious invariants or performance choices with concise `//!` / `//` comments.
3. Run the full test suite, benchmarks, and Linux musl cross-build before opening a PR:
   ```bash
   zig build test
   zig build bench -Doptimize=ReleaseFast
   zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl
   ```
4. Use clear, small commits (`feat(scope): ...`, `fix(scope): ...`, `perf(scope): ...`, `docs: ...`, `test: ...`).

## Documentation

Edit the website guides in `website/src/lib/docs` and the repository guides in `docs`. When both cover the same feature, link to the longer example instead of copying it. The website uses the repository skill and generates the downloadable guide Markdown from the web content.

```sh
cd website
pnpm install --frozen-lockfile
pnpm check
pnpm build
```

## Releases

Pushes to `main` that change `src/`, `build.zig`, or `build.zig.zon` trigger a patch release. The workflow updates the manifest, quickstart pin, and changelog in a release commit. It tests the code and checks all three binaries against the release tag before publishing. The Windows and Linux checks run the CLI, and the macOS check reads the embedded version.

Use **Release CLI Binaries → Run workflow** to verify the latest release without publishing. Clear **Build and verify the latest release without publishing** to retry a pending release. For a major or minor release, update the version files and push the release commit and its matching tag together.

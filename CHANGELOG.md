# Changelog

## v0.15.0 - 2026-12-18

### Added
- **Pure-Zig Zstandard (`zstd`), `deflate`, and pluggable Brotli (`br`) compression**: `Config.compression = korent.Compression(.{ ... })` now ships a zero-dependency pure-Zig RFC 8878 Zstandard encoder (`src/core/zstd.zig`), zlib `deflate` support, optional `brotli_encoder` hook for `Content-Encoding: br`, and full RFC 9110 `Accept-Encoding` quality-factor (`q`) negotiation (`br` > `zstd` > `gzip` > `deflate`).
- **Pooled & TLS-enabled MySQL/MariaDB driver**: `MysqlDriver` now maintains a thread-safe connection pool up to `cfg.pool_size` connections with lazy dial and automatic unhealthy-connection replacement, supports `mysqls://` / `?tls=true` / `?sslmode=require` TLS upgrades via MySQL `SSLRequest` + `std.crypto.tls.Client`, and handles `caching_sha2_password` + `AuthSwitchRequest`.
- **`korent test` CLI command**: Runs `zig build test` directly from the standalone `korent` CLI (forwarding extra flags such as `--summary all`).
- **Interactive Playground & mobile-responsive docs**: Added `/playground` to the documentation site for live browser previews of request validation, multi-DB SQL DDL (PostgreSQL / SQLite3 / MySQL), OpenAPI 3.1 + TypeScript codegen, and Kora HTML templates, alongside mobile navigation polish and the SVG K-bolt brand logo.
- **HTTP/2 & TLS reverse-proxy guides**: Added production Caddy, Nginx, and Traefik HTTP/2, WebSocket, and SSE configuration guides to `docs/deployment.md` and the docs website.
- **Expanded CI**: Added live MySQL 8.4 pool/transaction integration tests, `korent` CLI scaffold smoke tests (`new`, `make:app`, `deploy fly`), and website typecheck/build verification to `.github/workflows/ci.yml`.

### Fixed
- **MySQL multi-packet read hang**: Persisted `MysqlDriver`'s stream reader across packets so buffered bytes from multi-packet result sets are never discarded between reads.

## v0.14.0 - 2026-12-15

### Added
- **Feature-modular `korent new <app-name>` scaffold**: Generates a Ravyn/Django-inspired scalable layout (`src/configs/settings.zig`, `src/urls.zig`, `src/apps/health/`, and `src/apps/accounts/` with `mod.zig`, `models.zig`, `schemas.zig`, `service.zig`, `listeners.zig`, `v1/handlers.zig`, and `v1/urls.zig` using callable `.default = korent.Uuid.v4` and `.emit("account.registered")`).
- **Domain module generator CLI (`korent --app <name>` / `korent make:app <name>`)**: Scaffolds a new domain app under `src/apps/<name>/` (with `--dir` and `--version` flags) ready to mount in `src/urls.zig`.
- **Complete per-module documentation in `docs/` & Raw SQL reference**: Added `docs/README.md` plus dedicated guides for every subsystem (`raw-sql.md`, `project-structure.md`, `config-and-lifecycle.md`, `context-and-responses.md`, `middleware-and-security.md`, `sessions.md`, `observables.md`, `http-client.md`, `utilities.md`, `cli.md`, `validation.md`, `storage.md`, `caching.md`, `jobs.md`, `realtime.md`, `templates.md`, `testing.md`), and added the Raw SQL reference section to the website ORM docs and `llms.txt` / `SKILL.md`.

## v0.13.0 - 2026-12-15

### Added
- **Observables (reactive event-driven hooks)**: Built-in thread-safe `korent.EventBus`, `korent.Listen` / `korent.ListenSync` / `korent.ListenMany` / `korent.Listeners` on `Config.listeners`, Ravyn-style route emitters (`.emit("event")`, `.send("event")`, `.emitMany(&.{ ... })`) that auto-broadcast on successful (`status < 400`) responses, wildcard subscriptions (`"*"`, `"user.*"`), typed `event.json(T)` decoding, and manual `ctx.emit` / `ctx.emitJson` / `app.emitJson`.
- **Callable `.default` functions on model fields**: `UuidField`, `CharField`, `TextField`, `IntField`, and `BoolField` now accept Zig generator functions directly in `.default` (e.g. `.default = korent.Uuid.v4`, `fn () T`, `fn (std.Io) T`, `fn (std.mem.Allocator) !T`, or `fn (std.Io, std.mem.Allocator) !T`) alongside SQL literals/expressions, working portably across PostgreSQL, SQLite, and MySQL.
- **Schema-diff migrations (`make:migration --diff`)**: Register models via `Config.models = korent.Models(.{ ... })` to inspect live database tables/columns and auto-generate diff migrations.
- **Pure-Zig MySQL driver (`Dialect.mysql`)**: Native MySQL protocol support via `korent.Mysql(.{ ... })` / `mysql://` URLs with `mysql_native_password` and `caching_sha2_password` authentication.
- **Streaming multipart uploads & chunked file downloads**: `ctx.multipartStream(opts, on_part)` and `ctx.sendFileStream(path, content_type)` for handling large files without full-body memory buffering.
- **One-command deploy generator (`korent deploy`)**: `korent deploy <fly|railway|vps>` (`--app`, `--bin`, `--region`, `--domain`, `--dir`) generates a Zig 0.17.0 multi-stage `Dockerfile` plus `fly.toml`, `railway.toml`, or `docker-compose.prod.yml` + `Caddyfile`.
- **Agent-first docs website**: Per-page `/docs/<slug>.md` endpoints, `/docs-index.json`, `/SKILL.md` (and `skills/korent/SKILL.md`), `sitemap.xml`, `robots.txt`, `Copy Markdown` / `View .md` buttons, `TechArticle` JSON-LD, and refined `Inter` + `JetBrains Mono` typography.

### Fixed
- **S3 download & signing hardening**: `S3Backend` now preserves endpoint base path prefixes (e.g. Contabo tenant URLs) in `canonical_uri`, normalizes explicit default ports (`:80`/`:443`) in signed `Host` headers, and maps `404` to `error.ObjectNotFound` and `401`/`403` to `error.S3AccessDenied`.

## v0.12.0 - 2026-12-15

### Added
- **One-line CLI installers**: `website/static/install.sh` (Linux/macOS) and `website/static/install.ps1` (Windows PowerShell) plus a Zig `Versions` compatibility matrix in `README.md`, `docs/quickstart.md`, and the docs website.
- **Background job retries, DLQ & cron schedules**: `RetryPolicy`, `Worker(...).withRetry(...)`, exponential backoff retries via Redis sorted sets (`<queue>:delayed`), atomic `ZREM` promotion, dead-letter queue inspection/replay (`deadLetterCount`, `deadLetterItems`, `replayDeadLetters`), `enqueueIn`/`enqueueAt`, and pure-Zig 5-field UTC `CronExpr` + `Schedule`/`Schedules` in `Config.schedules`.
- **Opt-in gzip response compression**: `Config.compression = korent.Compression(.{ .min_bytes = 1024, .level = .fastest })` using Zig 0.17.0 `std.compress.flate`, `Accept-Encoding` quality parsing, content-type filtering, and `Vary: Accept-Encoding`.
- **Database seeding & reset CLI**: `Seed`/`Seeders` on `Config.seeders`, `migrate.reset`, `migrate.runSeeders`, and `zig build run -- seed [name]` / `db:reset [--seed]` CLI commands.
- **Server-side sessions & Kora CSRF helpers**: Cache-backed `korent.Session` (`ctx.session()`, `save`, `regenerate`, `destroy`, `verifyCsrf`) working across `MemoryCache` and `RedisCache`, plus built-in Kora `{! csrf_field() !}` and `{csrf_token()}` template helpers.
- **Built-in SQLite3 driver**: Zero-Docker `Dialect.sqlite` support via `korent.Sqlite("./dev.db")` or `korent.Database(.{ .url = "sqlite://:memory:" })`, compiling the official SQLite 3.55.0 amalgamation cleanly across Windows, Linux musl, and macOS.
- **Live E2E HTTP CI checks**: Extended `.github/workflows/ci.yml` to boot `blog-api` against live Postgres + Redis and test `/health`, `/ready`, `/openapi.json`, `/auth/register`, `/auth/login`, `/auth/me`, `/posts` CRUD, and `/metrics`.

## v0.11.0 - 2026-12-15

### Changed
- Upgraded Korent to **Zig 0.17.0** (preserving the previous Zig 0.16.0 release on the `zig-0.16.0` branch).
- Updated `httpz` and `pg` dependencies to their Zig 0.17.0 `master` commits and set `.minimum_zig_version = "0.17.0"` in `build.zig.zon`.
- Migrated `build.zig` and CLI scaffold templates to `addPassthruArgs()`, enum builtins to `@backingInt` / `@fromBackingInt`, array repetition to `@splat`, `std.heap.stackFallback` to `std.heap.BufferFirstAllocator`, and `@typeInfo` struct/function reflection to Zig 0.17.0's SoA `std.lang.Type` layout.
- Updated CI workflows, release workflow, `Dockerfile`, README, and documentation website to Zig 0.17.0.

### Added
- Rich hover doc comments (`///`) with per-option descriptions and usage examples across model fields (`src/db/schema.zig`), validation fields (`src/validation/fields.zig`), ORM `Model` / `Query` APIs, and routing constructors/extractors (`src/core/router.zig`).

## v0.10.0 - 2026-12-13

### Added
- Built-in outbound SMTP through `korent.smtp.Client` and `ctx.smtp(config)`, with UTF-8 plain-text and HTML messages, multiple recipients, and SMTP relay authentication over verified TLS.
- STARTTLS by default, implicit TLS support, and an explicit plaintext mode for unauthenticated relays.
- SMTP website guide covering relay configuration, Kora templates, and submission error handling.

## v0.9.0 - 2026-12-09

### Added
- Laravel-style `korent make:migration` CLI command with convention inference and modular `src/core/templates/` extraction.
- Support for `.default` values on primary key model fields in `src/db/`.
- Shared internal helper modules for maintainability: `src/core/encoding.zig`, `src/core/router_meta.zig`, `src/db/projection.zig`, `src/template/filters.zig`, and `src/docs/common.zig`, alongside Zig 0.16.0 doc links and explicit invariants across all subsystems.
- Comprehensive regression and backend security hardening suite (`tests/hardening_test.zig`), covering JWT algorithm confusion, CSRF spoofing, CORS preflight, rate-limiter eviction, multipart parsing, flash tampering, open redirects, SQL placeholder safety, `MemoryCache` `RwLock` concurrency, Redis/S3/OAuth2 loopback recovery, SSE frame injection, LiveKit webhook verification, Kora XSS/math safety, and adversarial validator edge cases.

### Changed
- Optimized `static.mimeType`, `MemoryCache` (`std.Io.RwLock` + capacity reuse), `jwt.signPayload` / `verifyLeaky`, stack-linked `validateStruct`, `parseFormStruct` (comptime `StaticStringMap`), and `Query(T)` / `Model(T)` comptime column list and SQL dialect builders.
- Optimized Kora template rendering (`src/template/`) with O(N) incremental line tracking, `StaticStringMap` filter dispatch, zero-tokenize identifier/path fast paths, inline small scopes, direct output streaming, and recursive `Value.fromPublic` hidden-field stripping.
- Streamed AWS SigV4 hashing in `S3Backend`, eliminated redundant RESP allocations in `redis.Client`, and reused a bounded worker arena across `JobQueue` iterations.

### Fixed
- Guarded empty strings in `SlugField`, enforced ASCII digit + Gregorian/leap-year day bounds in `DateField`, and rejected control characters in `EmailField`/`UrlField`.
- Fixed `Route.name().returns()` dropping route names, `oauth2.exchangeCode` JSON string lifetime, `S3Backend.signedRequest` key encoding/port `Host` header, `redis.Client` partial-frame disconnect/reconnect recovery, `WsHub.join` duplicate connection deduplication, `sse.Stream` CR/LF header injection, and `TestClient` `/:id` vs `/` & `/*` matching.

### Removed
- Cleaned up unused `PRODUCT.md`, `.impeccable/` scratch artifacts, and leftover `.playwright-cli/` logs.

## v0.8.0 - 2026-12-09

### Added
- Fullstack HTML/JSON error negotiation (`korent.errors`), custom `not_found_handler` and `error_handler` hooks, and developer debug error pages.
- Signed `HttpOnly` cookie flash messages, validation error bags, and old form input (`korent.flash` / `FlashBag`, `ctx.flash`, `ctx.redirectBackWithErrors`).
- Lock-free atomic Prometheus HTTP metrics endpoint (`korent.Metrics`, opt-in via `Config.metrics_path`).
- Built-in utility modules: `korent.date` (`DateTime` ISO-8601 & relative time), `korent.str`, and `korent.utils` (slugify, random tokens, email masking, safe redirects).
- Micro-benchmark suite (`zig build bench -Doptimize=ReleaseFast`) and expanded `TestClient` / core test coverage.

### Changed
- Upgraded the documentation website to a FastAPI-style tutorial and user guide with 21 granular pages, step-by-step walkthroughs, typed callouts, reference tables, and enhanced search/`llms-full.txt`.
- Optimized hot paths across HS256 JWT, UUID parsing/formatting, `MemoryCache`, `Query(T)` SQL generation, validation fields, and Kora template rendering.
- Expanded `CONTRIBUTING.md` with project layout and HTTP request lifecycle documentation.

## v0.7.0 - 2026-12-07

### Added
- `.kora.html` template files: `.html` render/include names resolve their `.kora.html` file, extensionless names try `.kora.html` then `.kora`, and components support both `components/{Name}.kora` and `components/{Name}.kora.html`.
- Kora directives and interpolation: `@if`, `@for`, `@else`, `@set`, `@with`, `@include`, `@props`, `@raw`, `@* comments *@`, `{expression}` escaping, and `{! expression !}` raw output.
- Releases and Contributing pages on the documentation website.

### Changed
- Replaced the Jinja2-style template syntax with Kora's directive/brace syntax, strict variable checking, lexical assignment, and component/slot composition instead of `extends`, `block`, and macros.

## v0.6.1 - 2026-12-07

### Fixed
- Made the documentation navbar version read automatically from `build.zig.zon`, keeping it in sync with framework releases.

## v0.6.0 - 2026-12-07

### Added
- Kora template context builders that receive `*korent.AppState` and add dynamic defaults with `korent.TemplateContext`.
- Named template routes with `url_for(...)` and `ctx.urlFor(...)`, plus automatic `user`, `is_authenticated`, and `request` template values.
- Directory-first template loading, reusable Kora components, custom template helpers, and static template globals.
- FastAPI-style `AppState` lifecycle hooks for connecting and managing application resources.
- Added `Routes(.{ ... })` for simpler reusable route groups.

### Security
- Made JWT revocation checks and configured rate limiting fail closed when Redis is unavailable.
- Rate limiting now uses the socket peer address rather than untrusted `X-Forwarded-For`, with a per-client bucket.
- Rejects JWT secrets shorter than 32 bytes at server startup and removes hard-coded example fallbacks.

## v0.5.0 - 2026-12-07

### Added
- Jinja2-compatible templates with inheritance, includes, imports, and slot components.
- FastAPI-style `AppState` lifecycle hooks and a dedicated `RedisCacheWith` cache.
- Updated examples and documentation for the new template, lifecycle, cache, and HTTP client features.

## v0.4.1 - 2026-12-04

### Added
- An ergonomic outbound HTTP client through `korent.http` and `ctx.http()`.

## v0.4.0 - 2026-12-04

### Added
- Environment-file layering, URL parsing, runtime CSRF protection, security headers, partial `Model.create`, and cookie helpers.

## v0.3.0

### Added
- JWT `jti` + `token_type` claims, `signRefreshToken`, and Redis-backed token revocation (`ctx.revokeToken`, automatic revocation checks in `AuthUser` and `RequireRole`).
- Server-Sent Events (`korent.sse.Stream`, `ctx.sseStream`, `ctx.sendSse`) for `text/event-stream` streaming.
- Project scaffolder CLI subcommand (`korent new <app-name>`).
- Documentation guides in `docs/` (`quickstart.md`, `routing.md`, `orm.md`, `auth.md`, `deployment.md`).

## v0.2.0

### Added
- Typed `korent.QueryParams(T)` extractor with OpenAPI `"in": "query"` documentation.
- Role-based JWT guard `korent.RequireRole("role")` (`401`/`403`).
- `korent.Patch(...)` route constructor and `Context` cookie helpers (`cookie`, `setCookie`, `clearCookie`).
- Custom middleware hooks: global `Config.middleware` and per-route `korent.Guard(mw, route)`.
- Complete FastAPI/IANA `korent.status` constants (1xx–5xx + WebSocket close codes) and optional-message `Context.err` / shorthand error helpers (`badRequest`, `unauthorized`, `forbidden`, `notFound`, `conflict`, `serverError`, `noContent`).
- Model and Query reads omit `hidden` fields by default; `includeAll()` opts into every column. Comptime `excludeFields(...)`, `select(...)`, `Page(T)` pagination, and `pub const hidden` JSON filtering.
- Schema evolution: `Schema.alter`, `Schema.dropColumn`, `Schema.createIndex`, `Schema.dropIndex`, and `migrate:rollback` CLI command.
- Full `examples/blog-api/` reference app with `docker-compose.yml` (Postgres + Redis + MinIO) and live-service CI job.
- `CONTRIBUTING.md` and consistent module/step-by-step comments across `src/`.

### Security
- Path-traversal protection on `LocalBackend` (`validateKey`) and hardened `Static` checks.
- JSON escaping in `formatJsonLog` to prevent log injection.
- HTML escaping in `buildDocsHtml` to prevent XSS.
- Sanitized `X-Request-ID`, `Referrer-Policy: no-referrer`, and `X-Forwarded-For` IP normalization in middleware.
- Empty-secret rejection, 8 KB token size cap, and `typ` validation in HS256 JWT verification.
- Empty WebSocket room cleanup in `Hub.leave` and 128-byte room name cap.
- SQL identifier validation in `Blueprint` and `Schema.dropIfExists`.
- 64 MB bulk reply cap in Redis RESP2 client.

## v0.1.0

- Initial release: declarative `Korent(.{ ... })` config, `http.zig` router, comptime validation, auto OpenAPI 3.1 + Scalar `/docs`, Argon2id + HS256 JWT, `pg.zig` pool + `Model(T)` + advisory-locked migrations, Local/S3 storage, pure-Zig Redis + `JobQueue`, WebSockets, Static files, `.env` loader, `/health` & `/ready`, graceful shutdown, `TestClient`, Dockerfile, and systemd units.

# Changelog

## v0.16.17 - 2026-12-29

### Changed
- **Automatic unwrapping on request extractors (`body.data`)**: `Body(T)`, `XmlBody(T)`, `Form(T)`, and `QueryParams(T)` now automatically unwrap validated fields onto `.data` as plain Zig types (`[]const u8`, `i64`, `bool`, `?T`, etc.) with zero heap allocation, keeping the original wrapped struct on `.raw` and `.unwrap()` as a compatible alias.
- **Templates, examples & docs**: Updated `korent new` / `make:app` templates, examples (`minimal`, `blog-api`), markdown docs, and website docs to read plain fields directly from `.data`.

## v0.16.16 - 2026-12-23

### Documentation

- Removed the version badge from the site navigation.
- Clarified how the ORM supports PostgreSQL, SQLite, and MySQL.

## v0.16.15 - 2026-12-23

### Fixed

- The root Docker example accepts connections on its published port. The Blog API example offers SeaweedFS for local S3 testing.
- New modular projects can run their included API test with `korent test`.
- The docs export keeps working links and table columns under the GitHub Pages base path.

## v0.16.14 - 2026-12-23

### Fixed

- Generated app services declare the ORM output types returned by list and lookup queries.

### Changed

- Generated create and registration handlers unwrap validated request bodies before passing plain Zig values to their services.

## v0.16.13 - 2026-12-22

### Documentation

- Documented `.unwrap()` for validated JSON, URL-encoded forms, query parameters, and XML.
- Updated request examples to read plain Zig values after validation and added a form submission example using `fetch`.
- Corrected the `SlugField` constructor in the validation guide.

## v0.16.12 - 2026-12-22

### Fixed

- `korent dev` skips rebuilds when a save leaves the watched build inputs unchanged.

### Documentation

- Clarified the first-run setup and the CLI and deployment guides. Corrected framework examples and credited Ravyn as a major design influence.

### Known issues

- The repository's sample Docker image binds to container loopback, so the published port cannot reach the minimal app.
- The Blog API Compose example references `minio/minio:latest`, which is unavailable to anonymous pulls. Live S3 checks passed against SeaweedFS.

## v0.16.11 - 2026-12-21

### Changed
- **Simplified `korent dev`**: Removed `-fincremental` / `--incremental` flag plumbing and kept the clean fingerprint-cached `korent dev` watcher.

## v0.16.10 - 2026-12-21

### Added
- `korent dev` caches the build fingerprint and launches the compiled binary from `zig-out/bin/`. When build inputs match, it skips `zig build`. It also closes the old server before restarting and applies `.env` edits without recompiling.

## v0.16.9 - 2026-12-21

### Fixed
- **`korent dev` startup caching**: Made `-fincremental` opt-in (`korent dev --incremental`) instead of default because single-shot `zig build run -fincremental` bypasses Zig's build cache and recompiles on every cold start. Plain `korent dev` now hits Zig's cache immediately (~1s) when no files have changed.

## v0.16.8 - 2026-12-21

### Added
- **Incremental compilation in `korent dev`**: `korent dev` now passes Zig 0.17's `-fincremental` flag to `zig build run` by default for faster edit-rebuild cycles (pass `--no-incremental` to disable).

## v0.16.7 - 2026-12-21

### Fixed
- **Graceful Ctrl+C shutdown segfault**: Guarded `server.stop()` with an atomic swap (`active_server.swap(null, .acq_rel)`) and `stop_in_progress` fence so `http.zig`'s non-idempotent `stop()` is never called twice or raced against `server.deinit()` on Windows/POSIX Ctrl+C.
- **Windows CLI updater collision**: `install.ps1` now uses unique `.old.<pid>.<timestamp>` backup filenames so `korent update` never fails when an older `korent.exe` process is still running.

## v0.16.6 - 2026-12-21

### Added
- **Zero-allocation `.unwrap()`**: Added `korent.Unwrapped(T)`, `korent.unwrap(value)`, and `.unwrap()` on `Body(T)`, `XmlBody(T)`, `Form(T)`, and `QueryParams(T)` so handlers can work with plain Zig types (`[]const u8`, `i64`, `?T`, etc.) without `.value` unwrapping.
- **Fluent `Query(T).page`, `.update`, and `.delete`**: Offset pagination and bulk `UPDATE`/`DELETE` now reuse chained `.where*()` and `.whereJson*()` filters with no raw SQL required.

## v0.16.5 - 2026-12-21

### Added
- **Cross-database JSON path filtering (`Query(T).whereJson*`)**: Added `whereJsonEq`, `whereJsonNe`, `whereJsonGt`, `whereJsonGte`, `whereJsonLt`, `whereJsonLte`, `whereJsonLike`, and `whereJsonExists` with automatic SQL generation for PostgreSQL (`->>`/`#>>` + `CAST`), SQLite (`json_extract`), and MySQL (`JSON_EXTRACT`/`JSON_UNQUOTE`), plus strict path validation (`error.InvalidJsonPath`).
- **Model Fields Reference docs (`/docs/orm/fields`)**: Added a dedicated subdirectory reference page documenting all `korent.models` fields, `JsonField` path filtering, and `Blueprint` column helpers.

## v0.16.4 - 2026-12-21

### Added
- **Model `ChoiceField` (alias `ChoicesField`)**: Enumerated string choice model field (`VARCHAR(N)` + SQL `CHECK (col IN (...))`), comptime `.default` validation, runtime validation, and automatic OpenAPI `enum` / TypeScript union / Valibot `picklist` support.
- **General ORM model fields**: Added `FloatField`, `DecimalField` (`NUMERIC(p, s)`), `SlugField`, `UrlField`, `PhoneField`, `DateField`, `JsonField` (`JSONB`), `BigIntField`, `SmallIntField`, and `PositiveIntField` to `korent.models`.
- **Blueprint migration helpers**: Added `bp.choice`, `bp.decimal`, `bp.float`, `bp.date`, `bp.json`, `bp.smallInt`, and `col.check`.

### Fixed
- **SQLite `NUMERIC` decoding**: Allowed `decodeValue([]const u8, ...)` to format SQLite `int`/`float` values cleanly for `DecimalField`.

## v0.16.3 - 2026-12-21

### Fixed
- **Starter `build.zig.zon` fingerprint**: Both `korent new` and `korent install` now generate a `build.zig.zon` with a valid Zig `.fingerprint` (CRC-32 of `.name` + random ID).
- **Modular scaffold compilation**: Added `Env.getOptional` and exposed `pub const config` / `DatabaseConfig` on the root `korent` module so freshly scaffolded modular apps compile out of the box with `korent dev` / `zig build run`.

## v0.16.2 - 2026-12-21

### Added
- **`korent new .`**: Scaffold a new modular or `--simple` Korent project directly into the current working directory, automatically inferring and sanitizing the project name from the folder name.
- **`korent update` (alias `upgrade`)**: Self-update the installed `korent` CLI binary to the latest release (or a specific version tag), with safe in-place executable replacement on Windows.
- **`korent install`**: Automatically creates `build.zig.zon` if missing and runs `zig fetch --save` to install or update the `korent` dependency.
- **Uninstall scripts**: Added `uninstall.sh` and `uninstall.ps1` plus clearer next-step instructions after `korent new`.

## v0.16.1 - 2026-12-18

### Fixed
- **CLI version sync**: Wired `korent --version` to read `.version` directly from `build.zig.zon` via `build_options` so release binaries never report a stale hardcoded version.

## v0.16.0 - 2026-12-18

### Added
- **XML API requests & responses**: Added pure-Zig `korent.xml` (`stringify`, `parse`, `escape`, `unescape`), `ctx.xml`, `ctx.xmlStatus`, `ctx.xmlRaw`, `ctx.parseXml`, `ctx.negotiate`, `korent.XmlBody(T)`, and automatic XML parsing in `korent.Body(T)` for `application/xml` and `text/xml`.
- **Upgraded Interactive Playground**: Prism syntax-highlighted editor, 5 presets, live middleware pipeline trace, Valibot/TypeScript/OpenAPI codegen, Kora XSS tester, and Cron schedule preview.
- **Core Concepts & expanded Cron docs**: Added `/docs/core-concepts` (request pipeline, `ctx.arena`, `AppState`, vertical slice) and a dedicated 5-field UTC Cron guide (`korent.Schedule` and `CronExpr`).

### Fixed
- **Docs navbar on desktop**: Hid the mobile menu toggler on desktop viewports and rendered `**bold**` markdown cleanly on `/releases`.
- **CI checks**: Fixed `korent new` / `make:app` CLI smoke test paths and switched `live-mysql` to MariaDB 11.

## v0.15.0 - 2026-12-18

### Added
- **Multi-codec compression**: Pure-Zig `zstd`, `deflate`, `gzip`, and pluggable `brotli_encoder` with `Accept-Encoding` quality negotiation.
- **Pooled & TLS MySQL driver**: Connection pooling (`pool_size`), `mysqls://` / `?tls=true` TLS upgrades, and `caching_sha2_password` auth.
- **`korent test` CLI**: Runs `zig build test` directly from the `korent` CLI.
- **Interactive Playground & HTTP/2 guides**: Live browser workbench at `/playground` plus Caddy, Nginx, and Traefik HTTP/2 proxy guides.
- **Expanded CI**: Added live MySQL 8.4 integration tests, CLI scaffold smoke tests, and website build checks.

### Fixed
- **MySQL multi-packet reads**: Persisted `MysqlDriver`'s stream reader across packets to prevent multi-packet result-set hangs.

## v0.14.0 - 2026-12-15

### Added
- **Modular `korent new` scaffold**: Generates a scalable `src/apps/<domain>/` layout with `configs/`, `urls.zig`, and versioned handlers.
- **Domain generator (`korent make:app <name>`)**: Scaffolds a new domain app under `src/apps/<name>/` ready to mount.
- **Per-module docs & Raw SQL guide**: Added dedicated guides for every subsystem in `docs/` plus Raw SQL docs on the website.

## v0.13.0 - 2026-12-15

### Added
- **Observables (`EventBus`)**: Thread-safe `Listen` / `ListenSync`, route `.emit("event")` hooks, and wildcard subscriptions.
- **Callable model `.default`**: Pass Zig generators like `korent.Uuid.v4` directly to model fields across Postgres, SQLite, and MySQL.
- **Schema-diff migrations**: `make:migration --diff` inspects live tables against `Config.models`.
- **MySQL driver (`Dialect.mysql`)**: Native pure-Zig MySQL/MariaDB wire protocol support.
- **File transfers**: Added `ctx.saveMultipartTo` for multipart file writes and `ctx.streamFile` for chunked downloads.
- **`korent deploy`**: Generates `Dockerfile` + configs for Fly.io, Railway, and VPS (Docker Compose + Caddy).
- **Agent-first docs**: Added per-page `.md`, `/docs-index.json`, `/SKILL.md`, and `sitemap.xml`.

### Fixed
- **S3 signing & errors**: Preserved endpoint path prefixes, normalized default ports in `Host`, and mapped `404`/`403` errors.

## v0.12.0 - 2026-12-15

### Added
- **One-line CLI installers**: Added `install.sh` (macOS/Linux) and `install.ps1` (Windows).
- **Job retries, DLQ & cron**: Exponential backoff retries, dead-letter queue replay, delayed jobs, and 5-field UTC `Schedule`.
- **Gzip compression**: Opt-in `Config.compression` using `std.compress.flate`.
- **Seeding & reset CLI**: Added `Config.seeders`, `seed`, and `db:reset`.
- **Sessions & CSRF**: Cache-backed `korent.Session` and Kora `{! csrf_field() !}` helpers.
- **Built-in SQLite3**: Zero-Docker `korent.Sqlite(...)` driver via the SQLite amalgamation.
- **Live E2E CI**: Boots `blog-api` against live Postgres + Redis on every PR.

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
- Complete FastAPI/IANA `korent.status` constants (1xx to 5xx + WebSocket close codes) and optional-message `Context.err` / shorthand error helpers (`badRequest`, `unauthorized`, `forbidden`, `notFound`, `conflict`, `serverError`, `noContent`).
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

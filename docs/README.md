# Korent Documentation Index

Each Korent module has its own dedicated Markdown file so guides stay modular and easy to maintain.

## Getting Started & Core
- [Quick Start](./quickstart.md) — Install Zig 0.17.0, scaffold an app, and run your first server
- [Configuration, Env & Lifecycle](./config-and-lifecycle.md) — `Config`, `Env`, `AppState`, `before_startup`, `after_startup`, `before_shutdown`
- [Routing & Extractors](./routing.md) — `Get`/`Post`/`Put`/`Patch`/`Delete`, `Include`, `Guard`, `Param`, `Body`, `Form`, `QueryParams`, `Result`
- [Context, Responses, Errors & Flash](./context-and-responses.md) — `Context`, JSON/HTML/redirect/file streaming, `status`, `errors`, `FlashBag`
- [Middleware, CORS, CSRF, Rate Limiting & Compression](./middleware-and-security.md) — Security headers, CSRF, CORS, rate limiters, gzip compression
- [Sessions & CSRF](./sessions.md) — Server-side `korent.Session` (`ctx.session()`) + Kora `{! csrf_field() !}`
- [Observables & Events](./observables.md) — `EventBus`, `Listen` / `ListenSync`, `Route.emit`, wildcards, `ctx.emitJson`
- [Outbound HTTP Client](./http-client.md) — `ctx.http()`, `korent.http.Client`, bearer/basic auth, JSON/form helpers
- [SMTP Email](./smtp.md) — `korent.smtp.Client`, STARTTLS/TLS, UTF-8 plain & HTML email
- [Utilities, Dates, Strings, Logger & Metrics](./utilities.md) — `korent.date`, `korent.str`, `korent.utils`, `Uuid`, `Dict`, `jsonLogFn`, `/metrics`
- [CLI & Hot Reload (`korent dev`)](./cli.md) — `new`, `serve`, `dev`, `worker`, `migrate`, `make:migration --diff`, `seed`, `db:reset`, `deploy`

## Data, Validation & Auth
- [Models, ORM & Migrations](./orm.md) — Comptime DDL, callable `.default`, PostgreSQL/SQLite3/MySQL, `Model(T)`, `Query(T)`, `ModelRegistry`, `Seeders`
- [Raw SQL & Transactions](./raw-sql.md) — `db.exec`, `db.queryOne`, `db.queryAll`, `DbValue`, `DbRow`, `sqlForDialect`, `transaction`, `acquire`
- [Validation](./validation.md) — `StringField`, `EmailField`, `UrlField`, `SlugField`, `DateField`, `IntField`, `FloatField`, `ArrayField`, `JsonObjectField`
- [Authentication & OAuth2](./auth.md) — Argon2id, HS256 JWT, cookies, RBAC, `CurrentUser`, Google/GitHub PKCE OAuth2

## Batteries Included
- [Storage & Streaming Uploads/Downloads](./storage.md) — `LocalStorage`, `S3` (AWS/R2/MinIO/Contabo), presigned URLs, `multipartStream`, `sendFileStream`
- [Caching](./caching.md) — `MemoryCache`, `RedisCache`, `RedisCacheWith`, `getOrSet`
- [Background Jobs, Retries & Cron Schedules](./jobs.md) — `Redis`, `JobQueue`, `Worker`, `RetryPolicy`, DLQ, delayed jobs, `Schedule` / `Schedules`
- [Realtime (WebSockets, SSE & LiveKit)](./realtime.md) — `WsHub`, `sse.Stream`, LiveKit tokens & webhooks ([Calls Guide](./calls-guide.md))
- [Kora HTML Templates](./templates.md) — Template syntax, components & slots, `url_for`, `{! csrf_field() !}`, 20 filters
- [OpenAPI, TypeScript & Valibot Codegen](./frontend-guide.md) — `/docs`, `/openapi.json`, `gen:ts`, `gen:valibot`
- [Testing](./testing.md) — `TestClient`, in-memory SQLite3, Observables `waitAll()`
- [Deployment](./deployment.md) — `korent deploy <fly|railway|vps>`, `Dockerfile`, Fly.io, Railway, VPS + Caddy

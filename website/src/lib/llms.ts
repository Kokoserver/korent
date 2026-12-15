import { docs } from '$lib/docs';

const siteUrl = 'https://kokoserver.github.io/korent';
const repositoryUrl = 'https://github.com/Kokoserver/korent';

export function createLlmsIndex(): string {
	const links = docs.map(
		(doc) => `- [${doc.title}](${siteUrl}/docs/${doc.slug}): ${doc.description}`
	);

	return [
		'# Korent',
		'',
		'> Batteries-included, compile-time-typed web framework for Zig 0.17.0.',
		'',
		'Use these guides to learn Korent APIs, security defaults, database patterns, and deployment.',
		'',
		'## Documentation',
		'',
		...links,
		'',
		'## Complete documentation',
		'',
		`- [Full documentation bundle](${siteUrl}/llms-full.txt): all guides with their code examples.`,
		'',
		'## Project',
		'',
		`- [GitHub repository](${repositoryUrl})`,
		`- [README](${repositoryUrl}/blob/main/README.md)`,
		''
	].join('\n');
}

function codeFence(code: string): string {
	const longestRun = Math.max(0, ...(code.match(/`+/g) ?? []).map((run) => run.length));
	return '`'.repeat(Math.max(3, longestRun + 1));
}

export function createLlmsFullText(): string {
	const output = [
		'# Korent: Full Documentation and API Reference',
		'',
		'> Batteries-included, compile-time-typed web framework for Zig 0.17.0.',
		`> Source: ${repositoryUrl}`,
		'',
		'## Critical Zig 0.17.0 and Korent Rules (Read First)',
		'',
		'- Target compiler: **Zig 0.17.0**. Use `pub fn main(init: std.process.Init) !void` with `init.gpa`, `init.io`, and `korent.Env.load(init, ".env")` or `korent.Env.loadFiles(init, &.{ "../../.env", ".env" })` (`env.getBool`, `env.getAny`, `env.getAnyInt`). `korent.Database(.{ .url = ... })` and `korent.Redis(.{ .url = ... })` parse `postgres://` and `redis://` URLs.',
		'- Use `std.ArrayList(T) = .empty` (pass allocator to methods like `.append(allocator, item)`).',
		'- **Typed handler returns & multi-tenant routing**: Return `!User`, `![]Post`, `!?User`, `!korent.Created(User)`, `!korent.NoContent`, or `!korent.Result(User)` (for early `.notFound("...")` / `.forbidden("...")` + concrete `gen:ts` types). Use `korent.Param("tenant_slug", []const u8)` and `korent.Guard(mw, korent.Include("/api/v1/tenants/:tenant_slug", ...))` for inherited prefix params and group guards. Group OpenAPI / Scalar sidebar entries automatically or via `.tag("...")` / `.tags(&.{ ... })` on any route or `Include(...)`.',
		'- **Security & CSRF**: Use `Config.csrf = korent.Csrf(.{ .allowed_origins = ..., .allow_same_host = true, .exempt_prefixes = &.{"/api/v1/webhooks/"} })` (inherits `CorsConfig.allow_origins` when empty) and `korent.securityHeaders(.{ ... })` (HSTS is auto-enabled when `!debug`). `LocalStorage` rejects path traversal (`..`, leading `/`/`\\`, control bytes) internally with `error.InvalidStorageKey`.',
		'- **Validation**: `IntField(.{ .min = 18, .max = 120 })`, `FloatField(.{ .min = 0.0, .max = 100.0 })` (optional `.type = u6 | u16 | f32` inside opts), and `JsonObjectField` (`Record<string, unknown>` in `gen:ts`).',
		'- **Database**: `ctx.db` is `?korent.RequestDatabase` wrapping `korent.Db` (PostgreSQL via `pg.zig` or built-in SQLite3 via `korent.Sqlite("./dev.db")` / `korent.Database(.{ .url = "sqlite://:memory:" })`). Primary keys on `UuidField`, `IntField`, `CharField`, and `TextField` accept `.default` (e.g. `.default = "gen_random_uuid()"`). `Model(T).create(ctx.db, .{ ... })` allows omitting nullable (`?T`), Zig-defaulted, `.default = ...`, and `TimestampField(.{ .auto_now_add = true })` fields. Models support `.index = true`, composite/partial/functional `pub const indexes`, `Model(T).upsert(db, item, &.{ .email })`, `ModelRegistry(.{ ... })` for N+1-free `loadMany`, `Query(T).fromDatabase(ctx.db)` with chained `.whereEq`/`.whereGte`/`.whereLike`, `.paginate`, `.updateWhere`, `.deleteWhere`, plus `Config.seeders = korent.Seeders(.{ korent.Seed("name", fn) })` with `seed [name]` and `db:reset [--seed]` CLI commands.',
		'- **Compression, Sessions & Background Jobs**: Enable gzip response compression with `Config.compression = korent.Compression(.{ .min_bytes = 1024, .level = .fastest })`. Use `var sess = try ctx.session()` (backed by `MemoryCache` or `RedisCache`) for server-side sessions (`set`, `get`, `save`, `regenerate`, `destroy`, `verifyCsrf`) and `{! csrf_field() !}` / `{csrf_token()}` in Kora templates. Configure job retries/DLQ via `korent.Worker("q", fn).withRetry(.{ .max_retries = 5, .base_delay_secs = 10 })`, delayed jobs via `enqueueIn`/`enqueueAt`, DLQ inspection/replay via `deadLetterCount`/`replayDeadLetters`, and 5-field UTC cron jobs via `Config.schedules = korent.Schedules(.{ korent.Schedule("name", "*/15 * * * *", fn) })`.',
		'- **Utilities, Errors, Flash & Metrics**: `korent.date` (`DateTime` ISO-8601/arithmetic/expiry), `korent.str`, `korent.utils` (`slugify`, `truncate`, `maskEmail`, `randomHex`, `randomToken`, `isSafeRedirectUrl`), `korent.Uuid`, `korent.Dict`, signed cookie `korent.flash` (`FlashBag`), `korent.errors` (HTML/JSON negotiation), and lock-free Prometheus `Config.metrics_path = "/metrics"`.',
		'- **Auth & OAuth2**: `AuthUser`, `RequireRole`, `RequirePermission`, `CurrentUser(User)` accept Bearer JWT or HttpOnly cookie (`korent_session`). Use `ctx.setAuthCookies(sub, role)`, `ctx.clearAuthCookies()`, and `ctx.clearCookieOpts(name, .{ .path = "/" })`. Built-in `korent.oauth2` provides S256 PKCE (`generatePkce`, `generateState`, `authorizationUrl`, `exchangeCode`) with `oauth2.google` and `oauth2.github` presets.',
		'- **Lifecycle**: `Config.before_startup`, `Config.after_startup`, and `Config.before_shutdown` take `[]const korent.LifecycleFn` (`fn (app: *korent.AppState) !void`). Set `.auto_connect = false` to stop Korent auto-connecting `db`/`storage`/`redis`/`cache`, then call `app.connectDb()`, `app.connectDbWith(cfg)`, `app.setDb(db)`, `app.connectRedis()`, `app.connectCache()`, `app.connectCacheRedisWith(cfg)`, `app.connectStorage()` yourself. Attach state with `app.setState(T, ptr)` and read it in handlers with `ctx.appState(T)`. Shutdown hooks run in reverse order.',
		'- **Cache Redis**: `korent.RedisCache()` reuses `Config.redis`; `korent.RedisCacheWith(.{ .url = "redis://host:6379/1" })` opens a dedicated cache Redis (own host/port/password/`.db` index). `RedisConfig.db` selects the logical database (`SELECT n`).',
		'- **Storage, Cache & Realtime**: `ctx.storage` supports `put`, `get`, `delete`, `presignPut`, `presignPutWithContentType`, `presignGet`, `publicUrl` (`S3Config.public_base_url`), and `ctx.multipart()`. `ctx.cache` supports `korent.MemoryCache` and `korent.RedisCache` with `getOrSet(T, ...)`. `ctx.livekit` supports `ctx.livekitToken`, `ctx.verifyLivekitWebhook`, `startRoomRecording`, and `stopRecording`.',
		'- **Outbound HTTP Client**: Use `ctx.http()` inside handlers (arena-backed) or `korent.http.Client.init(io, allocator)` / `korent.http.get/post/postJson/putJson/patchJson/delete`. Supports `.withBaseUrl(...)`, `.withBearer(...)`, `.withHeaders(...)`, `.query`, `.form`, `.basic_auth`, `res.isOk()`, `res.json(T, ctx.arena)`, and `res.jsonManaged(T, allocator)`.',
		'- **Kora Templates & Components**: Configure `Config.templates = korent.Templates(.{ .dir = "templates", .dirs = &.{...}, .globals = &.{ ... }, .helpers = &.{ ... }, .context = buildTemplateContext })`, where `buildTemplateContext(app: *korent.AppState, context: *korent.TemplateContext) !void` adds per-render values with `context.set(...)`. `.dir` alone is sufficient when `templates/` is deployed alongside the binary; `.embedded` is only needed for single-file binaries with no templates folder on disk (use `.embedded = if (debug) &.{} else embedded` to keep live disk reloads in dev). Call `ctx.render("page.html", .{ ... })` / `ctx.renderToString(...)` / `ctx.html(...)`, or standalone `korent.kora.render(allocator, source, .{ ... })` and `korent.Kora`. `ctx.render` automatically injects `globals`, `helpers`, `user` (from `ctx.setUser`/`loadUser`/`CurrentUser`, with `hidden` fields stripped), `is_authenticated`, and `request` (`path`, `method`). Name routes with `.name("users.show")` (or `Include("/users", ...).name("users")`) and resolve them with `{url_for("users.show", user_id=user.id)}` in templates or `ctx.urlFor("users.show", .{ .user_id = id })` in Zig. Use `{expression}` for escaped output, `{! expression !}` for raw output, `@if (...) { ... }`, `@for (...) { ... }`, `@set`, `@props(...)`, `@* comments *@`, and components from `components/{Name}.kora` (or `.kora.html`) with `<slot>` and named `<template slot="...">` content. Templates may be named `.html`, `.kora`, or `.kora.html`; `.html` render/include paths also resolve their `.kora.html` file, and extensionless paths try `.kora.html` then `.kora`. Undefined variables fail loudly; doubled `{{`, `}}`, and `@@` emit literal delimiters, and `@raw { ... }` emits a literal block. Includes use `@include("partial.html")`; 20 built-in filters are available.',
		'- **CLI subcommands**: `serve`, `worker`, `migrate`, `migrate:rollback`, `routes`, `gen:ts [out.ts]`, `gen:valibot [out.ts]`, `dev [--ts <api.ts>] [--valibot <schemas.ts>]`, `new <name> [--simple]`.',
		''
	];

	for (const doc of docs) {
		output.push(`# ${doc.title}`, '', `Category: ${doc.group}`, '', doc.description, '');

		for (const section of doc.sections) {
			output.push(`## ${section.heading}`, '');

			for (const paragraph of section.paragraphs ?? []) {
				output.push(paragraph, '');
			}

			for (const [idx, step] of (section.steps ?? []).entries()) {
				output.push(`${idx + 1}. **${step.title}**: ${step.detail}`);
			}
			if (section.steps?.length) output.push('');

			for (const bullet of section.bullets ?? []) {
				output.push(`- ${bullet}`);
			}
			if (section.bullets?.length) output.push('');

			if (section.table) {
				output.push(`| ${section.table.headers.join(' | ')} |`);
				output.push(`| ${section.table.headers.map(() => '---').join(' | ')} |`);
				for (const row of section.table.rows) {
					output.push(`| ${row.join(' | ')} |`);
				}
				output.push('');
			}

			for (const example of section.code ?? []) {
				if (example.title) output.push(`### ${example.title}`, '');
				const fence = codeFence(example.code);
				output.push(`${fence}${example.lang}`, example.code, fence, '');
			}

			for (const callout of section.callouts ?? []) {
				const label = callout.title ?? callout.kind.toUpperCase();
				output.push(`> **${label}**: ${callout.body}`, '');
			}

			for (const detail of section.details ?? []) {
				output.push(`> **${detail.summary}**: ${detail.body}`, '');
			}

			if (section.note) output.push(`> Note: ${section.note}`, '');
		}
	}

	return `${output.join('\n').trimEnd()}\n`;
}

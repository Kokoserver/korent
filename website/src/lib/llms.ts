import { docs, type DocPage } from '#lib/docs/index.js';
import { stripInlineMarkdown } from '#lib/format.js';
import repositorySkill from '../../../skills/korent/SKILL.md?raw';

export const siteUrl = 'https://kokoserver.github.io/korent';
export const repositoryUrl = 'https://github.com/Kokoserver/korent';

function codeFence(code: string): string {
	const longestRun = Math.max(0, ...(code.match(/`+/g) ?? []).map((run) => run.length));
	return '`'.repeat(Math.max(3, longestRun + 1));
}

function portableLinks(prose: string): string {
	return prose.replace(/`[^`]*`|\]\(\/docs\/([^)]+)\)/g, (match, path?: string) =>
		path ? `](${siteUrl}/docs/${path})` : match
	);
}

function markdownTableRow(cells: string[]): string {
	return `| ${cells.map((cell) => portableLinks(cell).replace(/(?<!\\)\|/g, '\\|')).join(' | ')} |`;
}

/**
 * Renders a single DocPage as clean, self-contained Markdown for agents
 * (`/docs/<slug>.md`, `/llms-full.txt`, and the "Copy Markdown" button).
 */
export function renderDocMarkdown(doc: DocPage): string {
	const output = [
		`# ${doc.title}`,
		'',
		`> ${doc.description}`,
		'',
		`Category: ${doc.group}  `,
		`URL: ${siteUrl}/docs/${doc.slug}`,
		''
	];

	for (const section of doc.sections) {
		output.push(`## ${section.heading}`, '');

		for (const paragraph of section.paragraphs ?? []) {
			output.push(portableLinks(paragraph), '');
		}

		for (const [idx, step] of (section.steps ?? []).entries()) {
			output.push(portableLinks(`${idx + 1}. **${step.title}**. ${step.detail}`));
		}
		if (section.steps?.length) output.push('');

		for (const bullet of section.bullets ?? []) {
			output.push(portableLinks(`- ${bullet}`));
		}
		if (section.bullets?.length) output.push('');

		if (section.table) {
			output.push(markdownTableRow(section.table.headers));
			output.push(`| ${section.table.headers.map(() => '---').join(' | ')} |`);
			for (const row of section.table.rows) {
				output.push(markdownTableRow(row));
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
			output.push(portableLinks(`> **${label}**. ${callout.body}`), '');
		}

		for (const detail of section.details ?? []) {
			output.push(portableLinks(`> **${detail.summary}**. ${detail.body}`), '');
			if (detail.code) {
				const fence = codeFence(detail.code.code);
				output.push(`${fence}${detail.code.lang}`, detail.code.code, fence, '');
			}
		}

		if (section.note) output.push(portableLinks(`> ${section.note}`), '');
	}

	return `${output.join('\n').trimEnd()}\n`;
}

export function createLlmsIndex(): string {
	const links = docs.map(
		(doc) => `- [${doc.title}](${siteUrl}/docs/${doc.slug}.md): ${doc.description}`
	);

	return [
		'# Korent',
		'',
		'> Batteries-included, compile-time-typed web framework for Zig 0.17.0.',
		'',
		'Every documentation page is available as clean Markdown at `/docs/<slug>.md` to minimize token usage.',
		'',
		'## Documentation (Markdown)',
		'',
		...links,
		'',
		'## Agent Resources',
		'',
		`- [Full documentation bundle](${siteUrl}/llms-full.txt): all guides and code examples in one file.`,
		`- [Machine-readable docs index (JSON)](${siteUrl}/docs-index.json): structured list of pages, sections, and Markdown URLs.`,
		`- [Agent Skill (SKILL.md)](${siteUrl}/SKILL.md): ready-to-install coding-agent skill for Korent + Zig 0.17.0.`,
		'',
		'## Project',
		'',
		`- [GitHub repository](${repositoryUrl})`,
		`- [README](${repositoryUrl}/blob/main/README.md)`,
		`- [Repository guides](${repositoryUrl}/blob/main/docs/README.md), including the modular starter, CLI reference, raw SQL, sessions, and the LiveKit walkthrough.`,
		''
	].join('\n');
}

const criticalRules: string[] = [
	'- Target compiler: **Zig 0.17.0**. Use `pub fn main(init: std.process.Init) !void` with `init.gpa`, `init.io`, and `korent.Env.load(init, ".env")` or `korent.Env.loadFiles(init, &.{ "../../.env", ".env" })` (`env.getBool`, `env.getAny`, `env.getAnyInt`). `korent.Database(.{ .url = ... })`, `korent.Sqlite("./dev.db")`, `korent.Mysql(.{ ... })`, and `korent.Redis(.{ .url = ... })` configure databases and Redis.',
	'- Use `std.ArrayList(T) = .empty` (pass allocator to methods like `.append(allocator, item)`).',
	'- **Validated inputs**: Call `.unwrap()` on `Body(T)`, `Form(T)`, `QueryParams(T)`, or `XmlBody(T)` for plain Zig values after validation. Use `korent.unwrap(value)` for a single field or struct and `korent.Unwrapped(T)` to name the converted type.',
	'- **Typed handler returns & multi-tenant routing**: Return `!User`, `![]Post`, `!?User`, `!korent.Created(User)`, `!korent.NoContent`, or `!korent.Result(User)` (for early `.notFound("...")` / `.forbidden("...")` + concrete `gen:ts` types). Use `korent.Param("tenant_slug", []const u8)` and `korent.Guard(mw, korent.Include("/api/v1/tenants/:tenant_slug", ...))` for inherited prefix params and group guards. Group OpenAPI / Scalar sidebar entries automatically or via `.tag("...")` / `.tags(&.{ ... })` on any route or `Include(...)`.',
	'- **Observables (reactive events)**: Register listeners with `Config.listeners = korent.Listeners(.{ korent.Listen("user_registered", fn), korent.ListenSync("user.*", fn) })`. Attach `.emit("event")` / `.send("event")` / `.emitMany(&.{ ... })` to any route to auto-emit on successful (`status < 400`) responses, or emit manually via `ctx.emit` / `ctx.emitJson` and `app.emit` / `app.emitJson`.',
	'- **Security & CSRF**: Use `Config.csrf = korent.Csrf(.{ .allowed_origins = ..., .allow_same_host = true, .exempt_prefixes = &.{"/api/v1/webhooks/"} })` (inherits `CorsConfig.allow_origins` when empty) and `korent.securityHeaders(.{ ... })` (HSTS is auto-enabled when `!debug`). `LocalStorage` rejects path traversal (`..`, leading `/`/`\\`, control bytes) internally with `error.InvalidStorageKey`.',
	'- **Validation**: `IntField(.{ .min = 18, .max = 120 })`, `FloatField(.{ .min = 0.0, .max = 100.0 })` (optional `.type = u6 | u16 | f32` inside opts), and `JsonObjectField` (`Record<string, unknown>` in `gen:ts`).',
	'- **Database & Raw SQL**: `ctx.db` is `?korent.RequestDatabase` wrapping `korent.Db` (PostgreSQL via `pg.zig`, built-in SQLite3 via `korent.Sqlite("./dev.db")`, or pure-Zig MySQL via `korent.Mysql(.{ ... })`). For raw SQL, call `db.exec(sql, params)`, `db.queryOne(alloc, sql, params)`, `db.queryAll(alloc, sql, params)`, `row.get(T, idx, alloc)`, `korent.DbValue.from(val)`, `db.acquire()`, and `korent.transaction(...)`. `UuidField`, `IntField`, `CharField`, `TextField`, and `BoolField` all accept `.default` as either a SQL literal/expression (e.g. `"gen_random_uuid()"`, `"member"`) **or a Zig generator function** (e.g. `korent.Uuid.v4`, `fn () T`, `fn (std.Io) T`, `fn (std.mem.Allocator) !T`). `Model(T).create(ctx.db, .{ ... })` allows omitting nullable (`?T`), Zig-defaulted, `.default = ...`, and `TimestampField(.{ .auto_now_add = true })` fields. Models support `.index = true`, composite/partial/functional `pub const indexes`, `Model(T).upsert(db, item, &.{ .email })`, `ModelRegistry(.{ ... })` for N+1-free `loadMany`, `Query(T).fromDatabase(ctx.db)` with chained `.whereEq`/`.whereGte`/`.whereLike`, `.paginate`, `.updateWhere`, `.deleteWhere`, `Config.models = korent.Models(.{ ... })` for `make:migration --diff`, plus `Config.seeders = korent.Seeders(.{ korent.Seed("name", fn) })` with `seed [name]` and `db:reset [--seed]` CLI commands.',
	'- **Compression, Sessions & Background Jobs**: Enable gzip response compression with `Config.compression = korent.Compression(.{ .min_bytes = 1024, .level = .fastest })`. Use `var sess = try ctx.session()` (backed by `MemoryCache` or `RedisCache`) for server-side sessions (`set`, `get`, `save`, `regenerate`, `destroy`, `verifyCsrf`) and `{! csrf_field() !}` / `{csrf_token()}` in Kora templates. Configure job retries/DLQ via `korent.Worker("q", fn).withRetry(.{ .max_retries = 5, .base_delay_secs = 10 })`, delayed jobs via `enqueueIn`/`enqueueAt`, DLQ inspection/replay via `deadLetterCount`/`replayDeadLetters`, and 5-field UTC cron jobs via `Config.schedules = korent.Schedules(.{ korent.Schedule("name", "*/15 * * * *", fn) })`.',
	'- **File transfers**: Use `ctx.saveMultipartTo(dir, opts)` to write multipart files from the buffered HTTP request body, or issue a presigned PUT URL for direct-to-storage uploads. Use `ctx.streamFile(path)` for chunked downloads.',
	'- **Utilities, Errors, Flash & Metrics**: `korent.date` (`DateTime` ISO-8601/arithmetic/expiry), `korent.str`, `korent.utils` (`slugify`, `truncate`, `maskEmail`, `randomHex`, `randomToken`, `isSafeRedirectUrl`), `korent.Uuid`, `korent.Dict`, signed cookie `korent.flash` (`FlashBag`), `korent.errors` (HTML/JSON negotiation), and lock-free Prometheus `Config.metrics_path = "/metrics"`.',
	'- **Auth & OAuth2**: `AuthUser`, `RequireRole`, `RequirePermission`, `CurrentUser(User)` accept Bearer JWT or HttpOnly cookie (`korent_session`). Use `ctx.setAuthCookies(sub, role)`, `ctx.clearAuthCookies()`, and `ctx.clearCookieOpts(name, .{ .path = "/" })`. Built-in `korent.oauth2` provides S256 PKCE (`generatePkce`, `generateState`, `authorizationUrl`, `exchangeCode`) with `oauth2.google` and `oauth2.github` presets.',
	'- **Lifecycle**: `Config.before_startup`, `Config.after_startup`, and `Config.before_shutdown` take `[]const korent.LifecycleFn` (`fn (app: *korent.AppState) !void`). Set `.auto_connect = false` to stop Korent auto-connecting `db`/`storage`/`redis`/`cache`, then call `app.connectDb()`, `app.connectDbWith(cfg)`, `app.setDb(db)`, `app.connectRedis()`, `app.connectCache()`, `app.connectCacheRedisWith(cfg)`, `app.connectStorage()` yourself. Attach state with `app.setState(T, ptr)` and read it in handlers with `ctx.appState(T)`. Shutdown hooks run in reverse order.',
	'- **Cache Redis**: `korent.RedisCache()` reuses `Config.redis`; `korent.RedisCacheWith(.{ .url = "redis://host:6379/1" })` opens a dedicated cache Redis (own host/port/password/`.db` index). `RedisConfig.db` selects the logical database (`SELECT n`).',
	'- **Storage, Cache & Realtime**: `ctx.storage` supports `put`, `get`, `delete`, `presignPut`, `presignPutWithContentType`, `presignGet`, `publicUrl` (`S3Config.public_base_url`), and `ctx.multipart()`. `ctx.cache` supports `korent.MemoryCache` and `korent.RedisCache` with `getOrSet(T, ...)`. `ctx.livekit` supports `ctx.livekitToken`, `ctx.verifyLivekitWebhook`, `startRoomRecording`, and `stopRecording`.',
	'- **Outbound HTTP Client**: Use `ctx.http()` inside handlers (arena-backed) or `korent.http.Client.init(io, allocator)` / `korent.http.get/post/postJson/putJson/patchJson/delete`. Supports `.withBaseUrl(...)`, `.withBearer(...)`, `.withHeaders(...)`, `.query`, `.form`, `.basic_auth`, `res.isOk()`, `res.json(T, ctx.arena)`, and `res.jsonManaged(T, allocator)`.',
	'- **Kora Templates & Components**: Configure `Config.templates = korent.Templates(.{ .dir = "templates", .dirs = &.{...}, .globals = &.{ ... }, .helpers = &.{ ... }, .context = buildTemplateContext })`. Call `ctx.render("page.html", .{ ... })` / `ctx.renderToString(...)` / `ctx.html(...)`. Name routes with `.name("users.show")` and resolve with `{url_for("users.show", user_id=user.id)}` in templates or `ctx.urlFor("users.show", .{ .user_id = id })` in Zig.',
	'- **Project setup**: Run `korent new my-api --simple`, `cd my-api`, `korent install`, then `zig build run -- serve`. Use `korent dev` from the project directory for rebuilds and restarts.',
	'- **Application commands**: Pass `serve`, `worker`, `migrate`, `migrate:rollback`, `make:migration <name> --diff`, `seed [name]`, `db:reset [--seed]`, `routes`, `gen:ts [out.ts]`, or `gen:valibot [out.ts]` to the application binary or through `zig build run --`.'
];

export function createLlmsFullText(): string {
	const output = [
		'# Korent: Full Documentation and API Reference',
		'',
		'> Batteries-included, compile-time-typed web framework for Zig 0.17.0.',
		`> Source: ${repositoryUrl}`,
		'',
		'## Critical Zig 0.17.0 and Korent Rules (Read First)',
		'',
		...criticalRules,
		''
	];

	for (const doc of docs) {
		output.push(renderDocMarkdown(doc));
	}

	return `${output.join('\n').trimEnd()}\n`;
}

export function createDocsJsonIndex() {
	return {
		name: 'Korent',
		description: 'Batteries-included, compile-time-typed web framework for Zig 0.17.0.',
		site_url: siteUrl,
		repository_url: repositoryUrl,
		llms_txt: `${siteUrl}/llms.txt`,
		llms_full_txt: `${siteUrl}/llms-full.txt`,
		skill_md: `${siteUrl}/SKILL.md`,
		docs: docs.map((doc) => ({
			slug: doc.slug,
			title: doc.title,
			group: doc.group,
			description: stripInlineMarkdown(doc.description),
			url: `${siteUrl}/docs/${doc.slug}`,
			markdown_url: `${siteUrl}/docs/${doc.slug}.md`,
			sections: doc.sections.map((section) => ({
				id: section.id,
				heading: stripInlineMarkdown(section.heading),
				summary: stripInlineMarkdown(
					section.paragraphs?.[0] ?? section.callouts?.[0]?.body ?? ''
				)
			}))
		}))
	};
}

export function createSkillMarkdown(): string {
	const docList = docs.map(
		(doc) => `- [${doc.title}](${siteUrl}/docs/${doc.slug}.md)`
	);

	return [
		repositorySkill.trimEnd(),
		'',
		'## Website guide list',
		'',
		...docList,
		''
	].join('\n');
}

export function createSitemapXml(): string {
	const urls = [
		`${siteUrl}/`,
		`${siteUrl}/releases`,
		`${siteUrl}/contributing`,
		`${siteUrl}/llms.txt`,
		`${siteUrl}/llms-full.txt`,
		`${siteUrl}/SKILL.md`,
		`${siteUrl}/docs-index.json`,
		...docs.flatMap((doc) => [
			`${siteUrl}/docs/${doc.slug}`,
			`${siteUrl}/docs/${doc.slug}.md`
		])
	];

	const entries = urls.map((loc) => `  <url>\n    <loc>${loc}</loc>\n  </url>`).join('\n');
	return `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${entries}\n</urlset>\n`;
}

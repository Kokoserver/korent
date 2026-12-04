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
		'> Batteries-included, compile-time-typed web framework for Zig 0.16.0.',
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
		'# Korent — Full Documentation & Exact API Reference',
		'',
		'> Batteries-included, compile-time-typed web framework for Zig 0.16.0.',
		`> Source: ${repositoryUrl}`,
		'',
		'## Critical Zig 0.16.0 & Korent Rules (Read First)',
		'',
		'- Target compiler: **Zig 0.16.0**. Use `pub fn main(init: std.process.Init) !void` with `init.gpa`, `init.io`, and `korent.Env.load(init)`.',
		'- Use `std.ArrayList(T) = .empty` (pass allocator to methods like `.append(allocator, item)`).',
		'- **Typed handler returns**: Prefer returning `!User`, `![]Post`, `!?User`, `!korent.Created(User)`, or `!korent.NoContent` so OpenAPI 3.1, `gen:ts`, and `gen:valibot` infer response types automatically. Common errors (`error.BadRequest`, `error.Unauthorized`, `error.Forbidden`, `error.NotFound`, `error.Conflict`, `error.ResponseAlreadySent`) map to HTTP status codes automatically.',
		'- **Validation**: `IntField(.{ .min = 18, .max = 120 })` and `FloatField(.{ .min = 0.0, .max = 100.0 })` take a single options struct; `.type` (e.g. `.type = u6`, `.type = u16`, `.type = f32`) is optional inside the options struct, NOT a leading argument.',
		'- **Database**: `ctx.db` is `?korent.Db` (a runtime vtable interface, NOT `*pg.Pool`). Models support `.index = true` on fields AND composite indexes via `pub const indexes = &[_]korent.Index{ .{ .columns = &.{ "a", "b" }, .unique = true } };`.',
		'- **Auth**: `AuthUser`, `RequireRole("admin")`, `RequirePermission("posts:write")`, and `CurrentUser(User)` accept both `Authorization: Bearer <jwt>` and HttpOnly cookies (`korent_session`). Use `ctx.setAuthCookie`, `ctx.setRefreshCookie`, `ctx.verifyRefreshCookie`, `ctx.clearAuthCookies`, and `korent.loadUser(User)` -> `ctx.user(User)`.',
		'- **Storage, Cache & Realtime**: `ctx.storage` supports `put`, `get`, `delete`, `presignPut`, `presignGet`, and `ctx.multipart()`. `ctx.cache` supports `korent.MemoryCache` and `korent.RedisCache` with `getOrSet(T, ...)`. `ctx.livekit` supports `ctx.livekitToken(...)`, `ctx.verifyLivekitWebhook()`, `korent.livekit.startRoomRecording`, and `stopRecording`.',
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

			for (const bullet of section.bullets ?? []) {
				output.push(`- ${bullet}`);
			}
			if (section.bullets?.length) output.push('');

			for (const example of section.code ?? []) {
				if (example.title) output.push(`### ${example.title}`, '');
				const fence = codeFence(example.code);
				output.push(`${fence}${example.lang}`, example.code, fence, '');
			}

			if (section.note) output.push(`> Note: ${section.note}`, '');
		}
	}

	return `${output.join('\n').trimEnd()}\n`;
}

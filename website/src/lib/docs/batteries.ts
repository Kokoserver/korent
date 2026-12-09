import type { DocPage } from './types';

export const batteriesDocs: DocPage[] = [
	{
		slug: 'templates',
		title: 'Kora Templates & Components',
		group: 'Batteries Included',
		description:
			'Render server-side HTML pages and transactional emails with Kora: strict escaped interpolation, `@if`/`@for` directives, `@props` slot components, automatic `user`/`flash`/`url_for` context, and 20 built-in filters.',
		sections: [
			{
				id: 'kora-config',
				heading: 'Configure Kora Templates',
				paragraphs: [
					'Enable `Config.templates = korent.Templates(.{ ... })`. Setting `.dir = "templates"` is all you need when deploying a `templates/` directory next to your binary. Use `.embedded` only when shipping a single-file binary with no `templates/` folder on disk (or gate it with `if (debug) &.{} else embedded` so dev mode keeps live disk reloads).'
				],
				code: [
					{
						lang: 'zig',
						title: 'Configure globals, custom helpers, and per-render app context',
						code: `fn buildTemplateContext(app: *korent.AppState, context: *korent.TemplateContext) !void {
    _ = app;
    try context.set("site_name", "Acme Cloud");
}

.templates = korent.Templates(.{
    .dir = "templates",
    .dirs = &.{ "shared/templates" },
    .globals = &.{
        .{ .name = "support_email", .value = .{ .string = "help@example.com" } },
    },
    .context = buildTemplateContext,
}),`
					}
				],
				callouts: [
					{
						kind: 'info',
						title: 'Template file resolution',
						body: 'Templates may end in `.html`, `.kora`, or `.kora.html`. Rendering or including `"emails/invite.html"` also resolves `"emails/invite.kora.html"`, and extensionless paths try `.kora.html` then `.kora`.'
					}
				]
			},
			{
				id: 'kora-syntax',
				heading: 'Syntax, Escaping & Automatic Context',
				paragraphs: [
					'Kora escapes all `{ expression }` output by default to prevent XSS, and fails loudly on undefined variables so typos never silently render empty strings. Every `ctx.render(...)` call automatically injects `globals`, `helpers`, `user` (with `hidden` columns stripped), `is_authenticated`, `request` (`path`, `method`), `flash`, `errors`, `old`, and `url_for`.'
				],
				table: {
					headers: ['Syntax', 'Meaning'],
					rows: [
						['`{ expr }`', 'HTML-escaped output (supports filters: `{ name | upper }`).'],
						['`{! expr !}`', 'Raw unescaped HTML output (trusted content only).'],
						['`@if (cond) { ... } @else { ... }`', 'Conditional block.'],
						['`@for (item in items) { ... }`', 'Loop over slices or arrays.'],
						['`@set x = expr`', 'Declare a local template variable.'],
						['`@include("partials/nav.html")`', 'Include another template partial.'],
						['`@* comment *@`', 'Template comment (stripped from output).'],
						['`@raw { ... }` / `{{` `}}` `@@`', 'Literal output without template evaluation.']
					]
				},
				code: [
					{
						lang: 'html',
						title: 'Navbar using automatic user context and url_for',
						code: `<nav>
  <a href="{ url_for("home") }">{ site_name }</a>
  @if (is_authenticated) {
    <span>Hi, { user.username }</span>
    <a href="{ url_for("users.show", user_id=user.id) }">Profile</a>
  } @else {
    <a href="{ url_for("auth.login") }">Sign in</a>
  }
</nav>`
					}
				]
			},
			{
				id: 'kora-components',
				heading: 'Components & Slots',
				paragraphs: [
					'Place reusable UI components in `components/{Name}.kora` (or `.kora.html`). Declare typed props with `@props(...)` and pass default `<slot>` or named `<template slot="footer">` children.'
				],
				code: [
					{
						lang: 'html',
						title: 'templates/components/Card.kora',
						code: `@props(title, tone="default")
<section class="card card-{ tone }">
  <header><h2>{ title }</h2></header>
  <div class="card-body"><slot /></div>
  <footer><slot name="footer" /></footer>
</section>`
					},
					{
						lang: 'html',
						title: 'Using <Card> in a page or email',
						code: `<Card title="Team Invite" tone="accent">
  <p>You were invited by { inviter_name }.</p>
  <template slot="footer">
    <a href="{ accept_url }">Accept Invitation</a>
  </template>
</Card>`
					}
				]
			}
		]
	},
	{
		slug: 'storage',
		title: 'File Storage (Local & S3)',
		group: 'Batteries Included',
		description:
			'Store files on local disk with built-in path-traversal protection, or connect AWS S3, Cloudflare R2, MinIO, and Contabo with SigV4 presigned browser upload URLs.',
		sections: [
			{
				id: 'local-and-s3',
				heading: 'Local Disk & S3-Compatible Storage',
				paragraphs: [
					'Switch between `korent.LocalStorage(.{ .dir = "./uploads" })` in development and `korent.S3(.{ ... })` in production without changing handler code. `LocalStorage` rejects path traversal (`..`, leading `/`/`\\`, control bytes) internally with `error.InvalidStorageKey`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Configure S3 / R2 and generate presigned upload URLs',
						code: `.storage = korent.S3(.{
    .bucket = env.get("S3_BUCKET", "uploads"),
    .region = env.get("S3_REGION", "auto"),
    .endpoint = env.get("S3_ENDPOINT", ""),
    .access_key = env.get("S3_ACCESS_KEY", ""),
    .secret_key = env.get("S3_SECRET_KEY", ""),
    .public_base_url = env.get("CDN_BASE_URL", "https://cdn.example.com"),
}),

// Issue a direct-to-S3 browser upload URL inside a handler:
fn requestUploadUrl(ctx: *korent.Context, user: korent.AuthUser) !void {
    const store = ctx.storage orelse return ctx.err(500, "Storage not configured");
    const key = try std.fmt.allocPrint(ctx.arena, "uploads/{s}/clip.mp4", .{user.sub});

    const upload_url = try store.presignPutWithContentType(ctx.arena, key, "video/mp4", 900);
    const cdn_url = try store.publicUrl(ctx.arena, key);

    try ctx.ok(.{ .upload_url = upload_url, .public_url = cdn_url });
}`
					}
				]
			}
		]
	},
	{
		slug: 'caching',
		title: 'Caching',
		group: 'Batteries Included',
		description:
			'Cache expensive database queries and API responses with a bounded in-memory TTL store, shared Redis, or a dedicated cache Redis instance using `getOrSet(T)`.',
		sections: [
			{
				id: 'cache-backends',
				heading: 'In-Memory TTL & Dedicated Redis Cache',
				paragraphs: [
					'Choose from three cache configurations in `Config.cache`:'
				],
				bullets: [
					'`korent.MemoryCache(.{ .max_entries = 4096 })` — zero-dependency bounded in-memory TTL cache.',
					'`korent.RedisCache()` — reuses `Config.redis`.',
					'`korent.RedisCacheWith(.{ .url = "redis://host:6379/1" })` — opens a dedicated Redis connection and logical DB index isolated from background job queues.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Cache-aside pattern with ctx.cache.getOrSet(T)',
						code: `fn getLeaderboard(ctx: *korent.Context) ![]LeaderRow {
    const cache = ctx.cache orelse return try fetchLeaderboardFromDb(ctx);

    return try cache.getOrSet(
        []LeaderRow,
        ctx.arena,
        "leaderboard:global",
        60, // TTL in seconds
        ctx,
        fetchLeaderboardFromDb,
    );
}`
					}
				]
			}
		]
	},
	{
		slug: 'jobs',
		title: 'Background Jobs & Workers',
		group: 'Batteries Included',
		description:
			'Offload emails, video transcoding, and webhook deliveries to Redis-backed background queues and process them with `zig build run -- worker`.',
		sections: [
			{
				id: 'queues-and-workers',
				heading: 'Register Workers & Enqueue Jobs',
				paragraphs: [
					'Declare named worker queues with `korent.Workers(.{ korent.Worker("emails", handleEmail), ... })`. Enqueue JSON payloads from any HTTP handler using `ctx.jobs`, and run the worker process from the exact same compiled binary.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Define worker handlers and enqueue from a route',
						code: `fn handleEmail(allocator: std.mem.Allocator, queue: []const u8, payload: []const u8) !void {
    _ = allocator;
    std.log.info("[{s}] sending email payload={s}", .{ queue, payload });
}

// In Config:
.workers = korent.Workers(.{
    korent.Worker("emails", handleEmail),
    korent.Worker("billing", handleBilling),
}),

// Inside an HTTP handler:
fn inviteUser(ctx: *korent.Context) !void {
    if (ctx.jobs) |jobs| {
        try jobs.enqueue("emails", .{ .to = "new@example.com", .template = "invite" });
    }
    try ctx.status(korent.status.accepted, .{ .queued = true });
}`
					},
					{
						lang: 'bash',
						title: 'Run the worker process',
						code: `zig build run -- worker`
					}
				]
			}
		]
	},
	{
		slug: 'realtime',
		title: 'Realtime (WebSockets, SSE & Calls)',
		group: 'Batteries Included',
		description:
			'Build live chat rooms with `korent.Ws` and `WsHub`, stream AI tokens or notifications via Server-Sent Events (`korent.sse`), and add WebRTC audio/video calls with LiveKit.',
		sections: [
			{
				id: 'websockets-and-sse',
				heading: 'WebSocket Rooms & Server-Sent Events (SSE)',
				paragraphs: [
					'Mount WebSocket endpoints with `korent.Ws("/ws/chat", ChatHandler)` and broadcast messages to rooms using `korent.WsHub`. For unidirectional live updates (notifications, LLM streaming), use `ctx.sseStream()` and `ctx.sendSse(&stream)`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Streaming Server-Sent Events (SSE)',
						code: `fn streamEvents(ctx: *korent.Context) !void {
    var stream = ctx.sseStream();
    try stream.event("status", "{\"step\":\"connected\"}");
    try stream.event("progress", "{\"percent\":100}");
    ctx.sendSse(&stream);
}`
					}
				]
			},
			{
				id: 'livekit',
				heading: 'Audio, Video Calls & Recording (LiveKit)',
				paragraphs: [
					'Configure `Config.livekit = korent.LiveKit(.{ .url = ..., .api_key = ..., .api_secret = ... })` to mint participant access tokens (`ctx.livekitToken`), start/stop room egress recordings, and verify signed LiveKit webhooks (`ctx.verifyLivekitWebhook`).'
				],
				code: [
					{
						lang: 'zig',
						title: 'Mint a room token and verify LiveKit webhooks',
						code: `fn joinCall(ctx: *korent.Context, user: korent.AuthUser) !void {
    const token = try ctx.livekitToken(.{
        .room = "standup-daily",
        .identity = user.sub,
        .can_publish = true,
        .can_subscribe = true,
    });
    try ctx.ok(.{ .token = token });
}

fn livekitWebhook(ctx: *korent.Context) !void {
    const event = try ctx.verifyLivekitWebhook();
    std.log.info("LiveKit event: {s}", .{event.event});
    try ctx.ok(.{ .ok = true });
}`
					}
				]
			}
		]
	},
	{
		slug: 'http-client',
		title: 'Outbound HTTP Client',
		group: 'Batteries Included',
		description:
			'Call external REST APIs from handlers with arena-backed `ctx.http()` or from background workers using standalone `korent.http.Client`.',
		sections: [
			{
				id: 'handler-http',
				heading: 'Outbound Requests Inside Handlers',
				paragraphs: [
					'Call `ctx.http()` to get a pre-configured client backed by your request arena. Chain `.withBaseUrl(...)`, `.withBearer(...)`, or `.withHeaders(...)` and decode typed JSON responses with `res.json(T, ctx.arena)`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Calling a third-party JSON API with ctx.http()',
						code: `const WeatherOut = struct { temp_c: f64, summary: []const u8 };

fn fetchWeather(ctx: *korent.Context) !WeatherOut {
    const client = ctx.http()
        .withBaseUrl("https://api.weather.example")
        .withBearer(weather_api_key);

    const res = try client.get("/v1/current", .{
        .query = &.{ .{ "city", "Berlin" } },
    });
    if (!res.isOk()) return error.UpstreamFailed;

    return try res.json(WeatherOut, ctx.arena);
}`
					}
				]
			},
			{
				id: 'standalone-http',
				heading: 'One-Shot Requests in Workers & Scripts',
				paragraphs: [
					'Outside HTTP handlers (such as background workers or `afterStartup` hooks), use `korent.http.Client.init(io, allocator)` or one-shot helpers `korent.http.get`, `postJson`, `putJson`, `patchJson`, and `delete` with `res.jsonManaged(T, allocator)`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Form POST with Basic Auth in a background worker',
						code: `var client = korent.http.Client.init(io, allocator);
const res = try client.post("https://api.stripe.com/v1/customers", .{
    .basic_auth = .{ .username = stripe_secret_key, .password = "" },
    .form = &.{
        .{ "email", "alex@example.com" },
        .{ "name", "Alex" },
    },
});
defer res.deinit();`
					}
				]
			}
		]
	},
	{
		slug: 'frontend',
		title: 'OpenAPI, TypeScript, Valibot & SPA',
		group: 'Batteries Included',
		description:
			'Generate a typed TypeScript API client and Valibot v1 runtime schemas straight from your Zig routes, auto-sync them with `korent dev`, and serve a built SPA from one binary.',
		sections: [
			{
				id: 'ts-and-valibot',
				heading: 'TypeScript Client & Valibot Schema Generation',
				paragraphs: [
					'Korent inspects your compile-time route tree, `Body(T)`, `QueryParams(T)`, and `Result(T)` types to generate a zero-dependency TypeScript client (`gen:ts`) and matching Valibot v1 validation schemas (`gen:valibot`).'
				],
				code: [
					{
						lang: 'bash',
						title: 'Generate once or watch continuously in dev mode',
						code: `zig build run -- gen:ts ../web/src/lib/api.ts
zig build run -- gen:valibot ../web/src/lib/schemas.ts

# Or watch & auto-regenerate whenever Zig files change:
korent dev --ts ../web/src/lib/api.ts --valibot ../web/src/lib/schemas.ts`
					},
					{
						lang: 'ts',
						title: 'Using the generated client with HttpOnly cookies',
						code: `import { createClient } from '$lib/api';

export const api = createClient({
  baseUrl: import.meta.env.VITE_API_URL,
  credentials: 'include', // Sends HttpOnly korent_session cookie automatically
});

const post = await api.getPost({ id: '550e8400-e29b-41d4-a716-446655440000' });`
					}
				]
			},
			{
				id: 'spa-hosting',
				heading: 'Single-Binary SPA Hosting',
				paragraphs: [
					'Serve your API routes and a built frontend (`dist/` or `build/`) from the same Korent binary with `korent.Static` or `korent.StaticSpa` (which falls back to `index.html` for client-side routes).'
				],
				code: [
					{
						lang: 'zig',
						title: 'Mount API routes alongside a built SPA',
						code: `.routes = korent.Routes(.{
    korent.Include("/api/v1", api_routes.routes()),
    korent.StaticSpa("/", "web/build"),
}),`
					}
				]
			}
		]
	}
];

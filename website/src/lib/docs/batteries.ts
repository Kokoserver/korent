import type { DocPage } from './types';

export const batteriesDocs: DocPage[] = [
	{
		slug: 'smtp',
		title: 'SMTP Email',
		group: 'Batteries Included',
		description:
			'Send plain-text and HTML email through your SMTP relay with `korent.smtp.Client` or `ctx.smtp(config)`.',
		sections: [
			{
				id: 'send-email',
				heading: 'Send an email',
				paragraphs: [
					'Load the relay settings from your environment and pass them to the SMTP client. Use bare ASCII email addresses for the sender and recipients. Subjects and bodies support UTF-8.',
					'In a route handler, `ctx.smtp(config)` uses the request’s I/O and allocator. To send a Kora template, pass the result of `ctx.renderToString(...)` as `.body` and set `.content_type = .html`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Send an email from a standalone program',
						code: `const std = @import("std");
const korent = @import("korent");

pub fn main(init: std.process.Init) !void {
    var env = try korent.Env.load(init, ".env");
    defer env.deinit();

    const mailer = korent.smtp.Client.init(init.io, init.gpa, .{
        .host = try env.require("SMTP_HOST"),
        .credentials = .{
            .username = try env.require("SMTP_USERNAME"),
            .password = try env.require("SMTP_PASSWORD"),
        },
    });
    try mailer.send(.{
        .from = try env.require("SMTP_FROM"),
        .to = &.{ "ada@example.com", "grace@example.com" },
        .subject = "Welcome to Korent",
        .body = "Thanks for signing up.",
    });
}`
					}
				]
			},
			{
				id: 'relay-settings',
				heading: 'Configure the relay',
				paragraphs: [
					'Use `.port` to override the default. TLS validates the relay hostname and certificate against the system trust store. Supply `.credentials` to use AUTH PLAIN or AUTH LOGIN over verified TLS.'
				],
				table: {
					headers: ['Security', 'Default port', 'Connection behavior'],
					rows: [
						['`.starttls` (default)', '587', 'Requires the relay to upgrade the SMTP connection to TLS.'],
						['`.implicit_tls`', '465', 'Starts TLS as soon as the connection opens.'],
						['`.plaintext`', '25', 'Uses unauthenticated SMTP for a local or trusted relay.']
					]
				}
			},
			{
				id: 'delivery-results',
				heading: 'Handle submission results',
				paragraphs: [
					'`send` blocks until the relay accepts the message or an error occurs. If any recipient is rejected, the client closes the transaction before transmitting the message body.',
					'`error.SmtpTemporaryFailure` and `error.SmtpPermanentFailure` correspond to 4xx and 5xx relay replies. If the final delivery acknowledgement is lost, `error.SmtpDeliveryUnknown` indicates that retrying may send a duplicate.'
				]
			}
		]
	},
	{
		slug: 'templates',
		title: 'Kora Templates & Components',
		group: 'Batteries Included',
		description:
			'Render server-side HTML pages and transactional emails with Kora: strict escaped interpolation, `@if`/`@for`/`@with` directives, `@props` slot components, automatic `user`/`flash`/`url_for` context, and standalone `korent.Kora`.',
		sections: [
			{
				id: 'kora-config',
				heading: 'Configure Kora Templates',
				paragraphs: [
					'Set `.dir = "templates"` when deploying a template directory beside your binary, or use `.embedded` to ship the templates inside the binary.',
					'On `main`, set `.precompile = &.{"components/Card.kora.html"}` to load selected filesystem templates once at production startup. Debug mode reads filesystem templates on each render. Repeated includes and components reuse their parsed template within the same render.'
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
						['`@with (x = expr) { ... }`', 'Scoped local binding block.'],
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
				heading: 'Components, Slots & Standalone Engine API',
				paragraphs: [
					'Place reusable UI components in `components/{Name}.kora` (or `.kora.html`). Declare typed props with `@props(...)` and pass default `<slot>` or named `<template slot="footer">` children.',
					'Outside HTTP handlers (for example, rendering transactional emails in background workers), use `korent.kora.render(allocator, source, data)` or construct a `korent.Kora` (`Engine`) directly.'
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
				],
				table: {
					headers: ['Standalone `korent.Kora` / `ctx` API', 'Purpose'],
					rows: [
						['`ctx.render(name, data)` / `ctx.renderStatus(code, name, data)`', 'Renders template and sends HTML response.'],
						['`ctx.renderToString(name, data)`', 'Renders template into an arena-allocated HTML string (ideal for emails).'],
						['`korent.kora.render(alloc, source, data)`', 'One-shot render of an inline Kora template string.'],
						['`Kora.init(alloc)` / `Kora.initDir(io, alloc, dir)` / `Kora.initEmbedded(...)`', 'Constructs a standalone template engine.'],
						['`engine.addTemplate` / `engine.precompile` / `engine.addGlobal` / `engine.addHelper` / `engine.addRoute`', 'Registers templates, precompiled ASTs, globals, custom Zig helpers, and named routes.'],
						['`engine.render(name, data)` / `engine.renderString(src, data)` / `engine.urlFor(...)`', 'Renders named or inline templates and resolves route URLs.'],
						['`{! csrf_field() !}` / `{! csrf_field("_token") !}` / `{csrf_token()}`', 'Built-in Kora helpers rendering a hidden CSRF `<input>` tag or raw token populated by `ctx.session()` or `ctx.setCsrfToken(...)`.']
					]
				}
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
					'Switch between `korent.LocalStorage(.{ .dir = "./uploads" })` in development and `korent.S3(.{ ... })` in production without changing handler code. `LocalStorage` rejects path traversal (`..`, leading `/`/`\\`, control bytes) internally with `error.InvalidStorageKey` via `korent.storage.validateKey`.'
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
				],
				table: {
					headers: ['`korent.Storage` Method', 'Description'],
					rows: [
						['`Storage.init(io, cfg)`', 'Initializes either `LocalBackend` or `S3Backend` from `StorageConfig`.'],
						['`store.put(alloc, key, data, content_type)`', 'Uploads raw bytes to local disk or S3.'],
						['`store.get(alloc, key)`', 'Downloads object bytes (caller owns returned slice).'],
						['`store.delete(alloc, key)`', 'Deletes object by key.'],
						['`store.presignPut(alloc, key, expires_sec)`', 'Generates a SigV4 presigned `PUT` URL.'],
						['`store.presignPutWithContentType(alloc, key, ct, expires_sec)`', 'Generates a SigV4 presigned `PUT` URL locked to a specific `Content-Type`.'],
						['`store.presignGet(alloc, key, expires_sec)`', 'Generates a time-limited SigV4 presigned `GET` download URL.'],
						['`store.publicUrl(alloc, key)`', 'Builds a public CDN URL using `S3Config.public_base_url`.']
					]
				}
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
					'`korent.MemoryCache(.{ .max_entries = 4096 })`: zero-dependency bounded in-memory TTL cache.',
					'`korent.RedisCache()`: reuses `Config.redis`.',
					'`korent.RedisCacheWith(.{ .url = "redis://host:6379/1" })`: opens a dedicated Redis connection and logical DB index isolated from background job queues.'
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
				],
				table: {
					headers: ['`korent.Cache` / `MemoryCacheStore` Method', 'Description'],
					rows: [
						['`cache.get(alloc, key)`', 'Returns cached raw string bytes (`?[]u8`) or `null` if missing/expired.'],
						['`cache.set(alloc, key, value, ttl_secs)`', 'Stores raw string bytes with a TTL in seconds.'],
						['`cache.del(alloc, key)`', 'Evicts a key immediately.'],
						['`cache.getJson(T, alloc, key)` / `cache.setJson(alloc, key, val, ttl_secs)`', 'Deserializes or serializes any Zig struct/slice as JSON.'],
						['`cache.getOrSet(T, alloc, key, ttl_secs, ctx, loader_fn)`', 'Cache-aside helper: returns cached `T` on hit, or runs `loader_fn`, caches, and returns it on miss.'],
						['`MemoryCacheStore.clear()` / `.len()` / `.getAt(...)` / `.setAt(...)`', 'Direct management and deterministic time-injected testing on `MemoryCacheStore`.']
					]
				}
			}
		]
	},
	{
		slug: 'jobs',
		title: 'Background Jobs, Cron & Redis',
		group: 'Batteries Included',
		description:
			'Offload emails, webhooks, and recurring maintenance to Redis-backed background queues (`JobQueue`), exponential-backoff retries, DLQ, and pure-Zig 5-field UTC cron schedules (`korent.Schedule` & `CronExpr`).',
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
        try jobs.enqueue(ctx.arena, "emails", .{
            .to = "new@example.com",
            .template = "invite",
        });
    }
    try ctx.status(korent.status.HTTP_202_ACCEPTED, .{ .queued = true });
}`
					},
					{
						lang: 'bash',
						title: 'Run the worker process',
						code: `zig build run -- worker`
					}
				]
			},
			{
				id: 'retries-dlq-delayed',
				heading: 'Retries, Dead-Letter Queues & Delayed Jobs',
				paragraphs: [
					'Every worker supports exponential-backoff retries and automatic dead-letter queuing via `.withRetry(.{ ... })`. Failed jobs are scheduled in `<queue>:delayed` (Redis sorted set) and promoted atomically with `ZREM` when due; exhausted jobs move to `<queue>:dead` with failure metadata and can be inspected or replayed.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Configure RetryPolicy, delayed jobs & DLQ replay',
						code: `.workers = korent.Workers(.{
    korent.Worker("emails", sendEmail).withRetry(.{
        .max_retries = 5,
        .base_delay_secs = 10,
        .max_delay_secs = 600,
        .dead_letter_suffix = ":dead",
    }),
}),

// Enqueue with a delay (seconds from now or explicit Unix timestamp):
try jobs.enqueueIn(ctx.arena, "emails", .{ .to = "ada@example.com" }, 60);
try jobs.enqueueAt(ctx.arena, "emails", .{ .to = "ada@example.com" }, run_at_unix_secs);

// Inspect & replay Dead-Letter Queue items:
const failed_count = try jobs.deadLetterCount(ctx.arena, "emails");
const replayed = try jobs.replayDeadLetters(ctx.arena, "emails", 50);`
					}
				]
			},
			{
				id: 'cron-schedules',
				heading: 'Cron Schedules (`korent.Schedule` & `CronExpr`)',
				paragraphs: [
					'Register recurring 5-field UTC cron jobs on `Config.schedules` using `korent.Schedules(.{ korent.Schedule(name, expr, handler), ... })`. Schedules run inside `zig build run -- worker` alongside Redis queue workers, or **standalone without Redis** when no `.workers` are configured.',
					'Every cron expression is validated eagerly at worker startup. Each matching job fires at most once per UTC minute inside a fresh per-run arena allocator, and errors are logged without stopping other scheduled jobs.'
				],
				table: {
					headers: ['Expression', 'Schedule (UTC)', 'Operators Used'],
					rows: [
						['`*/5 * * * *`', 'Every 5 minutes', 'Step (`*/N`)'],
						['`*/15 * * * *`', 'Every 15 minutes', 'Step (`*/N`)'],
						['`0 * * * *`', 'Top of every hour', 'Exact value'],
						['`0 3 * * *`', 'Daily at 03:00 UTC', 'Exact minute & hour'],
						['`0 9 * * 1-5`', 'Weekdays (Mon to Fri) at 09:00 UTC', 'Inclusive range (`A-B`)'],
						['`0-30/5 8-18 * * 1-5`', 'Every 5 min in first half of work hours', 'Stepped range (`A-B/N`)'],
						['`0,30 6,18 * * 0,7`', 'Sundays at 06:00, 06:30, 18:00, 18:30 UTC', 'Comma list (`0` and `7` = Sunday)']
					]
				},
				code: [
					{
						lang: 'zig',
						title: 'Register recurring cron schedules on Config.schedules',
						code: `fn cleanupSessions(allocator: std.mem.Allocator) !void {
    _ = allocator;
    std.log.info("Purging expired sessions...", .{});
}

fn sendDailyDigest(allocator: std.mem.Allocator) !void {
    _ = allocator;
    std.log.info("Sending 08:00 UTC daily digest...", .{});
}

var app = korent.Korent(.{
    // Works with Redis workers or standalone (no Redis needed if .workers is empty)
    .schedules = korent.Schedules(.{
        korent.Schedule("cleanup_sessions", "*/15 * * * *", cleanupSessions),
        korent.Schedule("daily_digest", "0 8 * * *", sendDailyDigest),
        korent.Schedule("weekly_billing", "30 9 * * 1", sendDailyDigest),
    }),
});`
					},
					{
						lang: 'zig',
						title: 'Parse, match, and compute next run times with korent.CronExpr',
						code: `const cron = try korent.CronExpr.parse("30 9 * * 1");

const now = korent.DateTime.now(io);
if (cron.matches(now)) {
    // Current UTC minute matches the schedule
}

// Searches up to 4 years ahead (including leap years)
if (cron.nextRunAfter(now.toTimestamp())) |next_unix| {
    const next_dt = korent.DateTime.fromTimestamp(next_unix);
    std.log.info("Next run: {d}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2} UTC", .{
        next_dt.year, next_dt.month, next_dt.day, next_dt.hour, next_dt.minute,
    });
}`
					}
				],
				callouts: [
					{
						kind: 'tip',
						title: 'Run schedules in one worker',
						body: 'Each process remembers its last run in memory. A restart clears that state and Korent skips missed minutes. Make your handlers safe to repeat. When you restrict both day fields, both must match. Redis removes a job when a worker takes it, so a crash before the worker records a retry can lose the job.'
					}
				]
			},
			{
				id: 'redis-client',
				heading: 'Direct `RedisClient` API',
				paragraphs: [
					'Korent includes a pure-Zig RESP2 `korent.RedisClient` (`ctx.redis`) for direct key/value operations, atomic counters, and list queues.'
				],
				table: {
					headers: ['`RedisClient` / `JobQueue` Method', 'Description'],
					rows: [
						['`RedisClient.connect(io, cfg)` / `.deinit()`', 'Connects to Redis (supports `url`, `password`, and `SELECT <db>`).'],
						['`rc.get(alloc, key)` / `rc.set(alloc, key, val)` / `rc.del(alloc, key)`', 'Basic string `GET`, `SET`, and `DEL`.'],
						['`rc.setEx(alloc, key, ttl_secs, val)`', 'Sets a key with an expiration (`SETEX`).'],
						['`rc.incr(alloc, key)` / `rc.expire(alloc, key, ttl)` / `rc.incrWithExpiry(alloc, key, ttl)`', 'Atomic counter increments and TTL assignment.'],
						['`rc.lpush(alloc, queue, payload)` / `rc.brpop(alloc, queue)` / `rc.brpopQueues(alloc, queues)`', 'Blocking list push/pop primitives powering `JobQueue`.'],
						['`jobs.enqueue(alloc, queue, payload)` / `jobs.runWorker(...)` / `jobs.runWorkers(...)`', 'Serializes JSON payloads onto Redis lists and runs worker dispatch loops.']
					]
				}
			}
		]
	},
	{
		slug: 'realtime',
		title: 'Realtime (WebSockets, SSE & Calls)',
		group: 'Batteries Included',
		description:
			'Use `korent.Ws` and `WsHub` for chat rooms, format a buffered SSE response, or add audio and video calls with LiveKit.',
		sections: [
			{
				id: 'websockets-and-sse',
				heading: 'WebSocket Rooms & Server-Sent Events (SSE)',
				paragraphs: [
					'Mount WebSocket endpoints with `korent.Ws("/ws/chat", handler)` and manage room subscriptions with `korent.WsHub`. For SSE, collect frames with `ctx.sseStream()` and send them together with `ctx.sendSse(&stream)`.',
					'See the [calls guide](https://github.com/Kokoserver/korent/blob/main/docs/calls-guide.md) for room access, recording and disconnect examples.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Build a server-sent events response',
						code: `fn streamEvents(ctx: *korent.Context) !void {
    var stream = ctx.sseStream();
    try stream.send(.{ .event = "status", .data = "connected" });
    try stream.send(.{ .event = "progress", .data = "100" });
    ctx.sendSse(&stream);
}`
					}
				],
				table: {
					headers: ['`WsHub` / `sse.Stream` Method', 'Description'],
					rows: [
						['`WsHub.init(io, alloc)` / `.deinit()`', 'Creates a thread-safe WebSocket room hub.'],
						['`hub.join(room, conn)` / `hub.leave(room, conn)`', 'Adds or removes a `*korent.WsConn` from a named room.'],
						['`hub.broadcast(room, msg, exclude)`', 'Broadcasts text to every socket in `room` (optionally excluding the sender).'],
						['`hub.roomCount(room)`', 'Returns the active connection count for `room`.'],
						['`sse.Stream.init(alloc)` / `stream.send(.{ .id, .event, .data, .retry_ms })` / `stream.bytes()`', 'Formats `text/event-stream` frames.']
					]
				}
			},
			{
				id: 'livekit',
				heading: 'Audio, Video Calls & Recording (LiveKit)',
				paragraphs: [
					'Configure `Config.livekit = korent.LiveKit(.{ .url = ..., .api_key = ..., .api_secret = ... })` to mint participant access tokens (`ctx.livekitToken`), start/stop room egress recordings (`livekit.startRoomRecording`, `livekit.stopRecording`), and verify signed LiveKit webhooks (`ctx.verifyLivekitWebhook`).'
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
    const event = ctx.verifyLivekitWebhook() catch return ctx.unauthorized("Invalid LiveKit webhook");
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
			'Call external REST APIs from handlers with arena-backed `ctx.http()` or from background workers using standalone `korent.http.Client` and one-shot helpers.',
		sections: [
			{
				id: 'handler-http',
				heading: 'Outbound Requests Inside Handlers',
				paragraphs: [
					'`ctx.http()` allocates response data in the request arena and reuses outbound connections when the application pool is available. Set `.keep_alive = false` for a one-shot request.',
					'To use connection pooling in standalone code, own a `korent.http.Pool` and pass it to `korent.http.Client.initPooled(&pool, request_allocator)`. Call `pool.deinit()` after all borrowers finish.'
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
        .query = &.{ .{ .name = "city", .value = "Berlin" } },
    });
    if (!res.isOk()) return error.UpstreamFailed;

    return try res.json(WeatherOut, ctx.arena);
}`
					}
				]
			},
			{
				id: 'standalone-http',
				heading: 'One-Shot Requests, Form Data & Response Helpers',
				paragraphs: [
					'Outside HTTP handlers (such as background workers or `afterStartup` hooks), use `korent.http.Client.init(io, allocator)` or top-level one-shot helpers (`korent.http.get`, `post`, `put`, `patch`, `delete`, `postJson`, `putJson`, `patchJson`). Always call `defer res.deinit()` when using a general-purpose allocator.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Form POST with Basic Auth in a background worker',
						code: `const client = korent.http.Client.init(io, allocator);
var res = try client.post("https://api.stripe.com/v1/customers", .{
    .basic_auth = .{ .username = stripe_secret_key, .password = "" },
    .form = &.{
        .{ .name = "email", .value = "alex@example.com" },
        .{ .name = "name", .value = "Alex" },
    },
});
defer res.deinit();`
					}
				],
				table: {
					headers: ['Client / Response Method', 'Description'],
					rows: [
						['`.withBaseUrl(url)` / `.withBearer(tok)` / `.withHeaders(hdrs)`', 'Returns a derived `Client` with default base URL or headers.'],
						['`.get` / `.post` / `.put` / `.patch` / `.delete` / `.request`', 'Sends HTTP requests with `RequestOptions` (`.headers`, `.query`, `.form`, `.body`, `.basic_auth`).'],
						['`.postJson` / `.putJson` / `.patchJson`', 'Serializes any Zig struct as JSON and sets `Content-Type: application/json`.'],
						['`res.isOk()` / `res.text()`', 'Checks `2xx` status and returns raw response body text.'],
						['`res.json(T, arena)` / `res.jsonManaged(T, gpa)`', 'Parses JSON body into `T` (arena-backed) or `std.json.Parsed(T)` (caller calls `.deinit()`).']
					]
				}
			}
		]
	},
	{
		slug: 'frontend',
		title: 'OpenAPI, TypeScript, Valibot & SPA',
		group: 'Batteries Included',
		description:
			'Generate a typed TypeScript API client and Valibot v1 runtime schemas straight from your Zig routes, auto-sync them with `korent dev`, and serve static assets or a built SPA from one binary.',
		sections: [
			{
				id: 'ts-and-valibot',
				heading: 'TypeScript Client & Valibot Schema Generation',
				paragraphs: [
					'Korent inspects your compile-time route tree, `Body(T)`, `QueryParams(T)`, and `Result(T)` types to generate OpenAPI 3.1 (`korent.openapi`), a zero-dependency TypeScript client (`gen:ts` / `korent.tsgen`), and matching Valibot v1 validation schemas (`gen:valibot` / `korent.valibot`).'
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
						code: `import { createApiClient } from '$lib/api';

export const api = createApiClient({
  baseUrl: import.meta.env.VITE_API_URL,
  credentials: 'include', // Sends HttpOnly korent_session cookie automatically
});

// Generated for a route registered as GET /posts/:id.
const post = await api.getPostsById({ id: '550e8400-e29b-41d4-a716-446655440000' });`
					}
				]
			},
			{
				id: 'spa-hosting',
				heading: 'Static Assets & Single-Binary SPA Hosting',
				paragraphs: [
					'Serve static directories with `korent.Static("/assets", "public")` (includes automatic MIME detection and weak ETag `304 Not Modified` caching) or mount a built SPA with `korent.StaticSpa("web/build")` (falls back to `index.html` for client-side routes).'
				],
				code: [
					{
						lang: 'zig',
						title: 'Mount API routes alongside static assets and a built SPA',
						code: `.routes = korent.Routes(.{
    korent.Include("/api/v1", api_routes.routes),
    korent.Static("/assets", "public/assets"),
    korent.StaticSpa("web/build"),
}),`
					}
				]
			}
		]
	},
	{
		slug: 'utilities',
		title: 'Utilities (DateTime, Strings, UUID & Dict)',
		group: 'Batteries Included',
		description:
			'Everyday web utilities built into Korent: UTC `DateTime` parsing/arithmetic, ergonomic string helpers (`korent.str`), slug/token/redirect helpers (`korent.utils`), RFC 4122 `Uuid`, and dynamic `Dict`.',
		sections: [
			{
				id: 'datetime',
				heading: 'UTC Date & Time (`korent.date` / `korent.DateTime`)',
				paragraphs: [
					'`korent.date` and `korent.DateTime` handle UTC timestamps, ISO-8601 parsing and formatting, date arithmetic, expiry checks, calendar helpers, and JSON serialization with zero external dependencies.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Current time, ISO-8601 parsing, arithmetic, and expiry checks',
						code: `const dt = korent.date;

const now = dt.now(ctx.io);
const expires_at = now.addDays(7);
const iso = try expires_at.formatIso8601(ctx.arena); // "2026-12-16T12:00:00Z"

const parsed = try korent.DateTime.parseIso8601("2026-12-09T10:30:00Z");
const expired = parsed.isExpired(ctx.io);
const day_start = parsed.startOfDay();
const diff_secs = expires_at.diffSeconds(now);`
					}
				],
				table: {
					headers: ['`korent.date` / `DateTime` API', 'Purpose'],
					rows: [
						['`date.now(io)` / `date.nowTimestamp(io)` / `date.nowMillis(io)`', 'Current UTC `DateTime`, Unix seconds, or Unix milliseconds.'],
						['`DateTime.fromTimestamp(sec)` / `.toTimestamp()`', 'Converts between Unix seconds and `DateTime`.'],
						['`DateTime.parseDate(s)` / `DateTime.parseIso8601(s)`', 'Parses `YYYY-MM-DD` or ISO-8601 UTC timestamps.'],
						['`.formatDate(alloc)` / `.formatIso8601(alloc)` / `*Buf`', 'Formats to heap slice or stack buffer (`[10]u8` / `[20]u8`).'],
						['`.addSeconds` / `.addMinutes` / `.addHours` / `.addDays` / `.addWeeks`', 'Returns a shifted `DateTime` (accepts positive or negative `i64`).'],
						['`.diffSeconds(other)` / `.isBefore` / `.isAfter` / `.isExpired(io)`', 'Compares timestamps and checks expiration.'],
						['`.startOfDay()` / `.endOfDay()` / `.weekday()` / `date.isLeapYear` / `date.daysInMonth`', 'Calendar boundary and weekday helpers.']
					]
				}
			},
			{
				id: 'strings-and-web-utils',
				heading: 'String & Web Utilities (`korent.str` & `korent.utils`)',
				paragraphs: [
					'Use `korent.str` for concise case transforms, splitting, joining, and replacement, and `korent.utils` for URL slugs, secure random tokens, email masking, and open-redirect validation.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Slugs, random tokens, email masking, and safe redirects',
						code: `const slug = try korent.utils.slugify(ctx.arena, "Hello, Korent 0.8!"); // "hello-korent-0-8"
const masked = try korent.utils.maskEmail(ctx.arena, "alice@example.com"); // "a***@example.com"
const token = try korent.utils.randomToken(ctx.io, ctx.arena, 32);
const hex_id = try korent.utils.randomHex(ctx.io, ctx.arena, 16);

const next_url = ctx.req.query().get("next") orelse "/dashboard";
const safe_next = if (korent.utils.isSafeRedirectUrl(next_url)) next_url else "/dashboard";

const joined = try korent.str.join(ctx.arena, ", ", &.{ "zig", "postgres", "redis" });
const upper = try korent.str.upper(ctx.arena, "korent");`
					}
				],
				table: {
					headers: ['Module', 'Exported Functions'],
					rows: [
						['`korent.str`', '`containsIgnoreCase`, `lower`, `upper`, `capitalize`, `replace`, `join`, `concat`, `split`, `repeat`, plus re-exports `slugify`, `truncate`, `maskEmail`.'],
						['`korent.utils`', '`slugify`, `truncate`, `maskEmail`, `randomHex(io, alloc, n)`, `randomToken(io, alloc, n)`, `isSafeRedirectUrl(target)`.']
					]
				}
			},
			{
				id: 'uuid-and-dict',
				heading: 'UUID (`korent.Uuid`) & Dynamic JSON (`korent.Dict`)',
				paragraphs: [
					'`korent.Uuid` is a 16-byte RFC 4122 UUID with JSON parsing/serialization and OpenAPI `format: uuid` metadata. `korent.Dict` (`ctx.dict()`) lets you build dynamic JSON objects when keys are determined at runtime.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Generate/parse UUIDs and build dynamic JSON objects',
						code: `const id = korent.Uuid.v4(ctx.io);
var id_buf: [36]u8 = undefined;
const id_str = id.toString(&id_buf);
const parsed = try korent.Uuid.parse(id_str);

var meta = ctx.dict();
try meta.set("request_id", id_str);
try meta.set("ok", true);
try ctx.ok(meta);`
					}
				]
			}
		]
	},
	{
		slug: 'observables',
		title: 'Observables & Events',
		group: 'Batteries Included',
		description:
			'Decouple route handlers from side effects with reactive event listeners (`korent.Listen`, `korent.Listeners`), automatic route emitters (`.emit(...)`), wildcard subscriptions, and typed JSON payloads.',
		sections: [
			{
				id: 'quick-start',
				heading: 'Route Emitters & Listeners',
				paragraphs: [
					'Observables let producers (routes, handlers, lifecycle hooks) broadcast domain events without knowing which consumers react to them. Attach `.emit("event_name")` or `.emitMany(&.{ ... })` to any route to automatically broadcast events whenever the route returns a successful response (`status < 400`).',
					'Register independent listeners in `Config.listeners` using `korent.Listeners(...)`. By default, `korent.Listen` executes asynchronously in a background thread with its own arena allocator so emails, webhooks, and analytics never block the HTTP response.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Emit user_registered automatically from a route and react with decoupled listeners',
						code: `const std = @import("std");
const korent = @import("korent");

const RegisterRes = struct {
    registered: bool,
    email: []const u8,
};

fn register(ctx: *korent.Context, body: korent.Body(RegisterInput)) !void {
    // Create user in DB...
    try ctx.created(RegisterRes{ .registered = true, .email = body.data.email.value });
}

// Listener 1: runs asynchronously in a background thread
fn sendWelcomeEmail(event: korent.Event) anyerror!void {
    const data = try event.json(RegisterRes);
    std.log.info("Sending welcome email to {s}", .{data.email});
}

// Listener 2: runs asynchronously and independently
fn assignDefaultRole(event: korent.Event) anyerror!void {
    const data = try event.json(RegisterRes);
    if (event.app) |app| {
        // Access app.db, app.redis, app.cache, app.jobs, or app.state(T)
        _ = app;
    }
    std.log.info("Assigning default role for {s}", .{data.email});
}

pub fn main() !void {
    try korent.Korent(.{
        .routes = korent.Routes(.{
            korent.Post("/register", register).emit("user_registered"),
        }),
        .listeners = korent.Listeners(.{
            korent.Listen("user_registered", sendWelcomeEmail),
            korent.Listen("user_registered", assignDefaultRole),
        }),
    });
}`
					}
				],
				callouts: [
					{
						kind: 'info',
						title: 'Failed Responses Never Emit',
						body: 'Route emitters (`.emit`, `.send`, `.emitMany`) only fire when the handler returns without error and `res.status < 400`. Validation failures (`422`), auth rejections (`401`/`403`), and conflicts (`409`) never trigger downstream listeners.'
					}
				]
			},
			{
				id: 'manual-emit-and-wildcards',
				heading: 'Manual Emit, Sync Listeners & Wildcards',
				paragraphs: [
					'For conditional events or custom payloads that differ from the HTTP response body, emit directly from any handler via `ctx.emit(name, payload)` or `ctx.emitJson(name, value)`, or from lifecycle hooks via `app.emitJson(name, value)`.',
					'Use `korent.ListenSync` when a listener must complete inline before the response is sent (sync listeners also receive `event.ctx`). Pattern wildcards support global `"*"` and prefix matching like `"user.*"` or `"order.*"`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Emit typed JSON events manually and subscribe with wildcards',
						code: `fn payOrder(ctx: *korent.Context, id: korent.Uuid) !void {
    // Process payment...
    try ctx.emitJson("order.paid", .{
        .order_id = id,
        .amount_cents = 4900,
    });
    try ctx.ok(.{ .paid = true });
}

fn auditOrderEvents(event: korent.Event) anyerror!void {
    std.log.info("[audit] {s}: {s}", .{ event.name, event.payload });
}

// Register in Config.listeners:
// korent.ListenSync("order.*", auditOrderEvents)
// korent.ListenMany(&.{ "order.paid", "order.refunded" }, syncLedger)`
					}
				],
				table: {
					headers: ['API', 'Behavior'],
					rows: [
						['`route.emit("event")` / `route.send("event")`', 'Auto-emits `"event"` with `res.body` as payload whenever the route succeeds (`status < 400`).'],
						['`route.emitMany(&.{ "a", "b" })`', 'Auto-emits multiple events on successful route completion.'],
						['`ctx.emit(name, payload)` / `ctx.emitJson(name, val)`', 'Emits an event manually from inside any route handler.'],
						['`app.emit(name, payload)` / `app.emitJson(name, val)`', 'Emits an event from lifecycle hooks or background services.'],
						['`korent.Listen(pattern, fn)`', 'Subscribes an async listener (runs in a background thread with isolated arena & error handling).'],
						['`korent.ListenSync(pattern, fn)`', 'Subscribes a synchronous inline listener (receives `event.ctx` when emitted from a request).'],
						['`korent.ListenMany(patterns, fn)` / `ListenManySync`', 'Subscribes one handler to multiple event names or wildcard patterns (`"*"`, `"prefix.*"`).']
					]
				}
			}
		]
	}
];

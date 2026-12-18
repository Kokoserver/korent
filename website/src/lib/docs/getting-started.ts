import type { DocPage } from './types';

export const gettingStartedDocs: DocPage[] = [
	{
		slug: 'quickstart',
		title: 'First Steps',
		group: 'Getting Started',
		description:
			'Install Korent in a Zig 0.17.0 project, run your first API, inspect automatic OpenAPI docs at `/docs`, and understand every line step by step.',
		sections: [
			{
				id: 'requirements',
				heading: 'Installation',
				paragraphs: [
					'Korent targets **Zig 0.17.x** on `main` (with **Zig 0.16.0** preserved on the `zig-0.16.0` branch / `v0.10.0`). You add it to any Zig project using `zig fetch`. There is no CMake, no external C runtime, and no separate code generation step required to compile your server.'
				],
				table: {
					headers: ['Zig', 'Korent', 'Branch', 'Status'],
					rows: [
						['`0.17.x`', 'Unpublished', '`main`', 'Development'],
						['`0.17.x`', `\`v${__KORENT_VERSION__}\``, 'Release tag', '**Latest**'],
						['`0.16.0`', '`v0.10.0`', '`zig-0.16.0`', 'Legacy']
					]
				},
				code: [
					{
						lang: 'bash',
						title: 'Install the korent CLI (optional)',
						code: `# macOS / Linux
curl -fsSL https://kokoserver.github.io/korent/install.sh | sh

# Windows (PowerShell)
irm https://kokoserver.github.io/korent/install.ps1 | iex

# Scaffold a new project
korent new my-api`
					},
					{
						lang: 'bash',
						title: 'Update or uninstall the korent CLI',
						code: `# Update to the latest CLI release (or a specific tag)
korent update
korent update v${__KORENT_VERSION__}

# Uninstall on macOS / Linux
curl -fsSL https://kokoserver.github.io/korent/uninstall.sh | sh

# Uninstall on Windows (PowerShell)
irm https://kokoserver.github.io/korent/uninstall.ps1 | iex`
					},
					{
						lang: 'bash',
						title: 'Or add Korent to an existing Zig project',
						code: `mkdir my-api && cd my-api
zig init
# Zig 0.17.x (latest)
zig fetch --save "git+https://github.com/Kokoserver/korent#v${__KORENT_VERSION__}"
# Zig 0.16.0
# zig fetch --save "git+https://github.com/Kokoserver/korent#v0.10.0"`
					},
					{
						lang: 'zig',
						title: 'build.zig',
						code: `const korent_dep = b.dependency("korent", .{
    .target = target,
    .optimize = optimize,
});

exe.root_module.addImport("korent", korent_dep.module("korent"));`
					}
				],
				callouts: [
					{
						kind: 'tip',
						title: 'Scaffold a ready-to-run project',
						body: 'If you have the `korent` CLI installed, run `korent new my-service` for a modular domain layout (`src/configs/`, `src/urls.zig`, `src/apps/<domain>/`) or `korent new my-service --simple` for a single-file starter.'
					}
				]
			},
			{
				id: 'first-api',
				heading: 'Create Your First API',
				paragraphs: [
					'The simplest Korent application fits in a single `src/main.zig` file. You declare your routes and configuration inside `korent.Korent(.{ ... })` and call `app.run(init)`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'src/main.zig',
						code: `const std = @import("std");
const korent = @import("korent");

const Greeting = struct {
    message: []const u8,
};

fn hello(_: *korent.Context) !Greeting {
    return .{ .message = "Hello from Korent!" };
}

pub fn main(init: std.process.Init) !void {
    var app = korent.Korent(.{
        .port = 8080,
        .debug = true,
        .docs = korent.Docs(.{
            .title = "My API",
            .version = "0.1.0",
        }),
        .routes = korent.Routes(.{
            korent.Get("/", hello),
        }),
    });
    defer app.deinit();

    try app.run(init);
}`
					}
				]
			},
			{
				id: 'run-it',
				heading: 'Run the Server',
				paragraphs: [
					'Start the server with `zig build run`. By default, `app.run(init)` dispatches the `serve` subcommand and binds to `127.0.0.1:8080`.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Start the server and test with curl',
						code: `zig build run
# In another terminal:
curl http://127.0.0.1:8080/`
					},
					{
						lang: 'json',
						title: 'Response (200 OK)',
						code: `{
  "message": "Hello from Korent!"
}`
					}
				]
			},
			{
				id: 'interactive-docs',
				heading: 'Check the Interactive API Docs',
				paragraphs: [
					'Because you enabled `.docs = korent.Docs(.{ ... })`, Korent walks your route tree at compile time and serves two endpoints automatically:'
				],
				bullets: [
					'**Interactive Scalar UI** at `http://127.0.0.1:8080/docs`: browse every route, inspect request/response JSON schemas, and click **Test Request** directly in your browser.',
					'**OpenAPI 3.1 Schema** at `http://127.0.0.1:8080/openapi.json`: machine-readable spec generated directly from your Zig types and extractors.'
				],
				callouts: [
					{
						kind: 'info',
						title: 'Zero manual annotations',
						body: 'When you add path parameters, `QueryParams(T)`, `Body(T)`, `AuthUser`, or typed return structs like `!Greeting`, Korent automatically reflects them in `/openapi.json` and `/docs`, with no doc-comment macros needed.'
					}
				]
			},
			{
				id: 'step-by-step',
				heading: 'Step-by-Step Walkthrough',
				paragraphs: [
					'Let us break down what each part of `src/main.zig` does:'
				],
				steps: [
					{
						title: 'Import `std` and `korent`',
						detail:
							'Korent exposes all builders, extractors, ORM helpers, and subsystems from a single `@import("korent")` module.'
					},
					{
						title: 'Define a typed response struct (`Greeting`)',
						detail:
							'Returning `!Greeting` tells Korent both how to serialize the HTTP 200 JSON body at runtime and what JSON schema to emit in OpenAPI and `gen:ts`.'
					},
					{
						title: 'Write a handler receiving `*korent.Context`',
						detail:
							'Every handler takes `*korent.Context` as its first parameter. It owns a per-request memory arena (`ctx.arena`) that is freed automatically when the response finishes.'
					},
					{
						title: 'Configure the app with `korent.Korent(.{ ... })`',
						detail:
							'Every subsystem (`db`, `redis`, `auth`, `storage`, `cache`, `cors`, `csrf`, `docs`, `templates`) is opt-in. Unconfigured subsystems add zero runtime overhead.'
					},
					{
						title: 'Dispatch via `app.run(init)`',
						detail:
							'Zig 0.17.0 passes `init: std.process.Init` to `main`. `app.run(init)` parses built-in CLI commands (`serve`, `migrate`, `worker`, `routes`, `gen:ts`, `gen:valibot`).'
					}
				],
				callouts: [
					{
						kind: 'check',
						title: 'Recap',
						body: 'You installed Korent, created a typed JSON endpoint, started the server, and got live interactive OpenAPI 3.1 docs at `/docs`. Next, read [Core Concepts](/docs/core-concepts) for a 5-minute mental model, or jump into [Configuration, Env & Lifecycle](/docs/configuration).'
					}
				]
			}
		]
	},
	{
		slug: 'core-concepts',
		title: 'Core Concepts',
		group: 'Getting Started',
		description:
			'A plain-English 5-minute overview of how Korent handles per-request memory (`ctx.arena`), shared resources (`AppState`), the request lifecycle, and end-to-end testing.',
		sections: [
			{
				id: 'request-lifecycle',
				heading: 'How a Request Flows Through Korent',
				paragraphs: [
					'Every incoming HTTP request moves through a predictable pipeline before and after your handler runs. You only pay for the features you turn on in `korent.Korent(.{ ... })`.'
				],
				steps: [
					{
						title: 'Security, CORS, CSRF & Rate Limiting',
						detail:
							'Korent attaches `X-Request-ID`, enforces CORS and CSRF rules when configured, and checks rate limits before parsing the body.'
					},
					{
						title: 'Typed Extractors & Validation',
						detail:
							'Handler parameters like `id: korent.Uuid`, `query: korent.QueryParams(T)`, `body: korent.Body(T)`, and `user: korent.RequireRole("admin")` are parsed and validated automatically. Bad input returns `400`, `401`, `403`, or `422` before your handler runs.'
					},
					{
						title: 'Your Handler Runs',
						detail:
							'Your function reads from `ctx.db`, `ctx.cache`, `ctx.jobs`, or `ctx.storage`, then returns a struct or calls `ctx.ok(...)` / `ctx.created(...)` / `ctx.render(...)`.'
					},
					{
						title: 'Compression & Observables',
						detail:
							'If enabled, Korent compresses text/JSON/HTML responses with `zstd`, `gzip`, or `deflate` and emits any route events declared with `.emit("...")` when the status is below `400`.'
					}
				]
			},
			{
				id: 'per-request-memory',
				heading: 'Per-Request Memory (`ctx.arena`)',
				paragraphs: [
					'Zig does not have a garbage collector, so normally you have to `defer allocator.free(...)` every string or slice you allocate. Inside a Korent handler, `ctx.arena` is a per-request arena allocator that Korent resets automatically as soon as the response is sent.',
					'Use `ctx.arena` for anything that only needs to live for the current HTTP request (formatted strings, queried database rows, parsed JSON, or rendered HTML). Use `app.allocator` (or `AppState`) only for long-lived data that outlives a single request.'
				],
				callouts: [
					{
						kind: 'tip',
						title: 'No manual cleanup for request data',
						body: 'Allocating with `ctx.arena` inside a handler will not leak memory. The entire request arena is reclaimed in one fast reset after the response finishes.'
					}
				]
			},
			{
				id: 'shared-resources',
				heading: 'Shared Resources (`AppState` & `Context`)',
				paragraphs: [
					'Connections that should stay open across requests (PostgreSQL, SQLite, MySQL, Redis, S3 storage, caches, and templates) are opened once at startup and attached to `Context` for every handler.'
				],
				table: {
					headers: ['Field on `ctx`', 'What It Gives You'],
					rows: [
						['`ctx.arena`', 'Per-request arena allocator (automatically freed after response).'],
						['`ctx.db`', 'Unified `korent.Db` handle for PostgreSQL, SQLite3, or MySQL.'],
						['`ctx.cache`', 'Configured in-memory or Redis TTL cache (`get`, `set`, `getOrSet`).'],
						['`ctx.jobs`', 'Background job queue (`enqueue`, `enqueueIn`, `replayDeadLetters`).'],
						['`ctx.storage`', 'Local disk or S3-compatible object storage (`put`, `get`, `presign`).'],
						['`ctx.io`', 'Zig 0.17 `std.Io` handle for UUIDs, clocks, HTTP client, and files.']
					]
				}
			},
			{
				id: 'end-to-end-example',
				heading: 'Putting It All Together (Model + Route + Test)',
				paragraphs: [
					'Here is a complete vertical slice: one model, one validated `POST` route, and an in-memory test that runs in milliseconds without starting a TCP server or Docker container.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Complete vertical slice with SQLite and TestClient',
						code: `const std = @import("std");
const korent = @import("korent");
const m = korent.models;
const v = korent.validation;

const Task = struct {
    pub const table_name = "tasks";

    id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
    title: m.CharField(.{ .min_len = 3, .max_len = 120 }),
    done: m.BoolField(.{ .default = false }),
};

const CreateTask = struct {
    title: v.StringField(.{ .min_len = 3, .max_len = 120 }),
};

fn createTask(ctx: *korent.Context, body: korent.Body(CreateTask)) !void {
    const task = try korent.Model(Task).create(ctx.db.?, ctx.arena, .{
        .title = body.data.title.value,
    });
    try ctx.created(task);
}

test "POST /tasks validates input and saves to in-memory SQLite" {
    const routes = korent.Routes(.{
        korent.Post("/tasks", createTask),
    });

    var client = korent.TestClient.init(std.testing.allocator, .{
        .io = std.testing.io,
        .db = korent.Sqlite(":memory:"),
        .migrations = korent.Migrations(.{
            korent.autoMigration(1, "init_tasks", .{Task}),
        }),
    });
    defer client.deinit();

    const res = try client.request(routes, .POST, "/tasks", .{
        .json_body = .{ .title = "Ship v1.0" },
    });
    defer res.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(u16, 201), res.status);
}`
					}
				]
			}
		]
	},
	{
		slug: 'configuration',
		title: 'Configuration, Env & Lifecycle',
		group: 'Getting Started',
		description:
			'Configure Korent declaratively with `Config`, layer `.env` files, use `postgres://` and `redis://` URLs, share dependencies via `AppState`, and run built-in CLI commands.',
		sections: [
			{
				id: 'env-and-urls',
				heading: 'Environment Files & Connection URLs',
				paragraphs: [
					'Use `korent.Env.load(init, ".env")` for a single file or `korent.Env.loadFiles(init, &.{ "../../.env", ".env" })` in a monorepo. Later files override earlier ones, and real OS environment variables **always take precedence** over `.env` files.',
					'Both `korent.Database(.{ .url = ... })` and `korent.Redis(.{ .url = ... })` parse standard `postgres://`, `postgresql://`, and `redis://` connection URLs (including DNS hostnames and logical Redis DB index `/1`). Redis automatically reconnects once on dropped/idle TCP connections; `rediss://` TLS URLs are explicitly rejected (`error.RedisTlsNotSupported`) rather than silently downgraded to plaintext.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Layered .env and URL-based config',
						code: `var env = try korent.Env.loadFiles(init, &.{ "../../.env", ".env" });
defer env.deinit();

const app_origin = env.get("APP_ORIGIN", "http://localhost:5173");

var app = korent.Korent(.{
    .port = env.getInt(u16, "PORT", 8080),
    .bind_all = env.getBool("BIND_ALL", false),
    .debug = env.getBool("DEBUG", true),
    .db = korent.Database(.{
        .url = env.getAny(&.{ "DATABASE_URL", "POSTGRES_URL" }, ""),
        .pool_size = env.getInt(u16, "DB_POOL_SIZE", 10),
    }),
    .redis = korent.Redis(.{
        .url = env.get("REDIS_URL", ""),
    }),
    .cors = korent.Cors(.{
        .allow_origins = &.{app_origin},
        .allow_credentials = true,
    }),
    .csrf = korent.Csrf(.{
        .exempt_prefixes = &.{"/api/v1/webhooks/"},
    }),
    .docs = korent.Docs(.{ .title = "My API", .version = "1.0.0" }),
    .routes = korent.Routes(.{ ... }),
});`
					}
				],
				table: {
					headers: ['Env Helper', 'Return Type', 'Behavior'],
					rows: [
						['`env.get(key, default)`', '`[]const u8`', 'Returns OS env var, `.env` value, or `default`.'],
						['`env.getAny(keys, default)`', '`[]const u8`', 'Checks multiple keys in order (e.g. `DATABASE_URL`, `POSTGRES_URL`).'],
						['`env.getInt(T, key, default)`', '`T`', 'Parses integer type `T` (e.g. `u16`, `u64`); falls back to `default`.'],
						['`env.getAnyInt(T, keys, default)`', '`T`', 'Checks multiple keys and parses integer `T`.'],
						['`env.getBool(key, default)`', '`bool`', 'Accepts `true`/`1`/`yes`/`on` and `false`/`0`/`no`/`off`.']
					]
				}
			},
			{
				id: 'config-reference',
				heading: 'Root Config Reference',
				paragraphs: [
					'All top-level application settings live on `korent.Config`. Every optional subsystem defaults to `null`.'
				],
				table: {
					headers: ['Field', 'Default', 'Purpose'],
					rows: [
						['`port`', '`8080`', 'TCP port for `serve`.'],
						['`bind_all`', '`false`', 'Bind `0.0.0.0` instead of `127.0.0.1` (set `true` in containers).'],
						['`debug`', '`false`', 'Enables verbose dev error pages and relaxes `Secure` auth cookies on localhost.'],
						['`max_body_size`', '`null`', 'Maximum HTTP request body size in bytes (`null` uses `http.zig` default).'],
						['`request_timeout_seconds`', '`null`', 'Request read timeout in seconds (`null` uses `http.zig` default).'],
						['`keepalive_timeout_seconds`', '`null`', 'HTTP keep-alive idle timeout in seconds (`null` uses `http.zig` default).'],
						['`worker_threads` / `io_workers`', '`null`', 'Request handler thread pool size and I/O worker count (`null` uses `http.zig` defaults).'],
						['`docs`', '`null`', 'Enables `/docs` Scalar UI and `/openapi.json` via `korent.Docs(.{ ... })`.'],
						['`auth`', '`null`', 'HS256 JWT + HttpOnly cookie config via `korent.Auth(.{ ... })`.'],
						['`db`', '`null`', 'PostgreSQL pool via `korent.Database(.{ ... })`.'],
						['`redis`', '`null`', 'Redis client via `korent.Redis(.{ ... })`.'],
						['`cache`', '`null`', '`korent.MemoryCache(.{})`, `korent.RedisCache()`, or `korent.RedisCacheWith(...)`.'],
						['`storage`', '`null`', '`korent.LocalStorage(.{ ... })` or `korent.S3(.{ ... })`.'],
						['`cors` / `csrf` / `rate_limit`', '`null`', 'Built-in HTTP security and rate limiting middleware.'],
						['`templates`', '`null`', 'Kora HTML template engine via `korent.Templates(.{ ... })`.'],
						['`metrics_path`', '`null`', 'Prometheus metrics endpoint path (e.g. `"/metrics"`).'],
						['`not_found_handler` / `error_handler`', '`null`', 'Custom 404 and uncaught 500 response handlers.'],
						['`auto_connect`', '`true`', 'Automatically connects configured subsystems before `after_startup`.']
					]
				}
			},
			{
				id: 'lifecycle',
				heading: 'Lifecycle Hooks & Shared AppState',
				paragraphs: [
					'Korent supports ordered lifecycle hooks that receive `*korent.AppState`. Use them to initialize mailers, SDK clients, ML models, or fetch database secrets from a vault before the server opens its port.',
					'Attach shared pointers with `app.setState(T, ptr)` during startup and read them inside any request handler with `ctx.appState(T)`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'beforeStartup, afterStartup, beforeShutdown and ctx.appState',
						code: `const Services = struct {
    mailer: Mailer,
};
var services: Services = undefined;

// 1. Runs BEFORE Korent connects subsystems. Great for fetching secrets.
fn connectInfra(app: *korent.AppState) !void {
    const db_url = try fetchVaultSecret(app.allocator, "DATABASE_URL");
    _ = try app.connectDbWith(.{ .url = db_url });
}

// 2. Runs AFTER subsystems connect and BEFORE the HTTP listener binds.
fn initServices(app: *korent.AppState) !void {
    services = .{ .mailer = try Mailer.init(app.allocator) };
    app.setState(Services, &services);
}

// 3. Runs in REVERSE order on shutdown, BEFORE Korent closes DB/Redis pools.
fn closeServices(app: *korent.AppState) !void {
    if (app.state(Services)) |s| s.mailer.deinit();
}

// Inside any route handler:
fn sendInvite(ctx: *korent.Context) !void {
    const svc = ctx.appState(Services) orelse return ctx.err(500, "Services not initialized");
    try svc.mailer.sendWelcome("alex@example.com");
    try ctx.ok(.{ .sent = true });
}

// Register on app (chainable) or directly in Config:
var app = korent.Korent(.{
    .auto_connect = false, // Optional: manage DB/Redis connections manually
    .routes = korent.Routes(.{ korent.Post("/invite", sendInvite) }),
});
_ = app.beforeStartup(&.{connectInfra})
    .afterStartup(&.{initServices})
    .beforeShutdown(&.{closeServices});`
					}
				],
				details: [
					{
						summary: 'Technical Details: Manual Connection Helpers on AppState',
						body: 'When `.auto_connect = false`, call `app.connectDb()`, `app.connectDbWith(cfg)`, `app.setDb(db)`, `app.connectRedis()`, `app.connectCache()`, `app.connectCacheRedisWith(cfg)`, or `app.connectStorage()` inside your `before_startup` hook. Shutdown hooks execute in LIFO (reverse) order even if startup fails partway through.'
					}
				]
			},
			{
				id: 'cli-commands',
				heading: 'Built-in CLI Commands',
				paragraphs: [
					'Every compiled Korent binary is a single multi-purpose executable. Pass subcommands after `--` with `zig build run -- <cmd>` or directly to your release binary.'
				],
				table: {
					headers: ['Command', 'Description'],
					rows: [
						['`serve` (default)', 'Starts the HTTP server and lifecycle hooks.'],
						['`routes`', 'Prints the full mounted route table (method, path, name, tags).'],
						['`migrate`', 'Applies all pending SQL migrations in `Config.migrations`.'],
						['`migrate:rollback`', 'Rolls back the most recently applied migration.'],
						['`worker`', 'Starts the Redis background job worker loop.'],
						['`gen:ts [out.ts]`', 'Generates a typed TypeScript API client from your Zig routes.'],
						['`gen:valibot [out.ts]`', 'Generates Valibot v1 runtime schemas from your Zig validation structs.'],
						['`korent dev --ts api.ts --valibot v.ts`', 'Watches Zig files, restarts server, and re-syncs frontend types.'],
						['`korent new <name> [--simple]`', 'Scaffolds a new Korent project.']
					]
				}
			}
		]
	}
];

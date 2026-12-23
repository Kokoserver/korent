import type { DocPage } from './types';

export const gettingStartedDocs: DocPage[] = [
	{
		slug: 'quickstart',
		title: 'Quickstart',
		group: 'Getting Started',
		description:
			'Create a project with Zig 0.17.0, run a local JSON API, and open its generated OpenAPI documentation.',
		sections: [
			{
				id: 'requirements',
				heading: 'Install the Korent CLI',
				paragraphs: [
					'Install **Zig 0.17.0** and confirm it with `zig version`. Prebuilt Korent CLI binaries are available for x86-64 Linux, x86-64 Windows, and Apple silicon macOS. [Download a release](https://github.com/Kokoserver/korent/releases).'
				],
				table: {
					headers: ['Zig', 'Korent'],
					rows: [
						['`0.17.0`', 'Current release line'],
						['`0.16.0`', '`v0.10.0` (legacy)']
					]
				},
				code: [
					{
						lang: 'bash',
						title: 'Linux and macOS',
						code: `curl -fsSL https://kokoserver.github.io/korent/install.sh | sh
korent version`
					},
					{
						lang: 'powershell',
						title: 'Windows PowerShell',
						code: `irm https://kokoserver.github.io/korent/install.ps1 | iex
korent version`
					},
					{
						lang: 'bash',
						title: 'Build from source',
						code: `git clone https://github.com/Kokoserver/korent.git
cd korent
zig build cli`
					}
				]
			},
			{
				id: 'scaffold',
				heading: 'Create and run a project',
				paragraphs: [
					'The simple starter runs without a database or Redis. Run `korent install` inside the generated project to add the framework dependency, then start the server.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Scaffold and start the API',
						code: `korent new my-api --simple
cd my-api
korent install
zig build run -- serve`
					}
				],
				bullets: [
					'Open [http://127.0.0.1:8080/](http://127.0.0.1:8080/) for the JSON response.',
					'Open [the API reference](http://127.0.0.1:8080/docs) or [the OpenAPI document](http://127.0.0.1:8080/openapi.json).',
					'Use `korent dev` for automatic rebuilds and restarts during development.'
				]
			},
			{
				id: 'existing-project',
				heading: 'Add Korent to an existing Zig project',
				paragraphs: [
					'Run `zig fetch` from a project with a `build.zig.zon`. Choose a published Korent tag compatible with your Zig version. Add the module after creating your executable, using the same `target` and `optimize` options.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Fetch the dependency',
						code: `zig fetch --save "git+https://github.com/Kokoserver/korent#v${__KORENT_VERSION__}"`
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

fn hello() !Greeting {
    return .{ .message = "Hello from Korent!" };
}

pub fn main(init: std.process.Init) !void {
    var app = korent.Korent(.{
        .port = 8080,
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
					'If your build defines a `run` step, start the server with `zig build run`. Otherwise, run `zig build` and start the executable in `zig-out/bin/`. This example listens on `127.0.0.1:8080`.'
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
						title: 'Declare the inputs your handler needs',
						detail:
							'This handler takes no inputs. Add `*korent.Context` when you need request or response helpers, or declare typed extractors such as `korent.Body(T)` for validated request data.'
					},
					{
						title: 'Configure the app with `korent.Korent(.{ ... })`',
						detail:
							'Configure the subsystems your app uses. This example enables OpenAPI documentation and registers one route.'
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
						title: 'Next steps',
						body: 'Read [Core Concepts](/docs/core-concepts) for request handling and memory ownership. To start with PostgreSQL, follow the [modular starter guide](https://github.com/Kokoserver/korent/blob/main/docs/project-structure.md). See the [CLI reference](https://github.com/Kokoserver/korent/blob/main/docs/cli.md) for commands and uninstall instructions.'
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
			'How Korent handles requests, owns memory, shares resources, and tests routes.',
		sections: [
			{
				id: 'design-influences',
				heading: 'Design influences',
				paragraphs: [
					'Korent draws significant inspiration from Ravyn, a Python web framework. That influence is especially visible in declarative routing, composable route groups, and modular application structure. [Ravyn documentation](https://www.ravyn.dev/)'
				]
			},
			{
				id: 'request-lifecycle',
				heading: 'How a Request Flows Through Korent',
				paragraphs: [
					'Korent runs middleware and validates handler inputs before calling a matched route. It then serializes the result or sends the response the handler wrote.'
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
							'A route with `.emit("...")` publishes its response body when the status is below `400`. The server then applies response compression if configured.'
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
						body: 'Korent reclaims the request arena after the response. If a string must outlive the handler, copy it into memory owned by the work that uses it. For example, use `try app.allocator.dupe(u8, input.name)` and free the copy when that work finishes.'
					}
				]
			},
			{
				id: 'shared-resources',
				heading: 'Shared Resources (`AppState` & `Context`)',
				paragraphs: [
					'Korent initializes configured services at startup and exposes the relevant handles through `Context`. Application-defined state is available through `ctx.appState(T)`.'
				],
				table: {
					headers: ['Field on `ctx`', 'What It Gives You'],
					rows: [
						['`ctx.arena`', 'Per-request arena allocator (automatically freed after response).'],
						['`ctx.db`', 'Optional request-scoped database handle for PostgreSQL, SQLite, or MySQL.'],
						['`ctx.cache`', 'Configured in-memory or Redis TTL cache (`get`, `set`, `getOrSet`).'],
						['`ctx.jobs`', 'Background job queue (`enqueue`, `enqueueIn`, `replayDeadLetters`).'],
						['`ctx.storage`', 'Local disk or S3-compatible object storage (`put`, `get`, `presign`).'],
						['`ctx.io`', 'Zig 0.17 `std.Io` handle for UUIDs, clocks, HTTP client, and files.']
					]
				}
			},
			{
				id: 'end-to-end-example',
				heading: 'Test a route with in-memory SQLite',
				paragraphs: [
					'This example creates a SQLite schema, sends a validated `POST` request through `TestClient`, and verifies the created response.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Model, handler, and test',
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
    const input = body.unwrap();
    const task = try korent.Model(Task).create(ctx.db, .{
        .title = input.title,
    });
    try ctx.created(task);
}

test "POST /tasks validates input and saves to in-memory SQLite" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const db = try korent.db.connect(io, allocator, korent.Sqlite(":memory:"));
    defer db.deinit();
    try korent.migrate.runUp(db, allocator, korent.Migrations(.{
        korent.autoMigration(1, "init_tasks", .{Task}),
    }));

    const routes = korent.Routes(.{
        korent.Post("/tasks", createTask),
    });
    var client = korent.TestClient.init(allocator, .{ .io = io, .db = db });
    const payload = try std.json.Stringify.valueAlloc(allocator, .{ .title = "Write release notes" }, .{});
    defer allocator.free(payload);
    const res = try client.request(routes, .POST, "/tasks", .{
        .body = payload,
        .headers = &.{.{ "content-type", "application/json" }},
    });
    defer res.deinit(allocator);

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
					'Applications that call `app.run(init)` accept subcommands. Pass a subcommand to your application executable or after `--` with `zig build run -- <cmd>`.'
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
						['`gen:valibot [out.ts]`', 'Generates Valibot v1 runtime schemas from your Zig validation structs.']
					]
				}
			},
			{
				id: 'project-cli',
				heading: 'Standalone project CLI',
				paragraphs: [
					'Use `korent new` to scaffold a project and `korent install` to fetch its dependency. Use `korent dev` from the app directory to rebuild when Zig sources or root build files change. A change confined to `.env` restarts the app using the existing executable.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Watch and regenerate frontend code',
						code: `korent dev --ts frontend/src/lib/api.ts --valibot frontend/src/lib/schemas.ts`
					}
				]
			}
		]
	}
];

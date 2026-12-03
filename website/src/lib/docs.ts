export interface CodeExample {
	lang: string;
	title?: string;
	code: string;
}

export interface DocSection {
	id: string;
	heading: string;
	paragraphs?: string[];
	bullets?: string[];
	code?: CodeExample[];
	note?: string;
}

export interface DocPage {
	slug: string;
	title: string;
	group: 'Getting Started' | 'Core' | 'Batteries' | 'Operations';
	description: string;
	sections: DocSection[];
}

export const docs: DocPage[] = [
	{
		slug: 'quickstart',
		title: 'Quickstart',
		group: 'Getting Started',
		description: 'Install Korent in a Zig 0.16.0 project and launch your first typed HTTP API with auto OpenAPI docs.',
		sections: [
			{
				id: 'install',
				heading: 'Installation',
				paragraphs: [
					'Korent targets Zig 0.16.0 and installs as a standard Zig package via zig fetch. No CMake, no external C toolchains, and no codegen step required.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Create project & add Korent',
						code: `mkdir my-api && cd my-api
zig init
zig fetch --save "git+https://github.com/Kokoserver/korent#v0.3.0"`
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
				id: 'hello-world',
				heading: 'Your First API',
				paragraphs: [
					'Declare your entire app inside korent.Korent(.{ ... }). Every route handler gets a hidden per-request arena via *korent.Context, automatic JSON serialization, and live OpenAPI 3.1 docs.'
				],
				code: [
					{
						lang: 'zig',
						title: 'src/main.zig',
						code: `const std = @import("std");
const korent = @import("korent");

fn hello(ctx: *korent.Context) !void {
    try ctx.ok(.{ .message = "Hello from Korent!" });
}

pub fn main(init: std.process.Init) !void {
    var env = try korent.Env.load(init, ".env");
    defer env.deinit();

    var app = korent.Korent(.{
        .port = env.getInt(u16, "PORT", 8080),
        .cors = korent.Cors(.{}),
        .docs = korent.Docs(.{ .title = "My API", .version = "0.1.0" }),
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
				id: 'cli-commands',
				heading: 'Built-in CLI Modes',
				paragraphs: [
					'One compiled binary runs your HTTP server, database migrations, background Redis worker, route inspection, and project scaffolder.'
				],
				code: [
					{
						lang: 'bash',
						title: 'CLI subcommands',
						code: `zig build run -- serve             # Start HTTP server (default)
zig build run -- routes            # Print all mounted routes
zig build run -- migrate           # Apply pending SQL migrations
zig build run -- migrate:rollback  # Roll back latest migration
zig build run -- worker            # Start Redis background job worker
zig build run -- new my-service    # Scaffold a new Korent project`
					}
				],
				note: 'Once running, open http://127.0.0.1:8080/docs for interactive Scalar API documentation, /health for liveness, and /ready for dependency readiness.'
			}
		]
	},
	{
		slug: 'routing',
		title: 'Routing, Extractors & Middleware',
		group: 'Core',
		description: 'Comptime route builders, typed parameter extractors, FastAPI-style status constants, cookies, and custom middleware.',
		sections: [
			{
				id: 'routes',
				heading: 'Route Builders & Grouping',
				paragraphs: [
					'Mount HTTP handlers with Get, Post, Put, Patch, and Delete. Group related endpoints under a shared prefix using Include, serve files with Static, and upgrade connections with Ws. Routes(.{ ... }) converts a tuple into the route slice expected by the app and is convenient for both top-level configurations and reusable modules.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Compose a route tree',
						code: `.routes = korent.Routes(.{
    korent.Get("/", welcome),
    korent.Include("/api/v1/users", korent.Routes(.{
        korent.Get("", listUsers),
        korent.Post("", createUser),
        korent.Get("/:user_id", getUser),
        korent.Patch("/:user_id", updateUser),
        korent.Delete("/:user_id", deleteUser),
    })),
    korent.Static("/static", "./public"),
    korent.Ws("/ws/:room", onChatMessage),
}),`
					},
					{
						lang: 'zig',
						title: 'Export routes from a local module',
						code: `// src/routes/posts.zig
const korent = @import("korent");
const handlers = @import("../handlers/posts.zig");

pub const routes = korent.Routes(.{
    korent.Get("", handlers.list),
    korent.Post("", handlers.create),
    korent.Get("/:post_id", handlers.get),
});

// src/main.zig
const posts = @import("routes/posts.zig");

.routes = korent.Routes(.{
    korent.Include("/posts", posts.routes),
}),`
					}
				],
				note: '@import is resolved by Zig at compile time from source modules or configured package imports; it does not fetch executable route code from an HTTP URL.'
			},
			{
				id: 'extractors',
				heading: 'Comptime Extractors',
				paragraphs: [
					'Declare what your handler needs directly in its parameter list. Korent inspects @typeInfo at comptime to parse, validate, and document every parameter with zero runtime reflection overhead.'
				],
				bullets: [
					'*korent.Context — response helpers, per-request arena, cookies, DB, Redis, Storage, Jobs, and WebSocket Hub.',
					'Typed path params — u64, i64, bool, []const u8, or korent.Uuid matched positionally against :param segments (automatic 400 on bad format).',
					'korent.Body(T) — JSON payload parser + recursive validator (400 on invalid JSON, 422 with dotted error paths).',
					'korent.QueryParams(T) — typed URL query string with defaults and ?T optionals, automatically documented in OpenAPI.',
					'korent.AuthUser, korent.RequireRole("admin"), and korent.RequirePermission("posts:write") — HS256 guards using a Bearer token or configured auth cookie (401/403).'
				],
				code: [
					{
						lang: 'zig',
						title: 'Typed query params & path params',
						code: `const SearchQuery = struct {
    page: usize = 1,
    per_page: usize = 20,
    q: ?[]const u8 = null,
};

fn searchPosts(ctx: *korent.Context, query: korent.QueryParams(SearchQuery)) !void {
    try ctx.ok(.{
        .page = query.data.page,
        .per_page = query.data.per_page,
        .q = query.data.q,
    });
}`
					}
				]
			},
			{
				id: 'status-cookies',
				heading: 'Status Constants, Errors & Cookies',
				paragraphs: [
					'korent.status exports the full FastAPI/IANA HTTP and WebSocket status table. Context error helpers accept an optional message—pass null to use the standard HTTP reason phrase automatically.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Error helpers & secure cookies',
						code: `const s = korent.status;

fn updatePrefs(ctx: *korent.Context) !void {
    const sid = ctx.cookie("session_id") orelse return ctx.unauthorized(null);
    if (sid.len == 0) return ctx.err(s.HTTP_400_BAD_REQUEST, "Empty session");

    try ctx.setCookie("theme", "dark", .{ .max_age = 86400 }); // HttpOnly, Secure, SameSite=Lax
    try ctx.ok(.{ .updated = true });
}`
					}
				]
			},
			{
				id: 'middleware',
				heading: 'Built-in & Custom Middleware',
				paragraphs: [
					'Every request automatically gets a sanitized X-Request-ID and baseline security headers (X-Content-Type-Options, X-Frame-Options, Referrer-Policy). Add custom middleware globally via Config.middleware or per route via korent.Guard.',
					'Use an exact CORS origin allowlist when credentials are enabled. CORS controls browser cross-origin access; it does not replace CSRF checks for cookie-authenticated writes.',
					'Redis rate limiting is fixed-window and keyed by the TCP socket peer IP across the app, not by a client-controlled path or X-Forwarded-For value. If enabled without Redis, or if Redis fails, requests receive 503 rather than silently bypassing the limit.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Per-route Guard middleware',
						code: `fn requireApiKey(ctx: *korent.Context) !bool {
    const key = ctx.header("x-api-key") orelse {
        try ctx.forbidden("Missing X-API-Key header");
        return false;
    };
    if (!std.mem.eql(u8, key, "expected")) {
        try ctx.forbidden("Invalid API key");
        return false;
    }
    return true;
}

// Mount with Guard:
korent.Guard(requireApiKey, korent.Get("/metrics", metricsHandler))`
					},
					{
						lang: 'zig',
						title: 'Credentialed CORS, CSRF, and Redis rate limiting',
						code: `const app_origin = "https://app.example.com";

const app = korent.Korent(.{
    .cors = korent.Cors(.{
        .allow_origins = &.{app_origin},
        .allow_credentials = true,
    }),
    .redis = korent.Redis(.{}),
    .rate_limit = korent.RateLimit(.{ .max_requests = 120, .window_seconds = 60 }),
    .middleware = &.{
        korent.csrfProtect(&.{app_origin}),
    },
});`
					}
				],
				note: 'Behind a reverse proxy, all users may share the proxy IP bucket. Korent currently ignores X-Forwarded-For intentionally because clients can spoof it.'
			}
		]
	},
	{
		slug: 'validation',
		title: 'Comptime Validation',
		group: 'Core',
		description: 'Django & Pydantic-style declarative fields, nested embedded structs, array rules, and dynamic JSON objects.',
		sections: [
			{
				id: 'field-types',
				heading: 'Built-in Field Validators',
				paragraphs: [
					'All validators live under korent.validation and implement jsonParse, jsonStringify, validate(), and OpenAPI schema metadata.'
				],
				bullets: [
					'StringField(.{ .min_len, .max_len, .not_blank, .alphanumeric, .prefix, .suffix })',
					'EmailField, UrlField (http/https), SlugField, PhoneField, DateField (YYYY-MM-DD)',
					'PasswordField(.{ .min_len, .require_upper, .require_lower, .require_digit, .require_special })',
					'ChoiceField(&.{ "admin", "member" }) — comptime string whitelist',
					'IntField(T, .{ .min, .max }) and FloatField(T, .{ .min, .max })',
					'ArrayField(ElemT, .{ .min_items, .max_items, .unique }) — validates array rules + every element',
					'ObjectField(.{ .min_keys, .max_keys, .required_keys, .allowed_keys }) — dynamic JSON objects'
				]
			},
			{
				id: 'nested-example',
				heading: 'Nested Structs, Arrays & 422 Errors',
				paragraphs: [
					'validateStruct walks nested structs, optionals (?T), slices, arrays, and ArrayField recursively, reporting exact dotted and indexed paths like address.city or emails[2].'
				],
				code: [
					{
						lang: 'zig',
						title: 'Complex validated request payload',
						code: `const v = korent.validation;

const Address = struct {
    city: v.StringField(.{ .min_len = 2, .max_len = 80 }),
    zip: v.StringField(.{ .min_len = 5, .max_len = 10 }),
};

const InviteCompany = struct {
    name: v.StringField(.{ .min_len = 2, .not_blank = true }),
    website: v.UrlField,
    hq: Address,
    emails: v.ArrayField(v.EmailField, .{ .min_items = 1, .max_items = 5, .unique = true }),
    metadata: v.ObjectField(.{ .required_keys = &.{"env"} }),
};`
					},
					{
						lang: 'json',
						title: 'Automatic 422 response',
						code: `{
  "detail": "Validation failed",
  "errors": [
    { "field": "hq.city", "message": "String is too short" },
    { "field": "emails[1]", "message": "Invalid email address" }
  ]
}`
					}
				]
			}
		]
	},
	{
		slug: 'orm',
		title: 'ORM, Query Builder & Migrations',
		group: 'Batteries',
		description: 'Django-style declarative models with auto-DDL, Eloquent-style relationships, column exclusion, pagination, and advisory-locked migrations.',
		sections: [
			{
				id: 'models',
				heading: 'Declarative Models & Auto-Migrations',
				paragraphs: [
					'Define PostgreSQL tables as Zig structs using korent.models. Optional fields (?T) become nullable columns, ForeignKey(Parent, ...) emits REFERENCES ... ON DELETE CASCADE, and pub const hidden strips sensitive fields from JSON responses automatically. Add .index = true to a field option to create an idempotent index during autoMigration; primary-key and unique fields are already indexed.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Models & autoMigration',
						code: `const m = korent.models;

const User = struct {
    pub const table_name = "users";
    pub const hidden = &.{"password_hash"};

    id: m.UuidField(.{ .primary_key = true }),
    username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
    email: m.EmailField(.{ .unique = true }),
    password_hash: m.TextField(.{}),
    bio: ?m.TextField(.{}),
    is_active: m.BoolField(.{ .default = true }),
};

const Post = struct {
    pub const table_name = "posts";

    id: m.UuidField(.{ .primary_key = true }),
    user_id: m.ForeignKey(User, .{ .on_delete = .cascade, .index = true }),
    title: m.CharField(.{ .max_len = 200 }),
};

// Inside Korent(.{ ... }):
.migrations = korent.Migrations(.{
    korent.autoMigration(1, "init_schema", .{ User, Post }),
}),`
					}
				]
			},
			{
				id: 'crud-projections',
				heading: 'CRUD, Column Exclusion & Relationships',
				paragraphs: [
					'Model and Query reads omit fields declared in Model.hidden from the SQL projection by default. Use includeAll() when trusted application code needs hidden values, excludeFields(...) for a custom projection, or select(&.{ .id, .username }) to choose fields. Create and update behavior is unchanged.',
					'includeAll() controls what the query fetches; it does not disable hidden-field filtering when the model is serialized through ctx.ok. This lets authentication code compare a password hash without accidentally returning it in JSON.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Excluding columns & loading relations',
						code: `fn getUserWithPosts(ctx: *korent.Context, user_id: korent.Uuid) !void {
    const db = ctx.db orelse return ctx.serverError("Database not configured");

    // SQL: SELECT id, username, email, bio, is_active FROM users WHERE id = $1 LIMIT 1
    const user = (try korent.Model(User).findById(db, user_id)) orelse return ctx.notFound("User not found");

    const posts = try korent.Model(User).hasMany(db, Post, .user_id, user_id);
    try ctx.ok(.{ .user = user, .posts = posts });
}`
					},
					{
						lang: 'zig',
						title: 'Read a hidden password hash for verification',
						code: `const user = (try korent.Model(User)
    .includeAll()
    .findBy(ctx.db, .email, body.data.email.value)) orelse {
    return ctx.unauthorized("Invalid credentials");
};

const valid = korent.password.verify(ctx.arena, ctx.io, user.password_hash.value, body.data.password.value);`
					},
					{
						lang: 'zig',
						title: 'Batch-load relations without N+1 queries',
						code: `const Relations = korent.ModelRegistry(.{ User, Post });
const users = try korent.Model(User).all(ctx.db);

// One related-row query for the entire parent batch.
const users_with_posts = try Relations.Model(User).loadMany(Post, ctx.db, users);
try ctx.ok(users_with_posts);`
					}
				]
			},
			{
				id: 'query-paginate',
				heading: 'Query Builder, Pagination & Schema Evolution',
				paragraphs: [
					'Use Query(T) for filtered, sorted, paginated queries returning Page(T) ({ items, total, page, per_page, total_pages }), and Schema.alter / createIndex for evolving live tables.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Paginated projected query',
						code: `const page = try korent.Query(User)
    .init(db, ctx.arena)
    .orderBy(.username, .asc)
    .paginate("is_active = $1", .{true}, 1, 20);

try ctx.ok(page);`
					}
				]
			}
		]
	},
	{
		slug: 'auth',
		title: 'Authentication & Security',
		group: 'Batteries',
		description: 'Argon2id password hashing, strong HS256 signing keys, cookie and bearer authentication, Redis revocation, CSRF protection, and role guards.',
		sections: [
			{
				id: 'passwords-jwt',
				heading: 'Argon2id & HS256 JWT',
				paragraphs: [
					'Korent hashes passwords with std.crypto.pwhash.argon2 (Argon2id PHC format) and verifies HS256 tokens using constant-time HMAC-SHA256 comparison, an 8 KiB token size limit, and expiration checks.',
					'The server rejects JWT secrets shorter than 32 bytes at startup. Use a cryptographically random secret from an environment variable; do not commit it or use a source-code fallback. The `korent new` scaffolder writes a random 256-bit secret to the generated .env file.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Hash passwords and issue tokens',
						code: `const hash = try korent.password.hash(ctx.arena, ctx.io, plaintext);
const ok = korent.password.verify(ctx.arena, ctx.io, hash, plaintext);

const access = try ctx.signToken(user_id_str, "member");
const refresh = try ctx.signRefreshToken(user_id_str, "member", 7 * 86400);`
					},
					{
						lang: 'bash',
						title: 'Generate a secret for JWT_SECRET',
						code: `openssl rand -hex 32`
					}
				]
			},
			{
				id: 'guards-revocation',
				heading: 'Route Guards & Token Revocation',
				paragraphs: [
					'Add AuthUser, RequireRole("admin"), RequirePermission("posts:write"), or CurrentUser(User) to a handler. Korent verifies the signature, token type, and expiration before calling the handler.',
					'When Redis is configured, ctx.revokeToken(jti, ttl) invalidates a token across server instances. Protected requests fail closed with 503 if Redis cannot check revocation; without Redis, revocation checks are inactive.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Protected admin route & logout revocation',
						code: `fn adminStats(ctx: *korent.Context, admin: korent.RequireRole("admin")) !void {
    try ctx.ok(.{ .admin_id = admin.sub });
}

fn logout(ctx: *korent.Context, user: korent.AuthUser) !void {
    if (user.jti) |jti| try ctx.revokeToken(jti, 3600);
    ctx.noContent();
}`
					}
				]
			},
			{
				id: 'cookies-csrf',
				heading: 'Cookie Security & CSRF',
				paragraphs: [
					'Auth cookie helpers set HttpOnly cookies and use the configured SameSite policy; Secure defaults on outside debug mode. For browser apps that authenticate with cookies, install csrfProtect with the exact frontend origins on every state-changing request. Safe GET, HEAD, and OPTIONS requests are not blocked.',
					'Pair credentialed CORS with an explicit allow_origins list. CORS is not a CSRF defense: a cross-site form can send a request even when the browser prevents the attacker from reading its response.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Allow one frontend origin and protect cookie writes',
						code: `const app_origin = "https://app.example.com";

const app = korent.Korent(.{
    .auth = korent.Auth(.{ .jwt_secret = env.get("JWT_SECRET", "") }),
    .cors = korent.Cors(.{
        .allow_origins = &.{app_origin},
        .allow_credentials = true,
    }),
    .middleware = &.{
        korent.csrfProtect(&.{app_origin}),
    },
});`
					}
				],
				note: 'The application must still authorize each action and resource. A valid JWT proves identity; it does not by itself grant access to every user or object.'
			}
		]
	},
	{
		slug: 'storage-jobs-realtime',
		title: 'Storage, Jobs, WebSockets & SSE',
		group: 'Batteries',
		description: 'Unified Local/S3 storage with pure-Zig SigV4, Redis background workers, WebSocket rooms, and Server-Sent Events.',
		sections: [
			{
				id: 'storage',
				heading: 'Unified Local & S3 Storage',
				paragraphs: [
					'Swap between local disk in development and S3-compatible object storage (AWS S3, Cloudflare R2, MinIO, Contabo) in production with one config line—no external SDKs.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Upload to ctx.storage',
						code: `const store = ctx.storage orelse return ctx.serverError("Storage not configured");
try store.put(ctx.arena, "avatars/u1.png", bytes, "image/png");
const downloaded = try store.get(ctx.arena, "avatars/u1.png");`
					}
				]
			},
			{
				id: 'jobs',
				heading: 'Redis & Background Job Workers',
				paragraphs: [
					'Enqueue any Zig struct as JSON from a route handler. Register multiple queue-handler pairs with korent.Workers; the worker CLI blocks on all configured queues and dispatches each job to its matching handler.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Enqueue jobs across multiple queues',
						code: `const EmailJob = struct { to: []const u8, subject: []const u8 };
const NotificationJob = struct { user_id: u64, message: []const u8 };

// Inside a route handler:
if (ctx.jobs) |jobs| {
    try jobs.enqueue(ctx.arena, "emails", EmailJob{
        .to = "ada@example.com",
        .subject = "Welcome to Korent",
    });
}

fn processEmail(allocator: std.mem.Allocator, queue: []const u8, payload: []const u8) !void {
    const job = try std.json.parseFromSliceLeaky(EmailJob, allocator, payload, .{});
    std.log.info("[{s}] Sending '{s}' to {s}", .{ queue, job.subject, job.to });
}

fn processNotification(allocator: std.mem.Allocator, queue: []const u8, payload: []const u8) !void {
    const job = try std.json.parseFromSliceLeaky(NotificationJob, allocator, payload, .{});
    std.log.info("[{s}] Notify user {d}: {s}", .{ queue, job.user_id, job.message });
}

// In Korent(.{ ... }):
.workers = korent.Workers(.{
    korent.Worker("emails", processEmail),
    korent.Worker("notifications", processNotification),
}),`
					}
				]
			},
			{
				id: 'realtime',
				heading: 'WebSocket Rooms & Server-Sent Events',
				paragraphs: [
					'Use korent.Ws("/ws/:room", onMessage) for room-based bidirectional messaging, and ctx.sseStream() / ctx.sendSse(&stream) for text/event-stream responses.'
				],
				code: [
					{
						lang: 'zig',
						title: 'WebSockets & SSE',
						code: `fn onChatMessage(hub: *korent.WsHub, room: []const u8, conn: *korent.WsConn, data: []const u8) !void {
    hub.broadcast(room, data, conn);
}

fn streamTokens(ctx: *korent.Context) !void {
    var stream = ctx.sseStream();
    try stream.send(.{ .id = "1", .event = "token", .data = "Hello" });
    try stream.send(.{ .id = "2", .event = "token", .data = "world!" });
    ctx.sendSse(&stream);
}`
					}
				]
			}
		]
	},
	{
		slug: 'deployment',
		title: 'Testing & Production Deployment',
		group: 'Operations',
		description: 'In-memory TestClient, structured JSON logs, health/readiness probes, graceful shutdown, Docker scratch images, and systemd.',
		sections: [
			{
				id: 'testing',
				heading: 'In-Memory TestClient',
				paragraphs: [
					'Test routes, middleware, validation, cookies, query params, and JWT auth inside zig build test with zero TCP sockets.'
				],
				code: [
					{
						lang: 'zig',
						title: 'tests/api_test.zig',
						code: `test "GET /users/:user_id rejects invalid UUID" {
    const allocator = std.testing.allocator;
    var client = korent.TestClient.init(allocator, .{ .io = std.testing.io });

    const res = try client.call(korent.Get("/users/:user_id", getUser), .{
        .param_name = "user_id",
        .param_value = "not-a-uuid",
    });
    defer allocator.free(res.body);

    try std.testing.expectEqual(korent.status.BAD_REQUEST, res.status);
}`
					}
				]
			},
			{
				id: 'production-build',
				heading: 'Single-Binary Release & Docker',
				paragraphs: [
					'Cross-compile a statically linked Linux binary from any OS and ship it in a ~10-15 MB FROM scratch container.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Static musl build & Docker',
						code: `zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl
docker build -t my-korent-app .
docker run -p 8080:8080 --env-file .env my-korent-app`
					}
				]
			},
			{
				id: 'observability',
				heading: 'JSON Logging, Probes & Graceful Shutdown',
				paragraphs: [
					'Enable zero-allocation JSON logs with pub const std_options: std.Options = .{ .logFn = korent.jsonLogFn };. Korent mounts /health and /ready automatically and handles SIGINT/SIGTERM to drain requests before closing Postgres and Redis pools.'
				]
			}
		]
	}
];

export const navGroups = ['Getting Started', 'Core', 'Batteries', 'Operations'] as const;

export function getDocBySlug(slug: string): DocPage | undefined {
	return docs.find((d) => d.slug === slug);
}

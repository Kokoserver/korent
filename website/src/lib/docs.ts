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
    var env = try korent.Env.loadFiles(init, &.{ "../../.env", ".env" });
    defer env.deinit();

    const app_origin = env.get("APP_ORIGIN", "http://localhost:5173");

    var app = korent.Korent(.{
        .port = env.getInt(u16, "PORT", 8080),
        .debug = env.getBool("DEBUG", false),
        .db = korent.Database(.{ .url = env.getAny(&.{ "DATABASE_URL", "POSTGRES_URL" }, "") }),
        .redis = korent.Redis(.{ .url = env.get("REDIS_URL", "") }),
        .cors = korent.Cors(.{ .allow_origins = &.{app_origin}, .allow_credentials = true }),
        .csrf = korent.Csrf(.{ .exempt_prefixes = &.{"/api/v1/webhooks/"} }),
        .docs = korent.Docs(.{ .title = "My API", .version = "0.4.0" }),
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
						title: 'CLI subcommands & project scaffolding',
						code: `zig build run -- serve                     # Start HTTP server (default)
zig build run -- routes                    # Print all mounted routes
zig build run -- migrate                   # Apply pending SQL migrations
zig build run -- migrate:rollback          # Roll back latest migration
zig build run -- worker                    # Start Redis background job worker
zig build run -- gen:ts src/lib/api.ts     # Generate TypeScript API client
zig build run -- gen:valibot src/lib/v.ts  # Generate Valibot v1 schemas
korent dev --ts api.ts --valibot v.ts      # Auto-reload + live client/schema sync
korent new my-service                      # Full modular layout (models/, routes/, services/, tests/)
korent new my-service --simple             # Minimal single-file starter (src/main.zig)`
					},
					{
						lang: 'zig',
						title: 'FastAPI-style lifecycle hooks (before_startup, after_startup, before_shutdown)',
						code: `const Services = struct { mailer: Mailer, started_at: i64 };
var services: Services = undefined;

// 1. Runs BEFORE Korent connects anything. Connect / replace subsystems yourself.
fn connectInfra(app: *korent.AppState) !void {
    // Custom DB (e.g. secrets fetched at runtime) - Korent skips auto-connecting db because it's set.
    _ = try app.connectDbWith(.{ .url = try fetchSecret(app.allocator, "DATABASE_URL") });
}

// 2. Runs AFTER subsystems connect, before the server listens.
fn initServices(app: *korent.AppState) !void {
    services = .{ .mailer = try Mailer.init(app.allocator), .started_at = 0 };
    app.setState(Services, &services);
}

// 3. Runs in REVERSE order on shutdown, before Korent closes its own connections.
fn closeServices(app: *korent.AppState) !void {
    app.state(Services).?.mailer.deinit();
}

const app = korent.Korent(.{
    .db = korent.Database(.{ .url = env.get("DATABASE_URL", "") }),
    .auto_connect = true, // set false to connect db/redis/cache/storage only when YOU call app.connect*()
    .before_startup = &.{connectInfra},
    .after_startup = &.{initServices},
    .before_shutdown = &.{closeServices},
    .routes = &.{ ... },
});

// In any handler:
fn sendInvite(ctx: *korent.Context) !void {
    const svc = ctx.appState(Services) orelse return ctx.serverError(null);
    try svc.mailer.send(...);
}`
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
				id: 'typed-returns',
				heading: 'Typed Handler Returns & Auto-Inferred Responses',
				paragraphs: [
					'Handlers can return typed values directly (!User, ![]Session, !?User, !korent.Created(User), !korent.NoContent, !korent.Result(User), or !korent.StatusResponse(202, T)) instead of !void. Use korent.Result(T) when a handler needs early error returns with custom messages (.notFound("..."), .forbidden("..."), .ok(val), .created(val)) while still emitting concrete response types in OpenAPI 3.1, gen:ts, and gen:valibot. Use korent.Param("tenant_slug", []const u8) and korent.Guard(mw, korent.Include("/api/v1/tenants/:tenant_slug", ...)) to share prefix params and route-group guards across multi-tenant route trees.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Typed handler returns (auto-inferred by OpenAPI, gen:ts, and gen:valibot)',
						code: `fn getMe(ctx: *korent.Context, current: korent.CurrentUser(User)) !User {
    _ = ctx;
    return current.data; // 200 OK JSON (hidden fields stripped automatically)
}

fn createUser(ctx: *korent.Context, body: korent.Body(CreateUserReq)) !korent.Created(User) {
    const db = ctx.db orelse return error.InternalServerError;
    const saved = try korent.Model(User).create(db, buildUser(body.data));
    return .{ .data = saved }; // 201 Created JSON
}

fn getPost(ctx: *korent.Context, id: korent.Uuid) !?Post {
    const db = ctx.db orelse return error.InternalServerError;
    return try korent.Model(Post).findById(db, id); // 200 OK if found, 404 if null
}

fn logout(ctx: *korent.Context) !korent.NoContent {
    try ctx.clearAuthCookies();
    return .{}; // 204 No Content -> Promise<void> in gen:ts
}`
					},
					{
						lang: 'zig',
						title: 'Early error returns with Result(T) + multi-tenant Include/Guard/Param',
						code: `fn getProject(
    ctx: *korent.Context,
    tenant: korent.Param("tenant_slug", []const u8),
    id: korent.Uuid,
) !korent.Result(Project) {
    const db = ctx.db orelse return .fail(500, "Database not configured");
    const project = (try korent.Model(Project).findById(db, id)) orelse return .notFound("Project not found");
    if (!std.mem.eql(u8, project.tenant_slug, tenant.value)) return .forbidden("Wrong tenant");
    return .ok(project);
}

// Wrap an entire multi-tenant route group with one Guard and OpenAPI/Scalar sidebar tags:
// (gen:ts inherits :tenant_slug automatically; Scalar groups by explicit .tag()/.tags() or auto-inferred resource name)
const tenant_routes = korent.Guard(requireTenantMember, korent.Include("/api/v1/tenants/:tenant_slug", korent.Routes(.{
    korent.Get("/projects/:id", getProject).tag("Projects"),
    korent.Get("/billing/invoices", listInvoices).tags(&.{ "Billing", "Finance" }),
})));`
					}
				],
				note: 'Legacy !void handlers calling ctx.ok(...) continue to work unchanged; attach .returns(T) on a !void route if you want OpenAPI and gen:ts to know its response type.'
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
    try ctx.clearCookieOpts("oauth_state", .{ .path = "/api/v1/auth" }); // Max-Age=0 with matching options
    _ = try ctx.setAuthCookies("user-id", "member"); // Sets both access + refresh HttpOnly cookies
    try ctx.ok(.{ .updated = true });
}

// Dynamic runtime JSON object via ctx.dict() (korent.Dict):
fn dynamicMeta(ctx: *korent.Context) !void {
    var d = ctx.dict();
    try d.put("service", "korent");
    try d.put("healthy", true);
    try ctx.ok(d);
}`
					}
				]
			},
			{
				id: 'middleware',
				heading: 'Built-in & Custom Middleware',
				paragraphs: [
					'Every request automatically gets a sanitized X-Request-ID and baseline security headers (X-Content-Type-Options: nosniff, X-Frame-Options: DENY, Referrer-Policy: strict-origin-when-cross-origin, plus Strict-Transport-Security when !debug). Use korent.securityHeaders(.{ ... }) in Config.middleware to customize headers or add Content-Security-Policy / Permissions-Policy.',
					'Use Config.csrf = korent.Csrf(.{ ... }) for runtime CSRF protection (accepts runtime APP_ORIGIN from .env, automatically inherits CorsConfig.allow_origins when empty, allows same-host requests so Scalar /docs Try It works, and supports exempt_prefixes for webhooks). Comptime korent.csrfProtect(&.{ ... }) is also available.',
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
						title: 'Credentialed CORS, runtime CSRF, securityHeaders, and Redis rate limiting',
						code: `const app_origin = env.get("APP_ORIGIN", "https://app.example.com");

const app = korent.Korent(.{
    .debug = env.getBool("DEBUG", false),
    .cors = korent.Cors(.{
        .allow_origins = &.{app_origin},
        .allow_credentials = true,
    }),
    .csrf = korent.Csrf(.{
        // Inherits CorsConfig.allow_origins when allowed_origins is empty.
        // allow_same_host defaults to true so Scalar /docs "Try It" works out of the box.
        .exempt_prefixes = &.{"/api/v1/billing/webhooks/"},
    }),
    .redis = korent.Redis(.{ .url = env.get("REDIS_URL", "") }),
    .rate_limit = korent.RateLimit(.{ .max_requests = 120, .window_seconds = 60 }),
    .middleware = &.{
        korent.securityHeaders(.{
            .content_security_policy = "default-src 'self'",
        }),
    },
});`
					}
				],
				note: 'Behind a reverse proxy, all users may share the proxy IP bucket. Korent currently ignores X-Forwarded-For intentionally because clients can spoof it.'
			},
			{
				id: 'http-client',
				heading: 'Outbound HTTP Client (korent.http & ctx.http())',
				paragraphs: [
					'Call external REST APIs (Paystack, Stripe, Resend, OpenAI, webhooks, OAuth providers) without std.http.Client boilerplate. Inside any handler, ctx.http() returns an arena-backed korent.http.Client.',
					'Chain .withBaseUrl(...), .withBearer(...), and .withHeaders(...) to build reusable API clients, or use one-shot korent.http.get / post / postJson / putJson / patchJson / delete helpers in background workers.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Calling an external JSON API inside a handler',
						code: `const PaystackRes = struct {
    status: bool,
    message: []const u8,
};

fn initCheckout(ctx: *korent.Context) !korent.Result(PaystackRes) {
    const res = try ctx.http()
        .withBaseUrl("https://api.paystack.co")
        .withBearer(paystack_secret)
        .postJson("/transaction/initialize", .{
            .email = "ada@example.com",
            .amount = 500000,
        }, .{
            .query = &.{.{ .name = "currency", .value = "NGN" }},
        });

    if (!res.isOk()) return .badRequest("Payment provider rejected request");
    return .ok(try res.json(PaystackRes, ctx.arena));
}`
					},
					{
						lang: 'zig',
						title: 'One-shot requests & form-urlencoded bodies (workers / scripts)',
						code: `var res = try korent.http.post(io, allocator, "https://api.example.com/oauth/token", .{
    .basic_auth = .{ .username = client_id, .password = client_secret },
    .form = &.{
        .{ .name = "grant_type", .value = "client_credentials" },
    },
});
defer res.deinit();

if (res.isOk()) {
    const parsed = try res.jsonManaged(TokenPayload, allocator);
    defer parsed.deinit();
}`
					}
				]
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
					'IntField(.{ .min = 18, .max = 120 }) and FloatField(.{ .min = 0.0, .max = 100.0 }) — defaults to i64 / f64; pass optional .type = u6 | u8 | u16 | f32 to optimize',
					'ArrayField(ElemT, .{ .min_items, .max_items, .unique }) — validates array rules + every element',
					'ObjectField(.{ .min_keys, .max_keys, .required_keys, .allowed_keys }) and JsonObjectField — dynamic JSON objects (emits Record<string, unknown> in gen:ts)'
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
    seat_limit: v.IntField(.{ .min = 1, .max = 50, .type = u6 }),
    hq: Address,
    emails: v.ArrayField(v.EmailField, .{ .min_items = 1, .max_items = 5, .unique = true }),
    metadata: v.ObjectField(.{ .required_keys = &.{"env"} }),
    design_config: v.JsonObjectField, // unrestricted JSON object -> Record<string, unknown> in gen:ts
};

// Share validation directly from a DB model with zero duplication:
const CreateUserBody = korent.Omit(User, &.{ .id, .created_at });

// Cross-field struct validation via pub fn validate(self) ?[]const u8:
const ChangePasswordReq = struct {
    password: v.PasswordField(.{ .min_len = 8 }),
    confirm_password: v.StringField(.{ .min_len = 8 }),

    pub fn validate(self: @This()) ?[]const u8 {
        if (!std.mem.eql(u8, self.password.value, self.confirm_password.value)) {
            return "Passwords do not match";
        }
        return null;
    }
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
					'Model and Query reads omit fields declared in Model.hidden from the SQL projection by default. Use includeAll() when trusted application code needs hidden values, excludeFields(...) for a custom projection, or select(&.{ .id, .username }) to choose fields.',
					'Model(T).create(ctx.db, .{ ... }) lets you omit nullable (?T), Zig-defaulted, and DB-defaulted (.default = ..., TimestampField(.{ .auto_now_add = true })) fields — omitted DB-defaulted/nullable columns are filled by Postgres and hydrated via RETURNING.',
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
				id: 'indexes-and-db-interface',
				heading: 'Composite Indexes, Small Integers & Database Interface',
				paragraphs: [
					'Declare composite, partial (.where = "deleted_at IS NULL"), or functional/expression (.expressions = &.{ "tenant_id", "LOWER(name)" }) indexes directly on a model struct with pub const indexes = &[_]korent.Index{ ... }. Column names are verified at compile time (@hasField), index names auto-generate when omitted (idx_<table>_<cols> or uq_<table>_<cols>), and Schema.sync / autoMigration create them automatically.',
					'Query(T) also supports bulk operations: count(where, args), updateWhere(patch, where, args) (with automatic $N placeholder shifting), and deleteWhere(where, args), while Model(T).upsert(db, item, &.{ .tenant_id, .key }) generates ON CONFLICT ... DO UPDATE SET ... RETURNING.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Single-column & composite indexes + small integer types',
						code: `const Article = struct {
    pub const table_name = "articles";
    pub const indexes = &[_]korent.Index{
        .{ .columns = &.{ "author_id", "slug" }, .unique = true, .where = "deleted_at IS NULL" },
        .{ .name = "uq_articles_lower_slug", .expressions = &.{ "author_id", "LOWER(slug)" }, .unique = true },
        .{ .name = "idx_articles_status_created", .columns = &.{ "status", "created_at" } },
    };

    id: m.UuidField(.{ .primary_key = true }),
    author_id: m.UuidField(.{ .index = true }),
    slug: m.CharField(.{ .max_len = 120 }),
    status: m.CharField(.{ .max_len = 32 }),
    rating: m.IntField(.{ .min = 0, .max = 50, .default = 0, .type = u6 }), // SMALLINT
    created_at: m.TimestampField(.{ .auto_now_add = true }),
};`
					}
				]
			},
			{
				id: 'query-paginate',
				heading: 'Query Builder, Pagination & Schema Evolution',
				paragraphs: [
					'Use Query(T) for filtered, sorted, paginated queries returning Page(T) ({ items, total, page, per_page, total_pages }), korent.transaction(db.db, ...) for atomic multi-statement writes, and Schema / Blueprint (create, alter, dropColumn, createIndex, dropIndex, dropIfExists) for evolving live tables. Inside handlers, ctx.db is a RequestDatabase pre-bound to ctx.arena so Model(T) and ModelRegistry.load / loadMany (with LoadOptions) do not need an explicit allocator argument.'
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
					},
					{
						lang: 'zig',
						title: 'Bulk Query helpers (count, updateWhere, deleteWhere) & Model.upsert',
						code: `// Bulk count with WHERE filter:
const unread = try korent.Query(Notification)
    .init(db, ctx.arena)
    .count("tenant_id = $1 AND is_read = $2", .{ tenant_id, false });

// Bulk UPDATE with automatic $N placeholder shifting:
const marked = try korent.Query(Notification)
    .init(db, ctx.arena)
    .updateWhere(.{ .is_read = true }, "tenant_id = $1 AND is_read = $2", .{ tenant_id, false });

// Bulk DELETE:
const removed = try korent.Query(Notification)
    .init(db, ctx.arena)
    .deleteWhere("tenant_id = $1 AND is_read = $2", .{ tenant_id, true });

// Atomic UPSERT (INSERT ... ON CONFLICT (...) DO UPDATE SET ... RETURNING):
const saved = try korent.Model(Setting).upsert(db, setting, &.{ .tenant_id, .key });`
					},
					{
						lang: 'zig',
						title: 'Atomic transactions & imperative Blueprint migrations',
						code: `// Atomic transaction (commits on success, rolls back automatically on error):
const TransferCtx = struct { from_id: korent.Uuid, to_id: korent.Uuid, amount: i64 };
try korent.transaction(db.db, TransferCtx{ .from_id = a, .to_id = b, .amount = 100 }, struct {
    fn run(tx: korent.Db, t: TransferCtx) !void {
        _ = try tx.exec("UPDATE accounts SET balance = balance - $1 WHERE id = $2", &.{ korent.DbValue.from(t.amount), korent.DbValue.from(t.from_id) });
        _ = try tx.exec("UPDATE accounts SET balance = balance + $1 WHERE id = $2", &.{ korent.DbValue.from(t.amount), korent.DbValue.from(t.to_id) });
    }
}.run);

// Manual Blueprint migration (Schema.alter, dropColumn, createIndex, dropIndex):
fn addPhoneUp(s: *korent.Schema) !void {
    try s.alter("users", struct {
        fn cols(bp: *korent.Blueprint) !void {
            _ = (try bp.string("phone", 32)).nullable();
        }
    }.cols);
    try s.createIndex("users", "idx_users_phone", &.{"phone"}, false);
}

fn addPhoneDown(s: *korent.Schema) !void {
    try s.dropIndex("idx_users_phone");
    try s.dropColumn("users", "phone");
}`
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
						title: 'Protected role/permission routes & logout revocation',
						code: `// Issue token or cookie with fine-grained permissions:
_ = try ctx.setAuthCookieWithPermissions(user_id, "editor", &.{ "posts:write", "posts:publish" });
const access = try ctx.signTokenWithPermissions(user_id, "editor", &.{"posts:write"});

fn adminStats(ctx: *korent.Context, admin: korent.RequireRole("admin")) !void {
    try ctx.ok(.{ .admin_id = admin.sub });
}

fn publishPost(ctx: *korent.Context, editor: korent.RequirePermission("posts:publish")) !void {
    try ctx.ok(.{ .publisher = editor.sub });
}

fn logout(ctx: *korent.Context, user: korent.AuthUser) !void {
    if (user.jti) |jti| try ctx.revokeToken(jti, 3600);
    ctx.noContent();
}`
					}
				]
			},
			{
				id: 'cookie-auth-and-current-user',
				heading: 'HttpOnly Cookie Auth, Refresh & ctx.user(User)',
				paragraphs: [
					'AuthUser, RequireRole, RequirePermission, and CurrentUser(User) automatically accept either Authorization: Bearer <jwt> or the HttpOnly session cookie (default korent_session). Use ctx.setAuthCookie, ctx.setRefreshCookie, ctx.verifyRefreshCookie, and ctx.clearAuthCookies for a complete browser auth lifecycle.',
					'Install korent.loadUser(User) in global middleware to hydrate ctx.user(User) once per request (public routes receive null), or inject korent.CurrentUser(User) directly into protected handlers (reuses ctx.user(User) with zero duplicate DB queries).'
				],
				code: [
					{
						lang: 'zig',
						title: 'Login, refresh, logout & ctx.user(User)',
						code: `fn login(ctx: *korent.Context, body: korent.Body(LoginReq)) !User {
    const user = try verifyCredentials(ctx, body.data);
    _ = try ctx.setAuthCookie(user.id_str, user.role);    // HttpOnly korent_session
    _ = try ctx.setRefreshCookie(user.id_str, user.role); // HttpOnly korent_refresh (7d)
    return user;
}

fn refresh(ctx: *korent.Context) !struct { ok: bool } {
    const claims = ctx.verifyRefreshCookie() catch return error.Unauthorized;
    _ = try ctx.setAuthCookie(claims.sub, claims.role);
    return .{ .ok = true };
}

fn logout(ctx: *korent.Context, user: korent.AuthUser) !korent.NoContent {
    if (user.jti) |jti| ctx.revokeToken(jti, 3600) catch {};
    try ctx.clearAuthCookies();
    return .{};
}

// With .middleware = &.{ korent.loadUser(User) }:
fn dashboard(ctx: *korent.Context) !User {
    const u = ctx.user(User) orelse return error.Unauthorized;
    return u.*;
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
			},
			{
				id: 'oauth2-pkce',
				heading: 'OAuth2 / OIDC PKCE (Google, GitHub & Custom Providers)',
				paragraphs: [
					'Use korent.oauth2 for zero-dependency S256 PKCE authorization URLs and server-side token exchange with built-in google and github presets (or any custom OIDC Provider).'
				],
				code: [
					{
						lang: 'zig',
						title: 'Start Google/GitHub PKCE login & exchange callback code',
						code: `// 1. Start OAuth2 login (store pkce.verifier & state in an HttpOnly cookie):
const pkce = korent.oauth2.generatePkce(ctx.io);
const state = korent.oauth2.generateState(ctx.io);
const redirect_url = try korent.oauth2.authorizationUrl(ctx.arena, korent.oauth2.google, .{
    .client_id = google_client_id,
    .redirect_uri = "https://app.example.com/api/auth/google/callback",
    .state = &state,
    .code_challenge = &pkce.challenge,
});

// 2. Callback handler: verify state, then exchange code + PKCE verifier:
const tokens = try korent.oauth2.exchangeCode(ctx.arena, ctx.io, korent.oauth2.google, .{
    .client_id = google_client_id,
    .client_secret = google_client_secret,
    .redirect_uri = "https://app.example.com/api/auth/google/callback",
    .code = callback_code,
    .code_verifier = saved_verifier,
});`
					}
				]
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
						title: 'Upload, download, multipart FormData & S3 presigned URLs',
						code: `// Direct server-side upload/download:
const store = ctx.storage orelse return error.InternalServerError;
try store.put(ctx.arena, "avatars/u1.png", bytes, "image/png");
const downloaded = try store.get(ctx.arena, "avatars/u1.png");

// Parse browser FormData (multipart/form-data, 10 MB default cap):
const form = try ctx.multipart();
if (form.file("avatar")) |f| {
    try store.put(ctx.arena, f.filename, f.data, f.content_type);
}

// Presigned PUT/GET URLs for direct browser-to-S3/R2/MinIO uploads (up to 7 days):
const upload_url = try store.presignPut(ctx.arena, "uploads/u1/video.mp4", 300);
const strict_put = try store.presignPutWithContentType(ctx.arena, "uploads/u1/pic.webp", "image/webp", 300);
const download_url = try store.presignGet(ctx.arena, "uploads/u1/video.mp4", 300);
const cdn_url = try store.publicUrl(ctx.arena, "uploads/u1/pic.webp"); // uses S3Config.public_base_url`
					}
				]
			},
			{
				id: 'caching',
				heading: 'Unified Caching (In-Memory TTL & Redis)',
				paragraphs: [
					'Configure korent.MemoryCache(.{ .max_entries = 4096 }) for zero-dependency single-node caching, korent.RedisCache() to reuse the jobs Config.redis connection, or korent.RedisCacheWith(.{ .url = "redis://cache-host:6379/1" }) for a dedicated cache Redis (different host, port, password, or database index) fully decoupled from the worker Redis. Use getOrSet(T, ...) for one-line typed JSON cache-aside loading.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Configure Cache and use getOrSet(T)',
						code: `// In Korent(.{ ... }):
.cache = korent.MemoryCache(.{ .max_entries = 4096 }),
// or reuse the worker Redis:        .cache = korent.RedisCache(),
// or a dedicated cache Redis/db:    .cache = korent.RedisCacheWith(.{ .url = env.get("CACHE_REDIS_URL", "redis://127.0.0.1:6379/1") }),

// Inside a handler:
const cache = ctx.cache orelse return error.InternalServerError;
const stats = try cache.getOrSet(Stats, ctx.arena, "dashboard:stats", 60, ctx, loadStats);`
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
			},
			{
				id: 'livekit-calls',
				heading: 'Audio/Video Calls, Screen Share & Recording (LiveKit)',
				paragraphs: [
					'Configure korent.LiveKit(.{ .url, .api_key, .api_secret }) to build 1:1 and group WebRTC calls, screen sharing, incoming-call ringing (via WsHub), and cloud/S3 recording (LiveKit Egress) with zero extra dependencies.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Issue room tokens, start recording & verify LiveKit webhooks',
						code: `fn joinCall(ctx: *korent.Context, room: []const u8, user: korent.CurrentUser(User)) !struct { token: []const u8, url: []const u8 } {
    const token = try ctx.livekitToken(.{
        .identity = user.sub,
        .name = user.data.username.value,
        .room = room,
        .can_publish = true,
        .can_subscribe = true,
        .can_screen_share = true,
        .ttl_seconds = 600,
    });
    return .{ .token = token, .url = ctx.livekit.?.url };
}

fn startRecording(ctx: *korent.Context, room: []const u8, _: korent.AuthUser) !korent.livekit.EgressInfo {
    const lk = ctx.livekit orelse return error.InternalServerError;
    return try korent.livekit.startRoomRecording(ctx.arena, ctx.io, lk, .{
        .room_name = room,
        .layout = "grid",
        .filepath = "recordings/{room_name}-{time}.mp4",
    });
}

fn stopRecording(ctx: *korent.Context, egress_id: []const u8, _: korent.AuthUser) !korent.livekit.EgressInfo {
    const lk = ctx.livekit orelse return error.InternalServerError;
    return try korent.livekit.stopRecording(ctx.arena, ctx.io, lk, egress_id);
}

fn livekitWebhook(ctx: *korent.Context) !struct { received: []const u8 } {
    const ev = ctx.verifyLivekitWebhook() catch return error.Unauthorized;
    if (std.mem.eql(u8, ev.event, "egress_ended")) {
        // Save ev.egressInfo.?.fileResults recording URLs to DB
    }
    return .{ .received = ev.event };
}`
					}
				]
			}
		]
	},
	{
		slug: 'frontend',
		title: 'Frontend, TypeScript & SvelteKit',
		group: 'Batteries',
		description: 'Auto-generated TypeScript API clients, Valibot v1 schemas for SvelteKit Remote Functions, silent cookie refresh, korent dev live sync, and StaticSpa.',
		sections: [
			{
				id: 'ts-and-valibot',
				heading: 'Auto-Generated TypeScript Client & Valibot Schemas',
				paragraphs: [
					'Generate a zero-dependency TypeScript API client (gen:ts) and Valibot v1 validation schemas (gen:valibot) directly from your Zig routes and validation fields. Handlers returning typed values (!User, ![]Post, !korent.NoContent) automatically populate full response types and Promise<void>.',
					'Run korent dev --ts ... --valibot ... to watch src/, rebuild on save, and keep your frontend types and Valibot schemas synchronized automatically.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Generate once or live-sync with korent dev',
						code: `zig build run -- gen:ts frontend/src/lib/api.ts
zig build run -- gen:valibot frontend/src/lib/schemas.ts

# Auto-reload backend + live-sync TS client & Valibot schemas on every .zig save:
korent dev --ts frontend/src/lib/api.ts --valibot frontend/src/lib/schemas.ts`
					},
					{
						lang: 'typescript',
						title: 'SvelteKit Remote Functions + opt-in silent cookie refresh',
						code: `// src/routes/users/data.remote.ts
import { form } from '$app/server';
import { PostUsersBodySchema } from '$lib/schemas';
import { createApiClient, toFieldErrors } from '$lib/api';

const api = createApiClient({
  baseUrl: '/api',
  refreshPath: '/auth/refresh', // opt-in single-flight 401 silent refresh
  onAuthFailure: () => { window.location.href = '/login'; },
});

export const createUser = form(PostUsersBodySchema, async (data) => {
  try {
    return await api.postUsers(data);
  } catch (err) {
    return { fieldErrors: toFieldErrors(err) }; // maps 422 -> { email: "..." }
  }
});`
					}
				]
			},
			{
				id: 'spa-and-proxy',
				heading: 'Single-Binary SPA Hosting & Dev Proxy',
				paragraphs: [
					'Serve built Vite React/Vue/Svelte bundles directly from Korent with korent.StaticSpa("./frontend/dist"), which serves static assets and falls back to index.html for client-side routes. In local dev, proxy /api in vite.config.ts or next.config.ts so HttpOnly cookies remain same-origin.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Mount API routes + StaticSpa fallback',
						code: `.routes = &.{
    korent.Include("/api", &.{
        korent.Get("/me", getMe),
        korent.Post("/uploads/presign", getUploadUrl),
    }),
    korent.StaticSpa("./frontend/dist"),
},`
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
					'Test routes, middleware, validation, cookies, query params, arbitrary .headers / .params, and JWT auth inside zig build test with zero TCP sockets.'
				],
				code: [
					{
						lang: 'zig',
						title: 'tests/api_test.zig',
						code: `test "GET /users/:user_id rejects invalid UUID" {
    const allocator = std.testing.allocator;
    var client = korent.TestClient.init(allocator, .{ .io = std.testing.io });

    const res = try client.call(korent.Get("/users/:user_id", getUser), .{
        .headers = &.{.{ "x-api-key", "test-key" }},
        .params = &.{.{ "user_id", "not-a-uuid" }},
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
	},
	{
		slug: 'templates',
		title: 'Jinja2 Templates & Components',
		group: 'Batteries',
		description: 'Built-in Jinja2-compatible template engine with inheritance (extends/block/super), includes, macros, slot components (call/caller), imports, loops, filters, and HTML auto-escaping.',
		sections: [
			{
				id: 'setup',
				heading: 'Configuring Templates & Rendering HTML / Emails',
				paragraphs: [
					'Configure korent.Templates(.{ ... }) with compile-time @embedFile templates (zero disk I/O in production), a filesystem directory (for live editing), or both. Embedded templates take precedence over disk files, and all template names are protected against path traversal.',
					'Inside any route handler, call ctx.render("pages/welcome.html", .{ ... }) to send text/html, or ctx.renderToString("emails/invite.html", .{ ... }) to generate HTML email bodies. For standalone scripts or workers, use korent.template.render(allocator, source, .{ ... }) or korent.TemplateEngine.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Embedded & directory templates in Korent(.{ ... })',
						code: `var app = korent.Korent(.{
    .templates = korent.Templates(.{
        .dir = "templates",
        .embedded = &.{
            .{ .name = "emails/base.html", .source = @embedFile("templates/emails/base.html") },
            .{ .name = "components/ui.html", .source = @embedFile("templates/components/ui.html") },
            .{ .name = "emails/invite.html", .source = @embedFile("templates/emails/invite.html") },
        },
    }),
    .routes = korent.Routes(.{
        korent.Get("/preview/invite", previewInvite),
    }),
});

fn previewInvite(ctx: *korent.Context) !void {
    try ctx.render("emails/invite.html", .{
        .tenant_name = "Tichly",
        .inviter_name = "ada lovelace",
        .invite_url = "https://tichly.app/join/abc",
    });
}`
					}
				]
			},
			{
				id: 'inheritance-components',
				heading: 'Inheritance, Partials, Imports & Slot Components',
				paragraphs: [
					'Compose layouts with {% extends "emails/base.html" %}, {% block content %}...{% endblock %}, and {{ super() }}. Build reusable component libraries with {% macro %}, {% import "components/ui.html" as ui %}, {% from "..." import button as cta %}, and slot-based {% call ui.card("Title") %}...{% endcall %} with {{ caller() }}.',
					'Include partials with {% include "partials/footer.html" %}, optional ignore missing, scoped data with { label: "Pro" }, and isolated only scopes.'
				],
				code: [
					{
						lang: 'html',
						title: 'components/ui.html (reusable macros & slot components)',
						code: `{% macro button(label, href="#", variant="primary") -%}
<a href="{{ href }}" class="btn btn-{{ variant }}">{{ label }}</a>
{%- endmacro %}

{% macro card(title) -%}
<section class="card">
  <h2>{{ title }}</h2>
  <div class="card-body">{{ caller() }}</div>
</section>
{%- endmacro %}`
					},
					{
						lang: 'html',
						title: 'emails/invite.html (extends + import + call + include)',
						code: `{% extends "emails/base.html" %}
{% import "components/ui.html" as ui %}
{% from "components/ui.html" import button as cta %}

{% block title %}Join {{ tenant_name }}{% endblock %}

{% block content %}
  {% call ui.card("You're invited to " ~ tenant_name) %}
    <p>Hello, <strong>{{ (inviter_name or 'A team member') | title }}</strong> invited you.</p>
    {{ cta("Accept Invitation", href=invite_url, variant="dark") }}
    {% include "partials/footer.html" ignore missing %}
  {% endcall %}
{% endblock %}`
					}
				]
			},
			{
				id: 'syntax-filters',
				heading: 'Loops, Expressions, Auto-Escaping & Built-in Filters',
				paragraphs: [
					'All {{ ... }} outputs are HTML-escaped by default. Use {{ snippet | safe }} for trusted HTML. Supports {% for item in items %} (with loop.index, loop.index0, loop.first, loop.last, loop.length, and {% else %}), {% if %}/{% elif %}/{% else %}, {% set %}, {% with %}, {% raw %}, {# comments #}, and {{- / -}} whitespace trimming.',
					'Built-in filters: title, capitalize, lower, upper, trim, urlencode, escape/e, safe, default/d, length/count, join, replace, truncate, first, last, reverse, abs, int, string, and json/tojson.'
				]
			}
		]
	}
];

export const navGroups = ['Getting Started', 'Core', 'Batteries', 'Operations'] as const;

export function getDocBySlug(slug: string): DocPage | undefined {
	return docs.find((d) => d.slug === slug);
}

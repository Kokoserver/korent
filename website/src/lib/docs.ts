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
		description: 'Install Korent in a Zig 0.16.0 project and launch your first API with automatic OpenAPI docs.',
		sections: [
			{
				id: 'install',
				heading: 'Installation',
				paragraphs: [
					'Korent targets Zig 0.16.0. Add it to any Zig project with zig fetch. You do not need CMake, external C libraries, or a separate code generator.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Create a project and add Korent',
						code: `mkdir my-api && cd my-api
zig init
zig fetch --save "git+https://github.com/Kokoserver/korent#v0.7.0"`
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
					'Put your app settings inside korent.Korent(.{ ... }). Each handler receives a *korent.Context with a per-request memory arena (freed automatically when the request ends), JSON response helpers, and live OpenAPI 3.1 docs at /docs.',
					'Use korent.Env.loadFiles to layer .env files in a monorepo (later files override earlier ones, and OS environment variables always win). Both Database and Redis accept standard connection URLs.'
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
        .debug = env.getBool("DEBUG", true),
        .db = korent.Database(.{ .url = env.getAny(&.{ "DATABASE_URL", "POSTGRES_URL" }, "") }),
        .redis = korent.Redis(.{ .url = env.get("REDIS_URL", "") }),
        .cors = korent.Cors(.{ .allow_origins = &.{app_origin}, .allow_credentials = true }),
        .csrf = korent.Csrf(.{ .exempt_prefixes = &.{"/api/v1/webhooks/"} }),
        .docs = korent.Docs(.{ .title = "My API", .version = "0.7.0" }),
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
				heading: 'CLI Commands and App Lifecycle',
				paragraphs: [
					'Your compiled binary handles everything: running the HTTP server, applying database migrations, running background workers, generating TypeScript clients, and scaffolding new projects.',
					'You can pass arrays of lifecycle hooks to beforeStartup, afterStartup, and beforeShutdown (either on Config or as methods on app). Each hook receives *korent.AppState so you can connect databases yourself, attach shared services with app.setState, and read them in any handler with ctx.appState.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Built-in CLI commands',
						code: `zig build run -- serve                     # Start HTTP server (default)
zig build run -- routes                    # Print all mounted routes
zig build run -- migrate                   # Apply pending SQL migrations
zig build run -- migrate:rollback          # Roll back the latest migration
zig build run -- worker                    # Start the Redis background worker
zig build run -- gen:ts src/lib/api.ts     # Generate a TypeScript API client
zig build run -- gen:valibot src/lib/v.ts  # Generate Valibot v1 schemas
korent dev --ts api.ts --valibot v.ts      # Auto-reload and sync frontend types
korent new my-service                      # Full folder layout (models/, routes/, services/)
korent new my-service --simple             # Minimal single-file starter`
					},
					{
						lang: 'zig',
						title: 'Lifecycle hooks and shared app state',
						code: `const Services = struct { mailer: Mailer };
var services: Services = undefined;

// 1. Runs BEFORE Korent connects anything. Connect or swap databases yourself.
fn connectInfra(app: *korent.AppState) !void {
    _ = try app.connectDbWith(.{ .url = try fetchSecret(app.allocator, "DATABASE_URL") });
}

// 2. Runs AFTER subsystems connect and before the server starts listening.
fn initServices(app: *korent.AppState) !void {
    services = .{ .mailer = try Mailer.init(app.allocator) };
    app.setState(Services, &services);
}

// 3. Runs in REVERSE order on shutdown, before Korent closes its own pools.
fn closeServices(app: *korent.AppState) !void {
    app.state(Services).?.mailer.deinit();
}

var app = korent.Korent(.{
    .auto_connect = false, // Optional: turn off automatic DB/Redis connections
    .routes = &.{ ... },
});
_ = app.beforeStartup(&.{connectInfra})
    .afterStartup(&.{initServices})
    .beforeShutdown(&.{closeServices});

// Inside any route handler:
fn sendInvite(ctx: *korent.Context) !void {
    const svc = ctx.appState(Services) orelse return ctx.serverError(null);
    try svc.mailer.send(...);
}`
					}
				],
				note: 'Once your server is running, open http://127.0.0.1:8080/docs for interactive Scalar API docs, /health for liveness, and /ready for database and Redis readiness.'
			}
		]
	},
	{
		slug: 'routing',
		title: 'Routing, Extractors & Middleware',
		group: 'Core',
		description: 'Route groups, typed handler parameters, typed responses, cookies, middleware, and the built-in HTTP client.',
		sections: [
			{
				id: 'routes',
				heading: 'Routes and Route Groups',
				paragraphs: [
					'Register endpoints with Get, Post, Put, Patch, and Delete. Group related routes under a shared path prefix with Include. Call .tag("Users") on an Include group or individual route to organize endpoints cleanly in Scalar /docs, and call .name("users.show") to generate URLs by name with url_for(...) in templates or ctx.urlFor(...) in handlers.',
					'When you call .name("users") on an Include group, child route names automatically become users.index, users.show, and so on.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Group routes with prefixes and OpenAPI tags',
						code: `.routes = korent.Routes(.{
    korent.Get("/", welcome),
    korent.Include("/api/v1/users", korent.Routes(.{
        korent.Get("", listUsers),
        korent.Post("", createUser),
        korent.Get("/:user_id", getUser),
        korent.Patch("/:user_id", updateUser),
        korent.Delete("/:user_id", deleteUser),
    })).tag("Users"),
    korent.Static("/static", "./public"),
    korent.Ws("/ws/:room", onChatMessage),
}),`
					},
					{
						lang: 'zig',
						title: 'Split routes into separate files',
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
    korent.Include("/posts", posts.routes).tag("Posts"),
}),`
					}
				]
			},
			{
				id: 'extractors',
				heading: 'Handler Parameters (Extractors)',
				paragraphs: [
					'Declare what a handler needs right in its function arguments. Korent reads those types at compile time, parses and validates incoming requests automatically, and documents every parameter in OpenAPI.'
				],
				bullets: [
					'*korent.Context: Gives you response helpers, the request arena, cookies, DB, Redis, cache, storage, templates, and ctx.http().',
					'Path parameters: Add u64, i64, bool, []const u8, or korent.Uuid arguments to match :param segments in order. Invalid values return 400 automatically.',
					'korent.Param("tenant_slug", []const u8): Reads a named path param even if it came from a parent Include prefix.',
					'korent.Body(T): Parses and validates a JSON request body (returns 400 on bad JSON, 422 with field errors on validation failure).',
					'korent.QueryParams(T): Parses URL query parameters with defaults and optional ?T fields.',
					'korent.AuthUser, korent.RequireRole("admin"), korent.RequirePermission("posts:write"), and korent.CurrentUser(User): Verify JWTs from Bearer headers or HttpOnly cookies and return 401/403 automatically.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Typed query parameters',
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
				heading: 'Typed Return Values and Result(T)',
				paragraphs: [
					'Instead of writing ctx.ok(...) manually, handlers can return Zig types directly: !User, ![]Post, !?User, !korent.Created(User), or !korent.NoContent. Korent serializes the response, strips hidden fields, and uses that exact type in OpenAPI and gen:ts.',
					'When a handler needs early error returns while keeping a concrete response type for gen:ts, return !korent.Result(T). You can return .ok(val), .created(val), .notFound("..."), .forbidden("..."), .badRequest("..."), .unauthorized("..."), or .conflict("...").'
				],
				code: [
					{
						lang: 'zig',
						title: 'Return typed structs directly',
						code: `fn getMe(current: korent.CurrentUser(User)) !User {
    return current.data; // 200 OK JSON (hidden fields stripped automatically)
}

fn createPost(ctx: *korent.Context, body: korent.Body(CreatePost)) !korent.Created(Post) {
    const post = try savePost(ctx, body.data);
    return .{ .data = post }; // 201 Created JSON
}

fn logout(ctx: *korent.Context) !korent.NoContent {
    try ctx.clearAuthCookies();
    return .{}; // 204 No Content
}`
					},
					{
						lang: 'zig',
						title: 'Early error returns with Result(T) and multi-tenant guards',
						code: `fn getProject(
    ctx: *korent.Context,
    tenant_slug: korent.Param("tenant_slug", []const u8),
    project_id: korent.Uuid,
) !korent.Result(Project) {
    const project = (try findProject(ctx.db, tenant_slug.value, project_id)) orelse {
        return .notFound("Project not found");
    };
    if (!canView(ctx, project)) return .forbidden("Access denied");
    return .ok(project);
}

// Protect an entire multi-tenant route group with one Guard:
korent.Guard(requireTenantMember, korent.Include("/api/v1/tenants/:tenant_slug", korent.Routes(.{
    korent.Get("/projects/:project_id", getProject),
}))).tag("Projects")`
					}
				]
			},
			{
				id: 'errors-cookies',
				heading: 'Errors, Status Codes and Cookies',
				paragraphs: [
					'When writing !void handlers, use ctx.ok, ctx.created, ctx.noContent, or error helpers like ctx.badRequest, ctx.unauthorized, ctx.forbidden, ctx.notFound, and ctx.conflict. All error helpers send a consistent { "detail": "..." } JSON payload.',
					'Cookie helpers default to HttpOnly, Secure (in production), and SameSite=Lax. Use ctx.setAuthCookies(sub, role) to set both access and refresh cookies in one call, ctx.clearAuthCookies() on logout, and ctx.clearCookieOpts(name, opts) to expire custom cookies with matching paths.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Error helpers, cookies and dynamic JSON objects',
						code: `const s = korent.status;

fn updatePrefs(ctx: *korent.Context) !void {
    const sid = ctx.cookie("session_id") orelse return ctx.unauthorized(null);
    if (sid.len == 0) return ctx.err(s.HTTP_400_BAD_REQUEST, "Empty session");

    try ctx.setCookie("theme", "dark", .{ .max_age = 86400 });
    try ctx.clearCookieOpts("oauth_state", .{ .path = "/api/v1/auth" });
    _ = try ctx.setAuthCookies("user-id", "member");
    try ctx.ok(.{ .updated = true });
}

// Build a dynamic JSON object at runtime with ctx.dict():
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
				heading: 'Middleware, CORS, CSRF and Security Headers',
				paragraphs: [
					'Every response automatically gets a safe X-Request-ID and baseline security headers (X-Content-Type-Options: nosniff, X-Frame-Options: DENY, Referrer-Policy: strict-origin-when-cross-origin, plus Strict-Transport-Security when debug is false). Add korent.securityHeaders(.{ ... }) in Config.middleware if you want to customize headers or add a Content-Security-Policy.',
					'For browser apps using cookies, enable runtime CSRF protection with Config.csrf = korent.Csrf(.{ ... }). It inherits CorsConfig.allow_origins automatically, allows same-host requests so Scalar /docs Try It works out of the box, and lets you exempt webhook paths with exempt_prefixes.',
					'Redis rate limiting counts requests per client IP in a fixed window. If Redis is down or missing when rate limiting is enabled, Korent returns 503 instead of silently letting traffic through.'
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

korent.Guard(requireApiKey, korent.Get("/metrics", metricsHandler))`
					},
					{
						lang: 'zig',
						title: 'CORS, runtime CSRF, security headers and rate limiting',
						code: `const app_origin = env.get("APP_ORIGIN", "https://app.example.com");

const app = korent.Korent(.{
    .debug = env.getBool("DEBUG", false),
    .cors = korent.Cors(.{
        .allow_origins = &.{app_origin},
        .allow_credentials = true,
    }),
    .csrf = korent.Csrf(.{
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
				note: 'Behind a reverse proxy, all users may share the proxy IP bucket. Korent ignores X-Forwarded-For by default because clients can spoof it.'
			},
			{
				id: 'http-client',
				heading: 'Outbound HTTP Client',
				paragraphs: [
					'Need to call Paystack, Stripe, Resend, OpenAI, or a webhook? Call ctx.http() inside any handler to get an arena-backed HTTP client with no std.http.Client boilerplate.',
					'Chain .withBaseUrl(...), .withBearer(...), and .withHeaders(...) for clean API calls, or use one-shot korent.http.get / post / postJson / putJson / patchJson / delete in background workers.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Call a third-party JSON API inside a handler',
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
						title: 'One-shot requests with form data in workers or scripts',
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
		title: 'Request Validation',
		group: 'Core',
		description: 'Declarative field validators in Zig with nested structs, array rules, cross-field checks, and automatic 422 errors.',
		sections: [
			{
				id: 'field-types',
				heading: 'Built-in Field Validators',
				paragraphs: [
					'Every field type in korent.validation validates incoming JSON automatically at compile time and exports its rules to OpenAPI and Valibot.'
				],
				bullets: [
					'StringField(.{ .min_len, .max_len, .not_blank, .alphanumeric, .prefix, .suffix })',
					'EmailField, UrlField (http/https), SlugField, PhoneField, DateField (YYYY-MM-DD)',
					'PasswordField(.{ .min_len, .require_upper, .require_lower, .require_digit, .require_special })',
					'ChoiceField(&.{ "admin", "member" }): Allows only the listed string values.',
					'IntField(.{ .min = 18, .max = 120 }) and FloatField(.{ .min = 0.0, .max = 100.0 }): Defaults to i64 and f64. Pass .type = u6, u8, u16, or f32 when you want smaller types.',
					'ArrayField(ElemT, .{ .min_items, .max_items, .unique }): Checks array size, uniqueness, and every item.',
					'ObjectField(.{ .min_keys, .max_keys, .required_keys, .allowed_keys }) and JsonObjectField: Validates dynamic JSON objects and emits Record<string, unknown> in gen:ts.'
				]
			},
			{
				id: 'nested-example',
				heading: 'Nested Structs, Cross-Field Checks and 422 Errors',
				paragraphs: [
					'Validation walks nested structs, optional ?T fields, slices, and arrays recursively. When something fails, Korent returns 422 with exact field paths like hq.city or emails[1].'
				],
				code: [
					{
						lang: 'zig',
						title: 'Nested schema and cross-field validation',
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
    design_config: v.JsonObjectField,
};

// Reuse a DB model as a request body without duplicating fields:
const CreateUserBody = korent.Omit(User, &.{ .id, .created_at });

// Cross-field validation using pub fn validate(self):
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
						title: 'Automatic 422 error response',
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
		description: 'Define PostgreSQL tables as Zig structs, run auto-migrations, query relations without N+1 issues, and use transactions.',
		sections: [
			{
				id: 'models',
				heading: 'Models and Auto-Migrations',
				paragraphs: [
					'Define PostgreSQL tables as plain Zig structs using korent.models. Optional ?T fields become nullable columns, ForeignKey creates foreign-key constraints, and pub const hidden keeps sensitive columns like password_hash out of JSON responses and default SELECT queries.',
					'Add .index = true on any column to create an index during autoMigration. Primary keys and unique columns are indexed automatically.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Define models and register an auto-migration',
						code: `const m = korent.models;

const User = struct {
    pub const table_name = "users";
    pub const hidden = &.{"password_hash"};

    id: m.UuidField(.{ .primary_key = true }),
    username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
    email: m.EmailField(.{ .unique = true }),
    password_hash: m.TextField(.{}),
    bio: ?m.TextField(.{}) = null,
    is_active: m.BoolField(.{ .default = true }),
    created_at: m.TimestampField(.{ .auto_now_add = true }),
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
				heading: 'CRUD, Hidden Columns and Relations',
				paragraphs: [
					'By default, Model and Query reads leave out columns listed in Model.hidden. Call includeAll() when you need a hidden column (such as checking a password hash at login). Even with includeAll(), ctx.ok still strips hidden fields before sending JSON.',
					'When calling Model(T).create(ctx.db, .{ ... }), you can skip nullable (?T) fields, Zig-defaulted fields, .default = ... fields, and auto_now_add timestamps. Postgres fills them in and returns the full row via RETURNING.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Create a record, fetch by ID, and load relations',
						code: `// Omitted bio, is_active, and created_at are filled by Postgres automatically:
const created = try korent.Model(User).create(ctx.db, .{
    .id = korent.Uuid.v4(ctx.io),
    .username = "ada",
    .email = "ada@example.com",
    .password_hash = hash,
});

// Fetch without password_hash and load child posts:
fn getUserWithPosts(ctx: *korent.Context, user_id: korent.Uuid) !void {
    const user = (try korent.Model(User).findById(ctx.db, user_id)) orelse return ctx.notFound("User not found");
    const posts = try korent.Model(User).hasMany(ctx.db, Post, .user_id, user_id);
    try ctx.ok(.{ .user = user, .posts = posts });
}`
					},
					{
						lang: 'zig',
						title: 'Read a hidden password hash during login',
						code: `const user = (try korent.Model(User)
    .includeAll()
    .findBy(ctx.db, .email, body.data.email.value)) orelse {
    return ctx.unauthorized("Invalid credentials");
};

const valid = korent.password.verify(ctx.arena, ctx.io, user.password_hash.value, body.data.password.value);`
					},
					{
						lang: 'zig',
						title: 'Batch-load relations in one query (no N+1)',
						code: `const Relations = korent.ModelRegistry(.{ User, Post });
const users = try korent.Model(User).all(ctx.db);

// Runs one IN (...) query for all users at once:
const users_with_posts = try Relations.Model(User).loadMany(Post, ctx.db, users);
try ctx.ok(users_with_posts);`
					}
				]
			},
			{
				id: 'indexes-and-db-interface',
				heading: 'Composite, Partial and Functional Indexes',
				paragraphs: [
					'Declare multi-column, partial (.where = "deleted_at IS NULL"), or expression (.expressions = &.{ "author_id", "LOWER(slug)" }) indexes right on your model struct with pub const indexes. Column names are checked at compile time and created automatically during migrations.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Declarative indexes and small integer columns',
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
				heading: 'Pagination, Bulk Writes, Upserts and Transactions',
				paragraphs: [
					'Use Query(T) for filtered lists, pagination (returning items, total, page, per_page, total_pages), and bulk count, updateWhere, or deleteWhere queries. Use Model(T).upsert for atomic ON CONFLICT updates, korent.transaction for multi-step writes, and Schema / Blueprint for manual migrations.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Paginated query',
						code: `const page = try korent.Query(User)
    .init(ctx.db.?.database, ctx.arena)
    .orderBy(.username, .asc)
    .paginate("is_active = $1", .{true}, 1, 20);

try ctx.ok(page);`
					},
					{
						lang: 'zig',
						title: 'Bulk count, updateWhere, deleteWhere and upsert',
						code: `const q = try korent.Query(Notification).fromDatabase(ctx.db);

const unread = try q.count("tenant_id = $1 AND is_read = $2", .{ tenant_id, false });
const marked = try q.updateWhere(.{ .is_read = true }, "tenant_id = $1 AND is_read = $2", .{ tenant_id, false });
const removed = try q.deleteWhere("tenant_id = $1 AND is_read = $2", .{ tenant_id, true });

// INSERT ... ON CONFLICT (tenant_id, key) DO UPDATE SET ... RETURNING:
const saved = try korent.Model(Setting).upsert(ctx.db, setting, &.{ .tenant_id, .key });`
					},
					{
						lang: 'zig',
						title: 'Atomic transactions and manual Blueprint migrations',
						code: `const TransferCtx = struct { from_id: korent.Uuid, to_id: korent.Uuid, amount: i64 };
try korent.transaction(ctx.db.?.database, TransferCtx{ .from_id = a, .to_id = b, .amount = 100 }, struct {
    fn run(tx: korent.Db, t: TransferCtx) !void {
        _ = try tx.exec("UPDATE accounts SET balance = balance - $1 WHERE id = $2", &.{ korent.DbValue.from(t.amount), korent.DbValue.from(t.from_id) });
        _ = try tx.exec("UPDATE accounts SET balance = balance + $1 WHERE id = $2", &.{ korent.DbValue.from(t.amount), korent.DbValue.from(t.to_id) });
    }
}.run);

// Manual migration using Blueprint:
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
		description: 'Argon2id passwords, HS256 JWTs, HttpOnly cookies, role and permission guards, Redis revocation, CSRF, and OAuth2 PKCE.',
		sections: [
			{
				id: 'passwords-jwt',
				heading: 'Passwords and JWT Tokens',
				paragraphs: [
					'Korent hashes passwords with Argon2id and signs HS256 JWTs using constant-time verification. At startup, Korent checks that your JWT secret is at least 32 bytes long so weak secrets never reach production.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Hash passwords and sign tokens',
						code: `const hash = try korent.password.hash(ctx.arena, ctx.io, plaintext);
const ok = korent.password.verify(ctx.arena, ctx.io, hash, plaintext);

const access = try ctx.signToken(user_id_str, "member");
const refresh = try ctx.signRefreshToken(user_id_str, "member", 7 * 86400);`
					},
					{
						lang: 'bash',
						title: 'Generate a strong JWT_SECRET',
						code: `openssl rand -hex 32`
					}
				]
			},
			{
				id: 'guards-revocation',
				heading: 'Auth Guards and Token Revocation',
				paragraphs: [
					'Add AuthUser, RequireRole("admin"), RequirePermission("posts:write"), or CurrentUser(User) to any handler signature. Korent checks the token before your handler runs.',
					'When Redis is configured, call ctx.revokeToken(jti, ttl) on logout to block a token across all server instances. If Redis is unreachable while checking revocation, Korent fails closed with 503.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Role guards, permissions and logout revocation',
						code: `_ = try ctx.setAuthCookieWithPermissions(user_id, "editor", &.{ "posts:write", "posts:publish" });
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
				heading: 'HttpOnly Cookie Auth and CurrentUser(User)',
				paragraphs: [
					'All auth extractors accept either Authorization: Bearer <jwt> or the HttpOnly session cookie (korent_session by default). Use ctx.setAuthCookies, ctx.verifyRefreshCookie, and ctx.clearAuthCookies for browser apps.',
					'Add korent.loadUser(User) to global middleware to load the current user once per request into ctx.user(User) (returning null on public routes), or inject korent.CurrentUser(User) directly into protected handlers without duplicate database queries.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Login, refresh, logout and ctx.user(User)',
						code: `fn login(ctx: *korent.Context, body: korent.Body(LoginReq)) !User {
    const user = try verifyCredentials(ctx, body.data);
    _ = try ctx.setAuthCookies(user.id_str, user.role); // Sets access + refresh HttpOnly cookies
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
				heading: 'Cookie Security and CSRF Protection',
				paragraphs: [
					'Auth cookies default to HttpOnly, SameSite=Lax, and Secure (automatically enabled when debug is false). For cookie-authenticated browser apps, enable Config.csrf = korent.Csrf(.{}) alongside an explicit Cors allow_origins list.',
					'Safe GET, HEAD, and OPTIONS requests always pass, and same-host requests pass by default so Scalar /docs works smoothly.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Allow your frontend origin and protect cookie writes',
						code: `const app_origin = env.get("APP_ORIGIN", "https://app.example.com");

const app = korent.Korent(.{
    .auth = korent.Auth(.{ .jwt_secret = env.get("JWT_SECRET", "") }),
    .cors = korent.Cors(.{
        .allow_origins = &.{app_origin},
        .allow_credentials = true,
    }),
    .csrf = korent.Csrf(.{
        .exempt_prefixes = &.{"/api/v1/webhooks/"},
    }),
});`
					}
				],
				note: 'A valid JWT proves who the user is, not what they own. Always check object ownership or tenant membership inside your handlers.'
			},
			{
				id: 'oauth2-pkce',
				heading: 'OAuth2 / OIDC PKCE (Google, GitHub and Custom)',
				paragraphs: [
					'korent.oauth2 includes built-in S256 PKCE helpers and presets for Google and GitHub (plus any custom OIDC provider) so you do not have to hand-roll OAuth flows.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Start Google login and exchange the callback code',
						code: `// 1. Start login (store pkce.verifier and state in an HttpOnly cookie):
const pkce = korent.oauth2.generatePkce(ctx.io);
const state = korent.oauth2.generateState(ctx.io);
const redirect_url = try korent.oauth2.authorizationUrl(ctx.arena, korent.oauth2.google, .{
    .client_id = google_client_id,
    .redirect_uri = "https://app.example.com/api/auth/google/callback",
    .state = &state,
    .code_challenge = &pkce.challenge,
});

// 2. Callback handler: verify state, then exchange code + verifier:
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
		title: 'Storage, Cache, Jobs & Realtime',
		group: 'Batteries',
		description: 'Local disk and S3 storage, in-memory or dedicated Redis caching, background workers, WebSockets, SSE, and LiveKit calls.',
		sections: [
			{
				id: 'storage',
				heading: 'Local Disk and S3 Storage',
				paragraphs: [
					'Use local disk during development and swap to AWS S3, Cloudflare R2, MinIO, or Contabo in production with one config change. LocalStorage blocks path traversal (.., leading slashes, and control bytes) automatically.',
					'For large browser uploads, generate SigV4 presigned PUT and GET URLs so clients upload directly to S3 or R2 without streaming files through your API server.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Upload, multipart FormData and S3 presigned URLs',
						code: `const store = ctx.storage orelse return ctx.serverError("Storage not configured");
try store.put(ctx.arena, "avatars/u1.png", bytes, "image/png");
const downloaded = try store.get(ctx.arena, "avatars/u1.png");

// Parse browser multipart/form-data uploads (10 MB default cap):
const form = try ctx.multipart();
if (form.file("avatar")) |f| {
    try store.put(ctx.arena, f.filename, f.data, f.content_type);
}

// Presigned PUT/GET URLs for direct browser-to-S3/R2 uploads:
const upload_url = try store.presignPut(ctx.arena, "uploads/u1/video.mp4", 300);
const strict_put = try store.presignPutWithContentType(ctx.arena, "uploads/u1/pic.webp", "image/webp", 300);
const download_url = try store.presignGet(ctx.arena, "uploads/u1/video.mp4", 300);
const cdn_url = try store.publicUrl(ctx.arena, "uploads/u1/pic.webp");`
					}
				]
			},
			{
				id: 'caching',
				heading: 'Caching (In-Memory or Dedicated Redis)',
				paragraphs: [
					'Pick korent.MemoryCache(.{ .max_entries = 4096 }) for single-node apps, korent.RedisCache() to reuse your main Redis connection, or korent.RedisCacheWith(.{ .url = "redis://cache-host:6379/1" }) to give your cache its own Redis server or database number separate from background workers.',
					'Use cache.getOrSet(T, ...) for one-line typed JSON cache-aside loading.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Configure a cache backend and use getOrSet',
						code: `// In Korent(.{ ... }):
.cache = korent.MemoryCache(.{ .max_entries = 4096 }),
// Reuse worker Redis:        .cache = korent.RedisCache(),
// Dedicated cache Redis/DB:  .cache = korent.RedisCacheWith(.{ .url = env.get("CACHE_REDIS_URL", "redis://127.0.0.1:6379/1") }),

// Inside a handler:
const cache = ctx.cache orelse return ctx.serverError(null);
const stats = try cache.getOrSet(Stats, ctx.arena, "dashboard:stats", 60, ctx, loadStats);`
					}
				]
			},
			{
				id: 'jobs',
				heading: 'Background Job Workers',
				paragraphs: [
					'Push any Zig struct to a Redis queue from a route handler. Register one or more queue handlers with korent.Workers and run your binary with -- worker to process jobs in the background.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Enqueue and process background jobs',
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
				heading: 'WebSockets and Server-Sent Events (SSE)',
				paragraphs: [
					'Mount room-based WebSockets with korent.Ws("/ws/:room", onMessage), or stream live updates over HTTP with ctx.sseStream() and ctx.sendSse(&stream).'
				],
				code: [
					{
						lang: 'zig',
						title: 'WebSocket rooms and SSE streams',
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
				heading: 'Audio, Video Calls and Recording (LiveKit)',
				paragraphs: [
					'Add korent.LiveKit(.{ .url, .api_key, .api_secret }) to issue room tokens, verify LiveKit webhooks, and start or stop cloud recordings without extra dependencies.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Join calls, record rooms and verify webhooks',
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
        // Save recording URLs from ev.egressInfo.?.fileResults
    }
    return .{ .received = ev.event };
}`
					}
				]
			}
		]
	},
	{
		slug: 'templates',
		title: 'Kora Templates & Components',
		group: 'Batteries',
		description: 'Kora is Korent\'s built-in HTML template engine with strict variables, auto-escaped interpolation, brace-delimited control flow, and slot components.',
		sections: [
			{
				id: 'setup',
				heading: 'Rendering HTML Pages and Emails with Kora',
				paragraphs: [
					'Kora is Korent\'s built-in template engine for server-rendered HTML pages and transactional emails. Point .dir (or .dirs for multiple folders) at your templates directory and Kora loads templates and components automatically with built-in path-traversal protection. Templates may be named .html, .kora, or .kora.html; an .html render/include path also resolves its .kora.html file, and an extensionless path tries .kora.html then .kora. Components are resolved from components/{Name}.kora or components/{Name}.kora.html.',
					'You do not need .embedded if your templates directory is shipped alongside your binary (for example, COPY templates ./templates in your Dockerfile). Only add .embedded when you want a single-file binary with no templates folder on disk. If you embed templates for production, set .embedded = if (debug) &.{} else embedded_templates so development reads live edits from .dir without recompiling.',
					'Pass default .globals and custom Zig .helpers in Templates(.{ ... }) for static values and formatting functions. For values derived from live application state, set .context to a function taking *korent.AppState and *korent.TemplateContext; it runs for every request render, and context.set(...) adds defaults. Call ctx.render("pages/welcome.html", .{ ... }) to send HTML, or ctx.renderToString("emails/invite.html", .{ ... }) for email bodies.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Configure template globals, helpers, and app context',
						code: `fn formatMoney(alloc: std.mem.Allocator, args: korent.kora.CallArgs) korent.kora.Error!korent.kora.Value {
    const cents = if (args.positional.len > 0 and args.positional[0] == .integer) args.positional[0].integer else 0;
    const text = try std.fmt.allocPrint(alloc, "\${d}.{d:0>2}", .{ @divTrunc(cents, 100), @mod(@abs(cents), 100) });
    return .{ .string = text };
}

fn addTemplateContext(app: *korent.AppState, context: *korent.TemplateContext) !void {
    try context.set("debug_mode", app.debug);
}

var app = korent.Korent(.{
    .templates = korent.Templates(.{
        .dir = "templates",
        .context = addTemplateContext,
        .globals = &.{
            .{ .key = "site_name", .value = .{ .string = "My App" } },
            .{ .key = "year", .value = .{ .integer = 2026 } },
        },
        .helpers = &.{
            .{ .name = "money", .func = formatMoney },
        },
    }),
    .routes = korent.Routes(.{
        korent.Get("/preview/invite", previewInvite).name("preview.invite"),
    }),
});

fn previewInvite(ctx: *korent.Context) !void {
    try ctx.render("emails/invite.html", .{
        .tenant_name = "Tichly",
        .inviter_name = "ada lovelace",
        .invite_url = "https://tichly.app/join/abc",
    });
}`
					},
					{
						lang: 'bash',
						title: 'Template file resolution',
						code: `templates/
├── pages/home.kora.html
├── partials/footer.kora.html
└── components/Card.kora.html

ctx.render("pages/home.html")    -> pages/home.kora.html
ctx.render("pages/home")         -> pages/home.kora.html, then pages/home.kora
@include("partials/footer.html") -> partials/footer.kora.html
<Card>                           -> components/Card.kora, then components/Card.kora.html`
					}
				]
			},
			{
				id: 'components-slots',
				heading: 'Components and Slots',
				paragraphs: [
					'Kora uses components instead of template inheritance and macros. A component declares its required inputs with @props; its default content is rendered by <slot>, and named content is passed with <template slot="name"> and received by <slot name="name">. Place components in components/Card.kora or components/Card.kora.html.',
					'Use @include("partials/footer.html") for a partial. Includes use the same filename resolution as ctx.render, so a .html path can resolve its .kora.html file. Components receive only declared attributes and built-in template defaults; their slots render in the caller’s lexical scope.'
				],
				code: [
					{
						lang: 'html',
						title: 'components/Card.kora',
						code: `@props(title)
<section class="card">
  <h2>{title}</h2>
  <div class="card-body"><slot></slot></div>
  <footer><slot name="actions">No actions</slot></footer>
</section>`
					},
					{
						lang: 'html',
						title: 'emails/invite.html',
						code: `<Card title={"Join " ~ tenant_name}>
  <p>Hello, <strong>{(inviter_name or 'A team member') | title}</strong> invited you.</p>
  <template slot="actions"><a href="{invite_url}">Accept Invitation</a></template>
</Card>`
					}
				]
			},
			{
				id: 'syntax-filters',
				heading: 'Syntax, Escaping, and Template Context',
				paragraphs: [
					'Every ctx.render and ctx.renderToString call automatically injects user (loaded via ctx.setUser, korent.loadUser, or CurrentUser, with pub const hidden fields like password_hash stripped), is_authenticated, and request (request.path and request.method). Any explicit field you pass in ctx.render overrides these defaults.',
					'Give routes names with .name("users.show") or group names with Include("/users", ...).name("users"), then link to them inside templates with {url_for("users.show", user_id=user.id, tab="posts")} or in Zig with try ctx.urlFor("users.show", .{ .user_id = id }).',
					'Use {expression} for HTML-escaped output and {! expression !} only when raw output is intentional. Undefined variables fail with an error. @set updates the nearest existing lexical binding, including from inside a loop; new names stay local to the current scope.',
					'Control flow uses @if (condition) { ... } @else { ... } and @for (item in items) { ... }; control-only lines automatically lose their indentation and trailing newline. Comments use @* ... *@. Write @@ for a literal @ and {{ or }} for literal braces, including braces in inline CSS and JavaScript. Use @raw { ... } for a larger block of literal CSS or JavaScript.',
					'Templates may declare required top-level inputs with @props(user, items). Use @include("partials/footer.html") for partials. Built-in filters: title, capitalize, lower, upper, trim, urlencode, escape (or e), safe, default (or d), length (or count), join, replace, truncate, first, last, reverse, abs, int, string, and json (or tojson). {...} escapes automatically; use {! ... !} or the safe filter only when raw output is intentional. The escape filter escapes explicitly without double-escaping.'
				],
				code: [
					{
						lang: 'html',
						title: 'Using automatic user context and url_for in a navbar',
						code: `<nav>
  <a href="{url_for('users.index')}" class="@if (request.path == url_for('users.index')) {active}">
    Users
  </a>
  @if (is_authenticated) {
    <a href="{url_for('users.show', user_id=user.id)}">Hi, {user.username}</a>
  } @else {
    <a href="{url_for('auth.login')}">Sign in</a>
  }
</nav>`
					}
				]
			}
		]
	},
	{
		slug: 'frontend',
		title: 'Frontend, TypeScript & SvelteKit',
		group: 'Batteries',
		description: 'Generate TypeScript API clients and Valibot schemas straight from your Zig routes, plus single-binary SPA hosting.',
		sections: [
			{
				id: 'ts-and-valibot',
				heading: 'TypeScript Client and Valibot Schemas',
				paragraphs: [
					'Instead of keeping frontend types in sync by hand, run gen:ts and gen:valibot. Korent reads your Zig routes, validation fields, and handler return types to output a zero-dependency TypeScript client and Valibot v1 schemas.',
					'During development, run korent dev --ts ... --valibot ... to rebuild your backend on save and keep your frontend files updated automatically.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Generate once or watch in dev mode',
						code: `zig build run -- gen:ts frontend/src/lib/api.ts
zig build run -- gen:valibot frontend/src/lib/schemas.ts

# Auto-reload backend and keep TS client + Valibot schemas in sync:
korent dev --ts frontend/src/lib/api.ts --valibot frontend/src/lib/schemas.ts`
					},
					{
						lang: 'typescript',
						title: 'Use with SvelteKit Remote Functions and silent cookie refresh',
						code: `// src/routes/users/data.remote.ts
import { form } from '$app/server';
import { PostUsersBodySchema } from '$lib/schemas';
import { createApiClient, toFieldErrors } from '$lib/api';

const api = createApiClient({
  baseUrl: '/api',
  refreshPath: '/auth/refresh', // opt-in single-flight 401 refresh
  onAuthFailure: () => { window.location.href = '/login'; },
});

export const createUser = form(PostUsersBodySchema, async (data) => {
  try {
    return await api.postUsers(data);
  } catch (err) {
    return { fieldErrors: toFieldErrors(err) };
  }
});`
					}
				]
			},
			{
				id: 'spa-and-proxy',
				heading: 'Single-Binary SPA Hosting',
				paragraphs: [
					'Mount korent.StaticSpa("./frontend/build") after your /api routes to serve a SvelteKit, Vite, or React build from the same binary. Static assets are served directly, and unknown paths fall back to index.html for client-side routing.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Serve API routes and a built SPA together',
						code: `.routes = korent.Routes(.{
    korent.Include("/api/v1", api_routes),
    korent.StaticSpa("./frontend/build"),
}),`
					}
				]
			}
		]
	},
	{
		slug: 'deployment',
		title: 'Testing & Production Deployment',
		group: 'Operations',
		description: 'Fast in-memory TestClient, static Linux binaries, Docker scratch images, JSON logs, and graceful shutdown.',
		sections: [
			{
				id: 'testing',
				heading: 'In-Memory TestClient',
				paragraphs: [
					'korent.TestClient runs requests directly against your route handlers and middleware in memory without opening a network socket. Pass JSON bodies, custom headers, Bearer tokens, cookies, path params, and query strings.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Test a route handler in memory',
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
				heading: 'Single-Binary Release and Docker',
				paragraphs: [
					'Cross-compile a static Linux binary from macOS, Windows, or Linux and deploy it inside a tiny 10 to 15 MB FROM scratch Docker container.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Build a static Linux binary and Docker image',
						code: `zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl
docker build -t my-korent-app .
docker run -p 8080:8080 --env-file .env my-korent-app`
					}
				]
			},
			{
				id: 'observability',
				heading: 'JSON Logging, Health Probes and Graceful Shutdown',
				paragraphs: [
					'Turn on structured JSON logs with pub const std_options: std.Options = .{ .logFn = korent.jsonLogFn };. Korent mounts /health and /ready automatically, and handles SIGINT and SIGTERM so active requests finish before your beforeShutdown hooks and database pools close.'
				]
			}
		]
	}
];

export const navGroups = ['Getting Started', 'Core', 'Batteries', 'Operations'] as const;

export function getDocBySlug(slug: string): DocPage | undefined {
	return docs.find((d) => d.slug === slug);
}

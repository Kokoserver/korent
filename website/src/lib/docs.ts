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
	group: 'Getting Started' | 'HTTP & Core' | 'Data & Auth' | 'Batteries' | 'Operations';
	description: string;
	sections: DocSection[];
}

export const docs: DocPage[] = [
	// =========================================================================
	// Getting Started
	// =========================================================================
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
					'Put your app settings inside korent.Korent(.{ ... }). Each handler receives a *korent.Context with a per-request memory arena (freed automatically when the request ends), JSON and HTML response helpers, and live OpenAPI 3.1 docs at /docs.'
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
    var env = try korent.Env.loadFiles(init, &.{".env"});
    defer env.deinit();

    var app = korent.Korent(.{
        .port = env.getInt(u16, "PORT", 8080),
        .debug = env.getBool("DEBUG", true),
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
				heading: 'Built-in CLI Commands',
				paragraphs: [
					'Your compiled binary handles running the HTTP server, applying database migrations, running background workers, generating TypeScript clients, and scaffolding new projects.'
				],
				code: [
					{
						lang: 'bash',
						title: 'CLI subcommands',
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
					}
				],
				note: 'Once running, open http://127.0.0.1:8080/docs for interactive Scalar API docs, /health for liveness, and /ready for database and Redis readiness.'
			}
		]
	},
	{
		slug: 'configuration',
		title: 'Configuration & Lifecycle',
		group: 'Getting Started',
		description: 'Layered .env loading, connection URLs, AppState lifecycle hooks, and shared application state.',
		sections: [
			{
				id: 'env-loading',
				heading: 'Environment Files and Connection URLs',
				paragraphs: [
					'Use korent.Env.load(init, ".env") for a single file or korent.Env.loadFiles(init, &.{ "../../.env", ".env" }) for monorepos. Later files override earlier ones, and OS environment variables always take precedence.',
					'Helper methods include env.get(key, default), env.require(key), env.getInt(T, key, default), env.getBool(key, default), env.getAny(keys, default), and env.getAnyInt(T, keys, default). Both korent.Database and korent.Redis parse standard postgres:// and redis:// connection URLs.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Layered .env and URL-based config',
						code: `var env = try korent.Env.loadFiles(init, &.{ "../../.env", ".env" });
defer env.deinit();

var app = korent.Korent(.{
    .port = env.getInt(u16, "PORT", 8080),
    .debug = env.getBool("DEBUG", false),
    .db = korent.Database(.{
        .url = env.getAny(&.{ "DATABASE_URL", "POSTGRES_URL" }, ""),
    }),
    .redis = korent.Redis(.{
        .url = env.get("REDIS_URL", "redis://127.0.0.1:6379/0"),
    }),
    .cache = korent.RedisCacheWith(.{
        .url = env.get("CACHE_REDIS_URL", "redis://127.0.0.1:6379/1"),
    }),
});`
					}
				]
			},
			{
				id: 'lifecycle',
				heading: 'Lifecycle Hooks and Shared AppState',
				paragraphs: [
					'Pass arrays of lifecycle hooks to beforeStartup, afterStartup, and beforeShutdown (either on Config or as chainable methods on app). Each hook receives *korent.AppState.',
					'Set .auto_connect = false if you want to disable automatic DB, Redis, cache, and storage connections and manage them manually with app.connectDb(), app.connectDbWith(cfg), app.setDb(db), app.connectRedis(), app.connectCache(), and app.connectStorage(). Even with auto_connect = true, any subsystem you set in before_startup is kept as-is.',
					'Attach shared services with app.setState(T, ptr) and read them inside any route handler with ctx.appState(T). Shutdown hooks run in reverse registration order before Korent closes its own pools.'
				],
				code: [
					{
						lang: 'zig',
						title: 'beforeStartup, afterStartup, beforeShutdown and ctx.appState',
						code: `const Services = struct { mailer: Mailer };
var services: Services = undefined;

fn connectInfra(app: *korent.AppState) !void {
    _ = try app.connectDbWith(.{ .url = try fetchSecret(app.allocator, "DATABASE_URL") });
}

fn initServices(app: *korent.AppState) !void {
    services = .{ .mailer = try Mailer.init(app.allocator) };
    app.setState(Services, &services);
}

fn closeServices(app: *korent.AppState) !void {
    app.state(Services).?.mailer.deinit();
}

var app = korent.Korent(.{
    .auto_connect = false,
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
				]
			}
		]
	},

	// =========================================================================
	// HTTP & Core
	// =========================================================================
	{
		slug: 'routing',
		title: 'Routing',
		group: 'HTTP & Core',
		description: 'HTTP route builders, nested Include groups, OpenAPI tags, named routes with url_for, and multi-tenant prefixes.',
		sections: [
			{
				id: 'route-builders',
				heading: 'Route Builders and Groups',
				paragraphs: [
					'Register HTTP routes with Get, Post, Put, Patch, and Delete. Group related endpoints under a shared path prefix using Include, serve static folders with Static, and mount WebSockets with Ws.',
					'Wrap route tuples with korent.Routes(.{ ... }) so you can organize route groups in separate Zig files and import them into main.zig.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Route tree with Include and OpenAPI tags',
						code: `.routes = korent.Routes(.{
    korent.Get("/", homePage).name("home"),
    korent.Include("/api/v1/users", korent.Routes(.{
        korent.Get("", listUsers).name("index"),
        korent.Post("", createUser).name("create"),
        korent.Get("/:user_id", getUser).name("show"),
        korent.Patch("/:user_id", updateUser).name("update"),
        korent.Delete("/:user_id", deleteUser).name("delete"),
    })).tag("Users").name("users"),
    korent.Static("/static", "./public"),
    korent.Ws("/ws/:room", onChatMessage),
}),`
					},
					{
						lang: 'zig',
						title: 'Export routes from a module file',
						code: `// src/routes/posts.zig
const korent = @import("korent");
const handlers = @import("../handlers/posts.zig");

pub const routes = korent.Routes(.{
    korent.Get("", handlers.list).name("index"),
    korent.Post("", handlers.create).name("create"),
    korent.Get("/:post_id", handlers.get).name("show"),
});

// src/main.zig
const posts = @import("routes/posts.zig");

.routes = korent.Routes(.{
    korent.Include("/posts", posts.routes).tag("Posts").name("posts"),
}),`
					}
				]
			},
			{
				id: 'named-routes-and-tags',
				heading: 'Named Routes (url_for) and OpenAPI Tags',
				paragraphs: [
					'Call .name("users.show") on a route or .name("users") on an Include group (which automatically prefixes child names as users.index, users.show, and so on). Resolve named routes inside templates with {url_for("users.show", user_id=user.id, tab="posts")} or in Zig handlers with try ctx.urlFor("users.show", .{ .user_id = id }).',
					'Call .tag("Users") or .tags(&.{ "Users", "Admin" }) on any route or Include group to organize endpoints in Scalar /docs.'
				]
			},
			{
				id: 'multi-tenant',
				heading: 'Inherited Prefix Parameters and Group Guards',
				paragraphs: [
					'Path parameters declared on an Include prefix (such as /api/v1/tenants/:tenant_slug) are available to every child route via korent.Param("tenant_slug", []const u8) and to group guards via ctx.param("tenant_slug").'
				],
				code: [
					{
						lang: 'zig',
						title: 'Multi-tenant Include group with a shared Guard',
						code: `fn getProject(
    ctx: *korent.Context,
    tenant_slug: korent.Param("tenant_slug", []const u8),
    project_id: korent.Uuid,
) !korent.Result(Project) {
    const project = (try findProject(ctx.db, tenant_slug.value, project_id)) orelse {
        return .notFound("Project not found");
    };
    return .ok(project);
}

korent.Guard(requireTenantMember, korent.Include("/api/v1/tenants/:tenant_slug", korent.Routes(.{
    korent.Get("/projects/:project_id", getProject),
}))).tag("Projects")`
					}
				]
			}
		]
	},
	{
		slug: 'requests',
		title: 'Requests',
		group: 'HTTP & Core',
		description: 'Reading path params, query strings, JSON bodies, HTTP headers, multipart file uploads, and raw request data.',
		sections: [
			{
				id: 'extractors',
				heading: 'Typed Request Extractors',
				paragraphs: [
					'Declare the inputs a handler needs directly in its parameter list. Korent inspects those types at compile time, parses and validates incoming data before calling your handler, and documents them in OpenAPI.'
				],
				bullets: [
					'*korent.Context: Per-request context containing the request arena, req/res handles, DB, cache, storage, Redis, templates, and ctx.http().',
					'Positional path params: u64, i64, bool, []const u8, or korent.Uuid matched in order against :param segments. Bad formats return 400 automatically.',
					'korent.Param("name", T): Named path parameter extractor, including parameters inherited from a parent Include prefix.',
					'korent.QueryParams(T): Typed URL query string parser supporting defaults and optional ?T fields.',
					'korent.Body(T): Parses JSON and runs recursive validation (returns 400 on malformed JSON, 422 with field errors on validation failure).'
				],
				code: [
					{
						lang: 'zig',
						title: 'Path params, query params, and JSON body together',
						code: `const ListFilter = struct {
    page: usize = 1,
    per_page: usize = 20,
    q: ?[]const u8 = null,
};

fn searchTenantPosts(
    ctx: *korent.Context,
    tenant_slug: korent.Param("tenant_slug", []const u8),
    query: korent.QueryParams(ListFilter),
) !void {
    try ctx.ok(.{
        .tenant = tenant_slug.value,
        .page = query.data.page,
        .q = query.data.q,
    });
}`
					}
				]
			},
			{
				id: 'headers-raw-body',
				heading: 'Headers, Raw Body and Request Metadata',
				paragraphs: [
					'Read request headers with lowercase names via ctx.header("x-api-key") or ctx.header("user-agent"). Access the raw request body bytes with ctx.req.body() (useful for webhook HMAC signature verification), the HTTP method with ctx.req.method, and the path with ctx.req.url.path.',
					'Allocate temporary request-scoped data from ctx.arena. Korent frees the entire arena automatically after the response is written.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Inspecting headers and raw webhook body',
						code: `fn billingWebhook(ctx: *korent.Context) !void {
    const signature = ctx.header("x-webhook-signature") orelse {
        return ctx.unauthorized("Missing signature");
    };
    const raw_body = ctx.req.body() orelse return ctx.badRequest("Empty body");
    if (!verifyHmac(raw_body, signature)) return ctx.forbidden("Invalid signature");
    try ctx.ok(.{ .received = true });
}`
					}
				]
			},
			{
				id: 'multipart',
				heading: 'Multipart Form Uploads',
				paragraphs: [
					'Parse browser FormData (multipart/form-data) uploads with ctx.multipart() (default 10 MB per-file limit) or ctx.multipartWithLimit(max_bytes). Read text fields with form.field("title") and uploaded files with form.file("avatar").'
				],
				code: [
					{
						lang: 'zig',
						title: 'Handling multipart/form-data uploads',
						code: `fn uploadAvatar(ctx: *korent.Context, user: korent.AuthUser) !void {
    const form = try ctx.multipart();
    const file = form.file("avatar") orelse return ctx.badRequest("Missing 'avatar' file");
    const caption = form.field("caption") orelse "";

    const store = ctx.storage orelse return ctx.serverError("Storage not configured");
    const key = try std.fmt.allocPrint(ctx.arena, "avatars/{s}/{s}", .{ user.sub, file.filename });
    try store.put(ctx.arena, key, file.data, file.content_type);

    try ctx.created(.{ .key = key, .size = file.data.len, .caption = caption });
}`
					}
				]
			}
		]
	},
	{
		slug: 'responses',
		title: 'Responses',
		group: 'HTTP & Core',
		description: 'Typed handler returns, Result(T) for early errors, JSON/HTML helpers, status constants, dynamic dicts, and hidden fields.',
		sections: [
			{
				id: 'typed-returns',
				heading: 'Typed Return Values and Result(T)',
				paragraphs: [
					'Handlers can return Zig types directly: !User, ![]Post, !?User, !korent.Created(User), !korent.NoContent, or !korent.StatusResponse(202, T). Korent serializes the response as JSON, strips any pub const hidden fields, and uses the return type in OpenAPI and gen:ts.',
					'When a handler needs early error returns with custom messages while keeping a concrete response type for gen:ts, return !korent.Result(T). Available constructors include .ok(val), .created(val), .badRequest(msg), .unauthorized(msg), .forbidden(msg), .notFound(msg), .conflict(msg), and .fail(code, msg).'
				],
				code: [
					{
						lang: 'zig',
						title: 'Typed returns and Result(T)',
						code: `fn getMe(current: korent.CurrentUser(User)) !User {
    return current.data; // 200 OK JSON (hidden fields stripped)
}

fn createPost(ctx: *korent.Context, body: korent.Body(CreatePost)) !korent.Created(Post) {
    const post = try savePost(ctx, body.data);
    return .{ .data = post }; // 201 Created JSON
}

fn getPost(ctx: *korent.Context, post_id: korent.Uuid) !korent.Result(Post) {
    const post = (try korent.Model(Post).findById(ctx.db, post_id)) orelse {
        return .notFound("Post not found");
    };
    return .ok(post);
}

fn deletePost(ctx: *korent.Context, post_id: korent.Uuid) !korent.NoContent {
    _ = try korent.Model(Post).deleteById(ctx.db, post_id);
    return .{}; // 204 No Content
}`
					}
				]
			},
			{
				id: 'context-helpers',
				heading: 'JSON, HTML, Error Helpers and Status Constants',
				paragraphs: [
					'In !void handlers, write responses using ctx.ok(val), ctx.created(val), ctx.status(code, val), ctx.noContent(), ctx.html(body), ctx.htmlStatus(code, body), or ctx.render(template, data).',
					'Error helpers send a uniform { "detail": "..." } JSON payload: ctx.badRequest, ctx.unauthorized, ctx.forbidden, ctx.notFound, ctx.conflict, ctx.serverError, and ctx.err(code, msg). Pass null to fall back to the standard HTTP reason phrase.',
					'Set custom response headers via ctx.res.header("Cache-Control", "public, max-age=60"), and build dynamic JSON maps at runtime using ctx.dict().'
				],
				code: [
					{
						lang: 'zig',
						title: 'Status constants, errors, HTML and ctx.dict()',
						code: `const s = korent.status;

fn healthSummary(ctx: *korent.Context) !void {
    ctx.res.header("Cache-Control", "no-store");

    var d = ctx.dict();
    try d.put("service", "korent");
    try d.put("healthy", true);
    try ctx.status(s.HTTP_200_OK, d);
}

fn plainHtml(ctx: *korent.Context) !void {
    ctx.html("<h1>Hello from Korent</h1>");
}`
					}
				]
			}
		]
	},
	{
		slug: 'cookies',
		title: 'Cookies',
		group: 'HTTP & Core',
		description: 'Reading, setting, and expiring secure HttpOnly cookies and managing browser session cookies.',
		sections: [
			{
				id: 'reading-setting',
				heading: 'Reading, Setting and Clearing Cookies',
				paragraphs: [
					'Read an incoming cookie by name with ctx.cookie("theme"). Set response cookies with ctx.setCookie(name, value, opts), which defaults to HttpOnly = true, Secure = true, SameSite = .lax, and Path = "/".',
					'Expire cookies with ctx.clearCookie("name") (uses default attributes) or ctx.clearCookieOpts("name", .{ .path = "/api/v1/auth", .same_site = .lax }) when you need to match a custom path or SameSite policy.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Read, set, and clear cookies',
						code: `fn updateTheme(ctx: *korent.Context) !void {
    const current = ctx.cookie("theme") orelse "light";

    try ctx.setCookie("theme", "dark", .{
        .path = "/",
        .max_age = 60 * 60 * 24 * 30,
        .http_only = false,
        .secure = !ctx.debug,
        .same_site = .lax,
    });

    try ctx.clearCookieOpts("oauth_state", .{ .path = "/api/v1/auth" });
    try ctx.ok(.{ .previous = current, .theme = "dark" });
}`
					}
				]
			},
			{
				id: 'auth-cookies',
				heading: 'HttpOnly Session and Refresh Cookies',
				paragraphs: [
					'When Config.auth is enabled, Korent provides one-call auth cookie helpers that automatically respect AuthConfig.cookie_name (default korent_session), refresh_cookie_name (default korent_refresh), cookie_path, cookie_same_site, and auto-resolved cookie_secure (true in production, false in debug mode).',
					'Use ctx.setAuthCookies(sub, role) (or setAuthCookiesWithPermissions) on login, ctx.verifyRefreshCookie() on token refresh, and ctx.clearAuthCookies() on logout.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Cookie-based login, refresh and logout',
						code: `fn login(ctx: *korent.Context, body: korent.Body(LoginReq)) !User {
    const user = try verifyCredentials(ctx, body.data);
    _ = try ctx.setAuthCookies(user.id_str, user.role);
    return user;
}

fn refresh(ctx: *korent.Context) !struct { ok: bool } {
    const claims = ctx.verifyRefreshCookie() catch return error.Unauthorized;
    _ = try ctx.setAuthCookie(claims.sub, claims.role);
    return .{ .ok = true };
}

fn logout(ctx: *korent.Context) !korent.NoContent {
    try ctx.clearAuthCookies();
    return .{};
}`
					}
				]
			}
		]
	},
	{
		slug: 'middleware',
		title: 'Middleware & Security',
		group: 'HTTP & Core',
		description: 'Global middleware, per-route and group Guards, CORS, runtime CSRF protection, security headers, and rate limiting.',
		sections: [
			{
				id: 'custom-middleware',
				heading: 'Global Middleware and Route Guards',
				paragraphs: [
					'A middleware function has the signature fn (ctx: *korent.Context) anyerror!bool. Return true to continue to the next middleware or handler, or write a response and return false to stop the request.',
					'Register global middleware in Config.middleware, or wrap individual routes and entire Include groups with korent.Guard(mw, route).'
				],
				code: [
					{
						lang: 'zig',
						title: 'Per-route and group Guard middleware',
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
					}
				]
			},
			{
				id: 'cors-csrf-headers',
				heading: 'CORS, Runtime CSRF, Security Headers and Rate Limiting',
				paragraphs: [
					'Every response automatically receives a sanitized X-Request-ID and baseline security headers (X-Content-Type-Options: nosniff, X-Frame-Options: DENY, Referrer-Policy: strict-origin-when-cross-origin, plus Strict-Transport-Security when debug is false). Add korent.securityHeaders(.{ ... }) in Config.middleware to customize headers or set a Content-Security-Policy.',
					'Enable runtime CSRF protection with Config.csrf = korent.Csrf(.{ ... }). It inherits CorsConfig.allow_origins when allowed_origins is empty, allows same-host requests by default so Scalar /docs Try It works, and lets you skip webhook paths via exempt_prefixes.',
					'Redis rate limiting counts requests per TCP peer IP in a fixed window and fails closed with 503 if Redis is unavailable.'
				],
				code: [
					{
						lang: 'zig',
						title: 'CORS, CSRF, securityHeaders and rate limiting',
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
			}
		]
	},
	{
		slug: 'validation',
		title: 'Validation',
		group: 'HTTP & Core',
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
		slug: 'http-client',
		title: 'HTTP Client',
		group: 'HTTP & Core',
		description: 'Call external REST APIs, webhooks, and OAuth endpoints with ctx.http() and korent.http.',
		sections: [
			{
				id: 'ctx-http',
				heading: 'Outbound Requests Inside Handlers',
				paragraphs: [
					'Call ctx.http() inside any handler to get an arena-backed HTTP client with no std.http.Client boilerplate. Chain .withBaseUrl(...), .withBearer(...), and .withHeaders(...) to call payment gateways, email providers, AI APIs, or webhooks.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Calling a third-party JSON API',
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
					}
				]
			},
			{
				id: 'one-shot',
				heading: 'One-Shot Requests and Form Data',
				paragraphs: [
					'Outside handlers (in background workers or CLI scripts), use korent.http.get, post, put, patch, delete, postJson, putJson, and patchJson. Pass .form for application/x-www-form-urlencoded bodies and .basic_auth for Basic authentication.'
				],
				code: [
					{
						lang: 'zig',
						title: 'One-shot form POST with Basic Auth',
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

	// =========================================================================
	// Data & Auth
	// =========================================================================
	{
		slug: 'orm',
		title: 'Models, ORM & Migrations',
		group: 'Data & Auth',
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
						title: 'Paginated query, bulk helpers, upsert and transactions',
						code: `const q = try korent.Query(Notification).fromDatabase(ctx.db);
const page = try q.orderBy(.created_at, .desc).paginate("tenant_id = $1", .{tenant_id}, 1, 20);

const unread = try q.count("tenant_id = $1 AND is_read = $2", .{ tenant_id, false });
const marked = try q.updateWhere(.{ .is_read = true }, "tenant_id = $1 AND is_read = $2", .{ tenant_id, false });
const removed = try q.deleteWhere("tenant_id = $1 AND is_read = $2", .{ tenant_id, true });

// Atomic UPSERT:
const saved = try korent.Model(Setting).upsert(ctx.db, setting, &.{ .tenant_id, .key });

// Atomic transaction:
const TransferCtx = struct { from_id: korent.Uuid, to_id: korent.Uuid, amount: i64 };
try korent.transaction(ctx.db.?.database, TransferCtx{ .from_id = a, .to_id = b, .amount = 100 }, struct {
    fn run(tx: korent.Db, t: TransferCtx) !void {
        _ = try tx.exec("UPDATE accounts SET balance = balance - $1 WHERE id = $2", &.{ korent.DbValue.from(t.amount), korent.DbValue.from(t.from_id) });
        _ = try tx.exec("UPDATE accounts SET balance = balance + $1 WHERE id = $2", &.{ korent.DbValue.from(t.amount), korent.DbValue.from(t.to_id) });
    }
}.run);`
					}
				]
			}
		]
	},
	{
		slug: 'auth',
		title: 'Authentication',
		group: 'Data & Auth',
		description: 'Argon2id passwords, HS256 JWTs, role and permission guards, CurrentUser(User), Redis revocation, and OAuth2 PKCE.',
		sections: [
			{
				id: 'passwords-jwt',
				heading: 'Passwords and JWT Tokens',
				paragraphs: [
					'Korent hashes passwords with Argon2id and signs HS256 JWTs using constant-time verification. At startup, Korent rejects JWT secrets shorter than 32 bytes so weak keys never reach production.'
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
				heading: 'Auth Extractors, Roles, Permissions and Revocation',
				paragraphs: [
					'Add AuthUser, RequireRole("admin"), RequirePermission("posts:write"), or CurrentUser(User) to any handler. All extractors accept either Authorization: Bearer <jwt> or the HttpOnly session cookie.',
					'Install korent.loadUser(User) in global middleware to hydrate ctx.user(User) once per request (public routes receive null, and Kora templates automatically receive user and is_authenticated). When Redis is configured, call ctx.revokeToken(jti, ttl) on logout; revocation checks fail closed with 503 if Redis is unreachable.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Role/permission guards, CurrentUser and revocation',
						code: `_ = try ctx.setAuthCookieWithPermissions(user_id, "editor", &.{ "posts:write", "posts:publish" });

fn adminStats(ctx: *korent.Context, admin: korent.RequireRole("admin")) !void {
    try ctx.ok(.{ .admin_id = admin.sub });
}

fn publishPost(ctx: *korent.Context, editor: korent.RequirePermission("posts:publish")) !void {
    try ctx.ok(.{ .publisher = editor.sub });
}

fn dashboard(current: korent.CurrentUser(User)) !User {
    return current.data;
}

fn logout(ctx: *korent.Context, user: korent.AuthUser) !korent.NoContent {
    if (user.jti) |jti| try ctx.revokeToken(jti, 3600);
    try ctx.clearAuthCookies();
    return .{};
}`
					}
				],
				note: 'A valid JWT proves who the user is, not what they own. Always check object ownership or tenant membership inside your handlers.'
			},
			{
				id: 'oauth2-pkce',
				heading: 'OAuth2 / OIDC PKCE (Google, GitHub and Custom)',
				paragraphs: [
					'korent.oauth2 includes S256 PKCE helpers and presets for Google and GitHub (plus any custom OIDC Provider) so you do not have to hand-roll OAuth flows.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Start Google login and exchange the callback code',
						code: `const pkce = korent.oauth2.generatePkce(ctx.io);
const state = korent.oauth2.generateState(ctx.io);
const redirect_url = try korent.oauth2.authorizationUrl(ctx.arena, korent.oauth2.google, .{
    .client_id = google_client_id,
    .redirect_uri = "https://app.example.com/api/auth/google/callback",
    .state = &state,
    .code_challenge = &pkce.challenge,
});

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

	// =========================================================================
	// Batteries
	// =========================================================================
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
					'Use @include("partials/footer.html") for a partial. Includes use the same filename resolution as ctx.render, so a .html path can resolve its .kora.html file. Components receive only declared attributes and built-in template defaults; their slots render in the caller\'s lexical scope.'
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
				heading: 'Syntax, Escaping, and Automatic Context',
				paragraphs: [
					'Every ctx.render and ctx.renderToString call automatically injects user (loaded via ctx.setUser, korent.loadUser, or CurrentUser, with pub const hidden fields like password_hash stripped), is_authenticated, and request (request.path and request.method). Any explicit field you pass in ctx.render overrides these defaults.',
					'Give routes names with .name("users.show") or group names with Include("/users", ...).name("users"), then link to them inside templates with {url_for("users.show", user_id=user.id, tab="posts")} or in Zig with try ctx.urlFor("users.show", .{ .user_id = id }).',
					'Use {expression} for HTML-escaped output and {! expression !} only when raw output is intentional. Undefined variables fail with an error. @set updates the nearest existing lexical binding, including from inside a loop; new names stay local to the current scope.',
					'Control flow uses @if (condition) { ... } @else { ... } and @for (item in items) { ... }; control-only lines automatically lose their indentation and trailing newline. Comments use @* ... *@. Write @@ for a literal @ and {{ or }} for literal braces, including braces in inline CSS and JavaScript. Use @raw { ... } for a larger block of literal CSS or JavaScript.',
					'Built-in filters: title, capitalize, lower, upper, trim, urlencode, escape (or e), safe, default (or d), length (or count), join, replace, truncate, first, last, reverse, abs, int, string, and json (or tojson).'
				],
				code: [
					{
						lang: 'html',
						title: 'Using automatic user context, control flow, and url_for in a navbar',
						code: `<nav>
  <a href="{url_for('users.index')}" class="@if (request.path == url_for('users.index')) { active }">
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
		slug: 'storage',
		title: 'File Storage',
		group: 'Batteries',
		description: 'Local disk storage with path-traversal protection and pure-Zig SigV4 S3 / R2 / MinIO object storage with presigned URLs.',
		sections: [
			{
				id: 'local-and-s3',
				heading: 'Local Disk and S3-Compatible Storage',
				paragraphs: [
					'Use korent.LocalStorage(.{ .dir = "./uploads" }) during development and swap to korent.S3(.{ ... }) for AWS S3, Cloudflare R2, MinIO, or Contabo in production with one config line.',
					'LocalStorage automatically blocks path traversal (.., leading slashes, backslashes, and control bytes) with error.InvalidStorageKey.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Direct put/get and S3 presigned URLs for browser uploads',
						code: `const store = ctx.storage orelse return ctx.serverError("Storage not configured");
try store.put(ctx.arena, "avatars/u1.png", bytes, "image/png");
const downloaded = try store.get(ctx.arena, "avatars/u1.png");
try store.delete(ctx.arena, "avatars/u1.png");

// Presigned PUT/GET URLs for direct browser-to-S3/R2 uploads (up to 7 days):
const upload_url = try store.presignPut(ctx.arena, "uploads/u1/video.mp4", 300);
const strict_put = try store.presignPutWithContentType(ctx.arena, "uploads/u1/pic.webp", "image/webp", 300);
const download_url = try store.presignGet(ctx.arena, "uploads/u1/video.mp4", 300);
const cdn_url = try store.publicUrl(ctx.arena, "uploads/u1/pic.webp");`
					}
				]
			}
		]
	},
	{
		slug: 'caching',
		title: 'Caching',
		group: 'Batteries',
		description: 'Unified ctx.cache API backed by an in-memory TTL store, shared Redis, or a dedicated cache Redis instance.',
		sections: [
			{
				id: 'cache-backends',
				heading: 'In-Memory TTL and Dedicated Redis Cache',
				paragraphs: [
					'Pick korent.MemoryCache(.{ .max_entries = 4096 }) for single-node apps, korent.RedisCache() to reuse Config.redis, or korent.RedisCacheWith(.{ .url = "redis://cache-host:6379/1" }) to give your cache its own Redis server or database index separate from background workers.',
					'Use cache.get, cache.set, cache.delete, or cache.getOrSet(T, ...) for one-line typed JSON cache-aside loading.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Configure Cache and use getOrSet(T)',
						code: `// In Korent(.{ ... }):
.cache = korent.MemoryCache(.{ .max_entries = 4096 }),
// Reuse worker Redis:        .cache = korent.RedisCache(),
// Dedicated cache Redis/DB:  .cache = korent.RedisCacheWith(.{ .url = env.get("CACHE_REDIS_URL", "redis://127.0.0.1:6379/1") }),

// Inside a handler:
const cache = ctx.cache orelse return ctx.serverError(null);
const stats = try cache.getOrSet(Stats, ctx.arena, "dashboard:stats", 60, ctx, loadStats);`
					}
				]
			}
		]
	},
	{
		slug: 'jobs',
		title: 'Background Jobs & Workers',
		group: 'Batteries',
		description: 'Redis-backed multi-queue background job processing inside the same compiled binary.',
		sections: [
			{
				id: 'workers',
				heading: 'Enqueuing and Processing Jobs',
				paragraphs: [
					'Push any Zig struct as JSON to a Redis queue from a route handler via ctx.jobs. Register one or more queue handlers with korent.Workers and run your binary with -- worker to process jobs in the background.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Multiple queues and worker handlers',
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
			}
		]
	},
	{
		slug: 'realtime',
		title: 'Realtime (WebSockets, SSE & Calls)',
		group: 'Batteries',
		description: 'Room-based WebSockets, Server-Sent Events streams, and LiveKit audio/video calls with recording.',
		sections: [
			{
				id: 'ws-sse',
				heading: 'WebSocket Rooms and Server-Sent Events',
				paragraphs: [
					'Mount room-based WebSockets with korent.Ws("/ws/:room", onMessage), or stream live updates over HTTP with ctx.sseStream() and ctx.sendSse(&stream).'
				],
				code: [
					{
						lang: 'zig',
						title: 'WebSockets and SSE',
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

fn livekitWebhook(ctx: *korent.Context) !struct { received: []const u8 } {
    const ev = ctx.verifyLivekitWebhook() catch return error.Unauthorized;
    return .{ .received = ev.event };
}`
					}
				]
			}
		]
	},
	{
		slug: 'frontend',
		title: 'TypeScript, Valibot & SPA',
		group: 'Batteries',
		description: 'Generate TypeScript API clients and Valibot schemas straight from your Zig routes, plus single-binary SPA hosting.',
		sections: [
			{
				id: 'ts-and-valibot',
				heading: 'TypeScript Client and Valibot Schemas',
				paragraphs: [
					'Run gen:ts and gen:valibot to generate a zero-dependency TypeScript API client and Valibot v1 schemas straight from your Zig routes, validation fields, and handler return types.',
					'During development, run korent dev --ts ... --valibot ... to rebuild your backend on save and keep your frontend files updated automatically.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Generate once or watch in dev mode',
						code: `zig build run -- gen:ts frontend/src/lib/api.ts
zig build run -- gen:valibot frontend/src/lib/schemas.ts

korent dev --ts frontend/src/lib/api.ts --valibot frontend/src/lib/schemas.ts`
					},
					{
						lang: 'typescript',
						title: 'Using the generated client with silent cookie refresh',
						code: `import { form } from '$app/server';
import { PostUsersBodySchema } from '$lib/schemas';
import { createApiClient, toFieldErrors } from '$lib/api';

const api = createApiClient({
  baseUrl: '/api',
  refreshPath: '/auth/refresh',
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
				id: 'spa-hosting',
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

	// =========================================================================
	// Operations
	// =========================================================================
	{
		slug: 'testing',
		title: 'Testing',
		group: 'Operations',
		description: 'Fast in-memory integration testing with korent.TestClient across routes, middleware, auth, cookies, and templates.',
		sections: [
			{
				id: 'test-client',
				heading: 'In-Memory TestClient',
				paragraphs: [
					'korent.TestClient dispatches requests directly against your route handlers, extractors, and middleware in memory without opening a TCP socket. Pass JSON bodies, arbitrary headers, Bearer tokens, cookies, path params, and query strings.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Testing a route with headers, params, and auth',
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
			}
		]
	},
	{
		slug: 'deployment',
		title: 'Deployment & Observability',
		group: 'Operations',
		description: 'Static Linux binaries, Docker scratch images, JSON logs, health probes, and graceful shutdown.',
		sections: [
			{
				id: 'production-build',
				heading: 'Single-Binary Release and Docker',
				paragraphs: [
					'Cross-compile a static Linux binary from macOS, Windows, or Linux and deploy it inside a 10 to 15 MB FROM scratch Docker container.'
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

export const navGroups = ['Getting Started', 'HTTP & Core', 'Data & Auth', 'Batteries', 'Operations'] as const;

export function getDocBySlug(slug: string): DocPage | undefined {
	return docs.find((d) => d.slug === slug);
}

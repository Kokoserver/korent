import type { DocPage } from './types';

export const dataAuthDocs: DocPage[] = [
	{
		slug: 'orm',
		title: 'Models, ORM & Migrations',
		group: 'Data & Authentication',
		description:
			'Define PostgreSQL tables as Zig structs, run auto-migrations or Blueprint migrations, hide sensitive columns, batch-load relations without N+1 queries, and execute atomic transactions.',
		sections: [
			{
				id: 'models-and-migrations',
				heading: 'Define Models & Auto-Migrations',
				paragraphs: [
					'A Korent model is a standard Zig struct with a `pub const table_name` and field types from `korent.models`. Register your models with `korent.autoMigration` and apply them via `zig build run -- migrate`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Define User and Post models with auto-migration',
						code: `const korent = @import("korent");
const m = korent.models;

pub const User = struct {
    pub const table_name = "users";
    pub const hidden = &.{"password_hash"};

    id: m.UuidField(.{ .primary_key = true }),
    username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
    email: m.EmailField(.{ .unique = true }),
    password_hash: m.TextField(.{}),
    role: m.CharField(.{ .max_len = 24, .default = "member" }),
    created_at: m.TimestampField(.{ .auto_now_add = true }),
};

pub const Post = struct {
    pub const table_name = "posts";

    id: m.UuidField(.{ .primary_key = true }),
    author_id: m.ForeignKey(User, .{ .on_delete = .cascade }),
    title: m.CharField(.{ .max_len = 200 }),
    body: m.TextField(.{}),
    published: m.BoolField(.{ .default = false }),
    created_at: m.TimestampField(.{ .auto_now_add = true }),
};

// Register in Config:
.migrations = korent.Migrations(.{
    korent.autoMigration("0001_initial", &.{ User, Post }),
}),`
					}
				],
				callouts: [
					{
						kind: 'info',
						title: 'Automatic `hidden` column stripping',
						body: 'Columns listed in `pub const hidden = &.{"password_hash"}` are automatically omitted whenever a `User` is serialized to JSON or injected into Kora templates — preventing accidental credential leaks.'
					}
				]
			},
			{
				id: 'crud-and-relations',
				heading: 'CRUD, Hidden Columns & N+1-Free Relations',
				paragraphs: [
					'Use `korent.Model(T)` for typed CRUD operations. In `Model(T).create(ctx.db, .{ ... })`, you can omit nullable (`?T`), Zig-defaulted, `.default = ...`, and `auto_now_add = true` fields.',
					'When you need to read a hidden column internally (such as verifying `password_hash` during login), call `.withHidden()`. To load foreign-key relations in a single batched query without N+1 round-trips, use `.includeAll()`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Create, fetch, login with hidden column, and batch-load relations',
						code: `// 1. Create a record (role & created_at use defaults automatically)
const user = try korent.Model(User).create(ctx.db, .{
    .id = korent.Uuid.v4(),
    .username = "ada",
    .email = "ada@example.com",
    .password_hash = hash,
});

// 2. Fetch by ID
const found = try korent.Model(User).findById(ctx.db, user.id);

// 3. Read hidden password_hash during login
const auth_user = try korent.Model(User)
    .withHidden()
    .findBy(ctx.db, "email", "ada@example.com");

// 4. Batch-load relations in ONE query (no N+1!)
const posts = try korent.Model(Post)
    .includeAll()
    .findAll(ctx.db);`
					}
				]
			},
			{
				id: 'indexes',
				heading: 'Composite, Partial & Functional Indexes',
				paragraphs: [
					'Add `.index = true` on individual fields, or declare `pub const indexes` on your model struct for composite, unique, partial (`WHERE`), or functional PostgreSQL indexes.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Declarative indexes on a multi-tenant model',
						code: `pub const WorkspaceDoc = struct {
    pub const table_name = "workspace_docs";
    pub const indexes = &[_]korent.Index{
        .{
            .columns = &.{ "tenant_id", "slug" },
            .unique = true,
            .where = "deleted_at IS NULL",
        },
        .{
            .expressions = &.{"lower(title)"},
        },
    };

    id: m.UuidField(.{ .primary_key = true }),
    tenant_id: m.UuidField(.{ .index = true }),
    slug: m.CharField(.{ .max_len = 120 }),
    title: m.CharField(.{ .max_len = 200 }),
    priority: m.SmallIntField(.{ .default = 0 }),
    deleted_at: ?m.TimestampField(.{}) = null,
};`
					}
				]
			},
			{
				id: 'pagination-bulk-tx',
				heading: 'Pagination, Upserts, Bulk Writes & Transactions',
				paragraphs: [
					'`korent.Query(T)` provides fluent filtering, sorting, offset pagination (`korent.Page(T)`), and bulk `count`, `updateWhere`, and `deleteWhere`. Wrap multi-statement writes in `korent.transaction` for automatic commit/rollback.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Paginated queries, bulk operations, upserts, and transactions',
						code: `// Paginated query
const page = try korent.Query(Post)
    .where("published", true)
    .orderBy("created_at", .desc)
    .paginate(ctx.db, 1, 20);

// Bulk count, update, delete
const draft_count = try korent.Query(Post).where("published", false).count(ctx.db);
_ = try korent.Query(Post).where("author_id", user_id).updateWhere(ctx.db, .{ .published = true });
_ = try korent.Query(Post).where("published", false).deleteWhere(ctx.db);

// Upsert on conflict columns
_ = try korent.Model(User).upsert(ctx.db, new_user, &.{"email"});

// Atomic transaction
try korent.transaction(ctx.db, struct {
    pub fn run(tx: korent.RequestDatabase) !void {
        _ = try korent.Model(User).create(tx, ...);
        _ = try korent.Model(Post).create(tx, ...);
    }
}.run);`
					}
				]
			}
		]
	},
	{
		slug: 'auth',
		title: 'Authentication & OAuth2',
		group: 'Data & Authentication',
		description:
			'Hash passwords with Argon2id, issue HS256 JWTs or HttpOnly session cookies, guard routes with `AuthUser`/`RequireRole`/`CurrentUser(User)`, revoke tokens via Redis, and add Google/GitHub OAuth2 PKCE.',
		sections: [
			{
				id: 'auth-config',
				heading: 'Configure Authentication',
				paragraphs: [
					'Enable `Config.auth = korent.Auth(.{ ... })` with a random secret of **at least 32 bytes** (enforced at startup). By default, Korent accepts tokens from **either** the `Authorization: Bearer <token>` header or the `korent_session` HttpOnly cookie.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Generate a strong JWT_SECRET',
						code: `openssl rand -base64 48`
					},
					{
						lang: 'zig',
						title: 'Enable Auth in Config',
						code: `.auth = korent.Auth(.{
    .jwt_secret = env.get("JWT_SECRET", ""),
    .token_ttl_seconds = 3600,
    .refresh_ttl_seconds = 60 * 60 * 24 * 7,
    .cookie_name = "korent_session", // Set to null for Bearer-only APIs
    .cookie_same_site = .lax,
}),`
					}
				],
				table: {
					headers: ['`AuthConfig` Field', 'Default', 'Description'],
					rows: [
						['`jwt_secret`', 'Required (≥32 bytes)', 'HS256 signing key. Startup fails with `WeakJwtSecret` if shorter.'],
						['`token_ttl_seconds`', '`3600`', 'Access token lifetime in seconds (1 hour).'],
						['`refresh_ttl_seconds`', '`604800`', 'Refresh token lifetime in seconds (7 days).'],
						['`cookie_name`', `\`"korent_session"\``, 'Cookie checked by auth extractors; set `null` for Bearer-only.'],
						['`refresh_cookie_name`', `\`"korent_refresh"\``, 'Cookie used by `setRefreshCookie` / `verifyRefreshCookie`.'],
						['`cookie_secure`', '`null` (auto)', '`true` in production, `false` when `Config.debug == true`.'],
						['`cookie_same_site`', '`.lax`', '`.strict`, `.lax`, or `.none`.']
					]
				}
			},
			{
				id: 'passwords-and-jwt',
				heading: 'Argon2id Passwords & JWT Tokens',
				paragraphs: [
					'Use `korent.password.hash` and `korent.password.verify` for memory-hard Argon2id password hashing, and `ctx.signToken` / `ctx.setAuthCookies` to issue tokens.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Register and login handlers',
						code: `// Hash a password on signup
const hash = try korent.password.hash(ctx.arena, input.password.value);

// Verify on login
const valid = try korent.password.verify(ctx.arena, input.password.value, user.password_hash);
if (!valid) return ctx.unauthorized("Invalid email or password");

// Option A: Return Bearer JWT (mobile / SPA token auth)
const token = try ctx.signToken(user.id.toString(), user.role);
try ctx.ok(.{ .access_token = token, .token_type = "bearer" });

// Option B: Issue HttpOnly session + refresh cookies (browser apps)
_ = try ctx.setAuthCookies(user.id.toString(), user.role);`
					}
				]
			},
			{
				id: 'auth-extractors',
				heading: 'Auth Extractors, Roles, Permissions & Revocation',
				paragraphs: [
					'Protect any route simply by adding an auth extractor to the handler parameters. Korent verifies the JWT signature, checks expiration and Redis revocation status, returns `401`/`403` automatically, and adds a lock icon in `/docs`.'
				],
				table: {
					headers: ['Extractor', 'Requirement', 'What You Receive'],
					rows: [
						['`korent.AuthUser`', 'Valid JWT (Bearer or cookie)', '`user.sub`, `user.role`, `user.jti`, `user.permissions`'],
						['`korent.RequireRole("admin")`', 'Valid JWT with matching role', 'Same claims; returns `403 Forbidden` if role differs'],
						['`korent.RequirePermission("billing:write")`', 'Valid JWT containing permission', 'Same claims; returns `403 Forbidden` if missing'],
						['`korent.CurrentUser(User)`', 'Valid JWT + DB row exists', 'Full loaded `User` model from `ctx.db` (and auto-injected into Kora templates)']
					]
				},
				code: [
					{
						lang: 'zig',
						title: 'Role guards, CurrentUser(User), and Redis logout revocation',
						code: `fn getProfile(_: *korent.Context, current: korent.CurrentUser(User)) !User {
    return current.user;
}

fn adminStats(ctx: *korent.Context, _: korent.RequireRole("admin")) !void {
    try ctx.ok(.{ .active_users = 1280 });
}

fn logout(ctx: *korent.Context, user: korent.AuthUser) !void {
    // Revoke token JTI in Redis until its expiration
    if (user.jti) |jti| {
        try ctx.revokeToken(jti, 3600);
    }
    try ctx.clearAuthCookies();
    ctx.noContent();
}`
					}
				]
			},
			{
				id: 'oauth2-pkce',
				heading: 'OAuth2 / OIDC PKCE (Google, GitHub & Custom)',
				paragraphs: [
					'`korent.oauth2` implements S256 PKCE out of the box with presets for `oauth2.google` and `oauth2.github`, plus custom OIDC providers.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Start Google login and exchange the callback code',
						code: `const oauth2 = korent.oauth2;

fn googleStart(ctx: *korent.Context) !void {
    const pkce = try oauth2.generatePkce(ctx.arena);
    const state = try oauth2.generateState(ctx.arena);

    try ctx.setCookie("oauth_state", state, .{ .path = "/", .max_age = 600, .http_only = true });
    try ctx.setCookie("oauth_verifier", pkce.verifier, .{ .path = "/", .max_age = 600, .http_only = true });

    const provider = oauth2.google(.{
        .client_id = google_client_id,
        .client_secret = google_client_secret,
        .redirect_uri = "https://api.example.com/auth/google/callback",
    });
    const url = try oauth2.authorizationUrl(ctx.arena, provider, state, pkce.challenge);
    ctx.redirect(url);
}

fn googleCallback(ctx: *korent.Context, q: korent.QueryParams(CallbackQuery)) !void {
    const expected_state = ctx.cookie("oauth_state") orelse return ctx.badRequest("Missing state");
    const verifier = ctx.cookie("oauth_verifier") orelse return ctx.badRequest("Missing verifier");
    if (!std.mem.eql(u8, expected_state, q.value.state)) {
        return ctx.unauthorized("Invalid OAuth state");
    }

    const token_res = try oauth2.exchangeCode(ctx.io, ctx.arena, provider, q.value.code, verifier);
    // Upsert user using token_res.access_token / id_token, then setAuthCookies(...)
    _ = token_res;
    ctx.redirectSeeOther("/dashboard");
}`
					}
				]
			}
		]
	}
];

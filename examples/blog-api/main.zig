const std = @import("std");
const korent = @import("korent");
const v = korent.validation;
const m = korent.models;

pub const std_options: std.Options = .{
    .logFn = korent.jsonLogFn,
};

// ============================================================================
// Models (auto-DDL + partial/functional indexes + hidden fields)
// ============================================================================

const User = struct {
    pub const table_name = "users";
    pub const hidden = &.{"password_hash"};

    id: m.UuidField(.{ .primary_key = true }),
    username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
    email: m.EmailField(.{ .unique = true }),
    password_hash: m.TextField(.{}),
    is_active: m.BoolField(.{ .default = true }),
    created_at: m.TimestampField(.{ .auto_now_add = true }),
};

const Post = struct {
    pub const table_name = "posts";
    pub const indexes = &[_]korent.Index{
        .{ .columns = &.{ "user_id", "slug" }, .unique = true },
    };

    id: m.UuidField(.{ .primary_key = true }),
    user_id: m.ForeignKey(User, .{ .on_delete = .cascade, .index = true }),
    title: m.CharField(.{ .min_len = 3, .max_len = 200 }),
    slug: m.CharField(.{ .min_len = 2, .max_len = 120, .unique = true }),
    body: m.TextField(.{}),
    published: m.BoolField(.{ .default = true }),
    created_at: m.TimestampField(.{ .auto_now_add = true }),
};

// ============================================================================
// Shared Application State & Lifecycle Hooks
// ============================================================================

const BlogServices = struct {
    site_name: []const u8,
    webhook_url: []const u8,
};

var blog_services = BlogServices{
    .site_name = "Korent Blog",
    .webhook_url = "",
};

fn setupInfra(app: *korent.AppState) !void {
    // Runs BEFORE Korent auto-connects. You can also set `.auto_connect = false`
    // and call `app.connectDb()`, `app.connectRedis()`, `app.connectCache()` yourself.
    app.setState(BlogServices, &blog_services);
}

fn onReady(app: *korent.AppState) !void {
    const svc = app.state(BlogServices).?;
    std.log.info("{s} subsystems initialized (db={}, cache={}, jobs={})", .{
        svc.site_name,
        app.db != null,
        app.cache != null,
        app.jobs != null,
    });
}

fn onShutdown(app: *korent.AppState) !void {
    if (app.state(BlogServices)) |svc| {
        std.log.info("Flushing telemetry and shutting down {s}", .{svc.site_name});
    }
}

// ============================================================================
// Request & Response Schemas
// ============================================================================

const RegisterReq = struct {
    username: v.StringField(.{ .min_len = 3, .max_len = 30, .alphanumeric = true }),
    email: v.EmailField,
    password: v.PasswordField(.{ .min_len = 8 }),
};

const LoginReq = struct {
    email: v.EmailField,
    password: v.StringField(.{ .min_len = 1, .max_len = 128 }),
};

const CreatePostReq = struct {
    title: v.StringField(.{ .min_len = 3, .max_len = 200, .not_blank = true }),
    slug: v.SlugField(.{ .min_len = 2, .max_len = 120 }),
    body: v.StringField(.{ .min_len = 1, .max_len = 50_000 }),
    published: bool = true,
};

const UpdatePostReq = struct {
    title: v.StringField(.{ .min_len = 3, .max_len = 200, .not_blank = true }),
    body: v.StringField(.{ .min_len = 1, .max_len = 50_000 }),
};

const AuthResponse = struct {
    access_token: []const u8,
    token_type: []const u8,
};

const PostCreatedJob = struct {
    post_id: korent.Uuid,
    author_id: []const u8,
    title: []const u8,
};

// ============================================================================
// Auth Handlers (HttpOnly cookies + Bearer JWT + Kora welcome email render)
// ============================================================================

fn register(ctx: *korent.Context, body: korent.Body(RegisterReq)) !korent.Result(AuthResponse) {
    if (try korent.Model(User).findBy(ctx.db, .email, body.data.email.value)) |_| {
        return .conflict("Email already registered");
    }

    const hash = try korent.password.hash(ctx.arena, ctx.io, body.data.password.value);
    const id = korent.Uuid.v4(ctx.io);

    // Omitted DB-defaulted fields (`is_active`, `created_at`) are filled automatically by Postgres.
    const user = try korent.Model(User).create(ctx.db, .{
        .id = id,
        .username = body.data.username.value,
        .email = body.data.email.value,
        .password_hash = hash,
    });

    // Render Kora welcome email HTML using a nested component tree and slots.
    if (ctx.templates != null) {
        const svc = ctx.appState(BlogServices);
        const email_html = ctx.renderToString("emails/welcome.html", .{
            .site_name = if (svc) |s| s.site_name else "Korent Blog",
            .username = user.username.value,
            .dashboard_url = "https://blog.example.com/dashboard",
        }) catch "";
        std.log.info("Prepared welcome email ({d} bytes) for {s}", .{ email_html.len, user.email.value });
    }

    var id_buf: [36]u8 = undefined;
    const tokens = try ctx.setAuthCookies(id.toString(&id_buf), "member");
    return .created(.{
        .access_token = tokens.access_token,
        .token_type = "bearer",
    });
}

fn login(ctx: *korent.Context, body: korent.Body(LoginReq)) !korent.Result(AuthResponse) {
    const user = (try korent.Model(User).includeAll().findBy(ctx.db, .email, body.data.email.value)) orelse {
        return .unauthorized("Invalid credentials");
    };

    if (!korent.password.verify(ctx.arena, ctx.io, user.password_hash.value, body.data.password.value)) {
        return .unauthorized("Invalid credentials");
    }

    var id_buf: [36]u8 = undefined;
    const tokens = try ctx.setAuthCookies(user.id.value.toString(&id_buf), "member");
    return .ok(.{
        .access_token = tokens.access_token,
        .token_type = "bearer",
    });
}

fn logout(ctx: *korent.Context) !korent.NoContent {
    try ctx.clearAuthCookies();
    return .{};
}

fn me(ctx: *korent.Context, user: korent.AuthUser) !korent.Result(User) {
    const uid = korent.Uuid.parse(user.sub) catch return .unauthorized("Invalid token subject");
    const profile = (try korent.Model(User).includeAll().findById(ctx.db, uid)) orelse {
        return .notFound("User not found");
    };
    return .ok(profile);
}

// ============================================================================
// Blog Post CRUD + Relationships + Dedicated Cache + Storage + Outbound HTTP
// ============================================================================

fn listPosts(ctx: *korent.Context) ![]Post {
    const query = try korent.Query(Post).includeAll().fromDatabase(ctx.db);
    return try query
        .orderBy(.title, .asc)
        .limit(20)
        .offset(0)
        .fetch("published = $1", .{true});
}

fn getPost(ctx: *korent.Context, post_id: korent.Uuid) !void {
    const post = (try korent.Model(Post).findById(ctx.db, post_id)) orelse {
        return ctx.notFound("Post not found");
    };
    const author = try korent.Model(Post).belongsTo(ctx.db, User, post.user_id);

    try ctx.ok(.{
        .post = post,
        .author = author,
    });
}

fn createPost(ctx: *korent.Context, user: korent.AuthUser, body: korent.Body(CreatePostReq)) !korent.Result(Post) {
    const author_id = korent.Uuid.parse(user.sub) catch return .unauthorized("Invalid token subject");

    const post = try korent.Model(Post).create(ctx.db, .{
        .id = korent.Uuid.v4(ctx.io),
        .user_id = author_id,
        .title = body.data.title.value,
        .slug = body.data.slug.value,
        .body = body.data.body.value,
        .published = body.data.published,
    });

    if (ctx.jobs) |jobs| {
        jobs.enqueue(ctx.arena, "notifications", PostCreatedJob{
            .post_id = post.id.value,
            .author_id = user.sub,
            .title = post.title.value,
        }) catch {};
    }

    if (ctx.hub) |hub| {
        const msg = std.json.Stringify.valueAlloc(ctx.arena, .{
            .event = "post_created",
            .title = post.title.value,
        }, .{}) catch "";
        if (msg.len > 0) hub.broadcast("posts", msg, null);
    }

    // Optional outbound webhook via built-in `ctx.http()` client
    if (ctx.appState(BlogServices)) |svc| {
        if (svc.webhook_url.len > 0) {
            _ = ctx.http().postJson(svc.webhook_url, .{
                .event = "post.created",
                .title = post.title.value,
            }, .{}) catch {};
        }
    }

    return .created(post);
}

fn updatePost(ctx: *korent.Context, _: korent.AuthUser, post_id: korent.Uuid, body: korent.Body(UpdatePostReq)) !korent.Result(Post) {
    const updated = (try korent.Model(Post).update(ctx.db, post_id, .{
        .title = body.data.title.value,
        .body = body.data.body.value,
    })) orelse return .notFound("Post not found");

    return .ok(updated);
}

fn deletePost(ctx: *korent.Context, _: korent.AuthUser, post_id: korent.Uuid) !korent.Result(korent.NoContent) {
    const deleted = try korent.Model(Post).deleteById(ctx.db, post_id);
    if (!deleted) return .notFound("Post not found");
    return .ok(.{});
}

fn getAuthorPosts(ctx: *korent.Context, user_id: korent.Uuid) !void {
    const author = (try korent.Model(User).findById(ctx.db, user_id)) orelse {
        return ctx.notFound("User not found");
    };
    const Relations = korent.ModelRegistry(.{ User, Post });
    const author_with_posts = try Relations.Model(User).load(Post, ctx.db, author);

    try ctx.ok(.{ .author = author_with_posts });
}

fn uploadAvatar(ctx: *korent.Context, user: korent.AuthUser) !void {
    const store = ctx.storage orelse return ctx.serverError("Storage not configured");

    const form = ctx.multipartWith(.{
        .max_file_bytes = 2 * 1024 * 1024,
        .allowed_types = &.{ "image/png", "image/jpeg", "image/webp" },
        .allowed_extensions = &.{ ".png", ".jpg", ".jpeg", ".webp" },
    }) catch |err| switch (err) {
        error.UnsupportedFileType => return ctx.err(415, "Only PNG, JPEG, and WebP images are allowed"),
        error.FileTooLarge => return ctx.err(413, "Avatar exceeds 2 MB limit"),
        else => return ctx.badRequest("Invalid multipart upload"),
    };
    const file = form.file("file") orelse return ctx.badRequest("Missing 'file' upload field");

    const key = try std.fmt.allocPrint(ctx.arena, "avatars/{s}/{s}", .{
        user.sub,
        file.filename,
    });
    try store.put(ctx.arena, key, file.data, file.content_type);
    try ctx.created(.{ .key = key, .size = file.data.len });
}

fn previewWelcomeEmail(ctx: *korent.Context) !void {
    const svc = ctx.appState(BlogServices);
    try ctx.render("emails/welcome.html", .{
        .site_name = if (svc) |s| s.site_name else "Korent Blog",
        .username = "ada lovelace",
        .dashboard_url = "https://blog.example.com/dashboard",
    });
}

// ============================================================================
// WebSocket & Background Worker
// ============================================================================

fn onFeedMessage(hub: *korent.WsHub, room: []const u8, conn: *korent.WsConn, data: []const u8) !void {
    hub.broadcast(room, data, conn);
}

fn processNotificationJob(allocator: std.mem.Allocator, queue: []const u8, payload: []const u8) !void {
    const job = try std.json.parseFromSliceLeaky(PostCreatedJob, allocator, payload, .{
        .ignore_unknown_fields = true,
    });
    std.log.info("[{s}] New post '{s}' by {s}", .{ queue, job.title, job.author_id });
}

// ============================================================================
// Entrypoint
// ============================================================================

pub fn main(init: std.process.Init) !void {
    var env = try korent.Env.loadFiles(init, &.{ "../../.env", ".env" });
    defer env.deinit();

    blog_services.webhook_url = env.get("POST_WEBHOOK_URL", "");
    const app_origin = env.get("APP_ORIGIN", "http://localhost:5173");
    const s3_endpoint = env.get("S3_ENDPOINT", "");

    var app = korent.Korent(.{
        .port = env.getInt(u16, "PORT", 8080),
        .bind_all = env.getBool("BIND_ALL", false),
        .debug = env.getBool("DEBUG", true),
        .max_body_size = env.getInt(usize, "MAX_BODY_SIZE", 5 * 1024 * 1024),
        .request_timeout_seconds = env.getInt(u32, "REQUEST_TIMEOUT_SECONDS", 30),
        .keepalive_timeout_seconds = env.getInt(u32, "KEEPALIVE_TIMEOUT_SECONDS", 60),
        .metrics_path = "/metrics",
        .cors = korent.Cors(.{
            .allow_origins = &.{app_origin},
            .allow_credentials = true,
        }),
        .csrf = korent.Csrf(.{
            .exempt_prefixes = &.{"/webhooks/"},
        }),
        .rate_limit = korent.RateLimit(.{ .max_requests = 120, .window_seconds = 60 }),
        .middleware = &.{
            korent.securityHeaders(.{}),
        },
        .docs = korent.Docs(.{
            .title = "Korent Blog API",
            .version = korent.version,
        }),
        .auth = korent.Auth(.{
            .jwt_secret = env.get("JWT_SECRET", "dev-blog-secret-key-at-least-32-bytes-long!"),
            .token_ttl_seconds = 3600,
        }),
        .db = korent.Database(.{
            .url = env.getAny(&.{ "DATABASE_URL", "POSTGRES_URL" }, "postgres://korent:korent@127.0.0.1:5432/korent_blog"),
        }),
        // Worker & rate-limit Redis (DB 0)
        .redis = korent.Redis(.{
            .url = env.get("REDIS_URL", "redis://127.0.0.1:6379/0"),
        }),
        // Dedicated Cache Redis (DB 1 — decoupled from worker Redis!)
        .cache = korent.RedisCacheWith(.{
            .url = env.get("CACHE_REDIS_URL", "redis://127.0.0.1:6379/1"),
        }),
        .storage = if (s3_endpoint.len != 0) korent.S3(.{
            .endpoint = s3_endpoint,
            .bucket = env.get("S3_BUCKET", "korent-blog"),
            .region = env.get("S3_REGION", "us-east-1"),
            .access_key = try env.require("S3_ACCESS_KEY"),
            .secret_key = try env.require("S3_SECRET_KEY"),
        }) else korent.LocalStorage(.{
            .dir = env.get("UPLOAD_DIR", "./uploads"),
        }),
        .templates = korent.Templates(.{
            .dir = env.get("TEMPLATES_DIR", "templates"),
            .globals = &.{
                .{ .key = "site_name", .value = .{ .string = "Korent Blog" } },
            },
        }),
        .migrations = korent.Migrations(.{
            korent.autoMigration(1, "init_blog_schema", .{ User, Post }),
        }),
        .workers = korent.Workers(.{
            korent.Worker("notifications", processNotificationJob),
        }),
        .routes = korent.Routes(.{
            korent.Include("/auth", korent.Routes(.{
                korent.Post("/register", register),
                korent.Post("/login", login),
                korent.Post("/logout", logout),
                korent.Get("/me", me),
            })).tag("Auth"),
            korent.Include("/posts", korent.Routes(.{
                korent.Get("", listPosts),
                korent.Post("", createPost),
                korent.Get("/:post_id", getPost),
                korent.Put("/:post_id", updatePost),
                korent.Delete("/:post_id", deletePost),
            })).tag("Posts"),
            korent.Include("/users", korent.Routes(.{
                korent.Get("/:user_id/posts", getAuthorPosts),
                korent.Post("/avatar", uploadAvatar),
            })).tag("Users"),
            korent.Get("/preview/welcome-email", previewWelcomeEmail).tag("Preview"),
            korent.Ws("/ws/:room", onFeedMessage),
        }),
    });
    defer app.deinit();

    // Lifecycle hooks (each receives `*korent.AppState`)
    _ = app.beforeStartup(&.{setupInfra})
        .afterStartup(&.{onReady})
        .beforeShutdown(&.{onShutdown});

    try app.run(init);
}

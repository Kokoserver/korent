const std = @import("std");
const korent = @import("korent");
const v = korent.validation;
const m = korent.models;

pub const std_options: std.Options = .{
    .logFn = korent.jsonLogFn,
};

// ============================================================================
// Models (Django-style auto-DDL + Eloquent-style hidden fields)
// ============================================================================

const User = struct {
    pub const table_name = "users";
    pub const hidden = &.{"password_hash"};

    id: m.UuidField(.{ .primary_key = true }),
    username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
    email: m.EmailField(.{ .unique = true }),
    password_hash: m.TextField(.{}),
    is_active: m.BoolField(.{ .default = true }),
};

const Post = struct {
    pub const table_name = "posts";

    id: m.UuidField(.{ .primary_key = true }),
    user_id: m.ForeignKey(User, .{ .on_delete = .cascade }),
    title: m.CharField(.{ .min_len = 3, .max_len = 200 }),
    slug: m.CharField(.{ .min_len = 2, .max_len = 120, .unique = true }),
    body: m.TextField(.{}),
    published: m.BoolField(.{ .default = true }),
};

// ============================================================================
// Request Schemas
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

const PostCreatedJob = struct {
    post_id: korent.Uuid,
    author_id: []const u8,
    title: []const u8,
};

// ============================================================================
// Auth Handlers
// ============================================================================

fn register(ctx: *korent.Context, body: korent.Body(RegisterReq)) !void {
    const db = ctx.db orelse return ctx.status(500, .{ .detail = "Database not configured" });

    if (try korent.Model(User).findBy(db, ctx.arena, .email, body.data.email)) |_| {
        return ctx.status(409, .{ .detail = "Email already registered" });
    }

    const hash = try korent.password.hash(ctx.arena, ctx.io, body.data.password.value);
    const id = korent.Uuid.v4(ctx.io);

    const user = try korent.Model(User).create(db, ctx.arena, .{
        .id = .{ .value = id },
        .username = .{ .value = body.data.username.value },
        .email = .{ .value = body.data.email.value },
        .password_hash = .{ .value = hash },
        .is_active = .{ .value = true },
    });

    var id_buf: [36]u8 = undefined;
    const token = try ctx.signToken(id.toString(&id_buf), "member");
    try ctx.created(.{
        .user = user,
        .access_token = token,
        .token_type = "bearer",
    });
}

fn login(ctx: *korent.Context, body: korent.Body(LoginReq)) !void {
    const db = ctx.db orelse return ctx.status(500, .{ .detail = "Database not configured" });

    const user = (try korent.Model(User).findBy(db, ctx.arena, .email, body.data.email)) orelse {
        return ctx.status(401, .{ .detail = "Invalid credentials" });
    };

    if (!korent.password.verify(ctx.arena, ctx.io, user.password_hash.value, body.data.password.value)) {
        return ctx.status(401, .{ .detail = "Invalid credentials" });
    }

    var id_buf: [36]u8 = undefined;
    const token = try ctx.signToken(user.id.value.toString(&id_buf), "member");
    try ctx.ok(.{
        .access_token = token,
        .token_type = "bearer",
    });
}

fn me(ctx: *korent.Context, user: korent.AuthUser) !void {
    const db = ctx.db orelse return ctx.status(500, .{ .detail = "Database not configured" });
    const uid = korent.Uuid.parse(user.sub) catch return ctx.status(401, .{ .detail = "Invalid token subject" });

    const profile = (try korent.Model(User).exclude(&.{.password_hash}).findById(db, ctx.arena, uid)) orelse {
        return ctx.status(404, .{ .detail = "User not found" });
    };
    try ctx.ok(profile);
}

// ============================================================================
// Blog Post CRUD + Relationships + Storage + Realtime + Jobs
// ============================================================================

fn listPosts(ctx: *korent.Context) !void {
    const db = ctx.db orelse return ctx.status(500, .{ .detail = "Database not configured" });

    const posts = try korent.Query(Post)
        .init(db, ctx.arena)
        .orderBy(.title, .asc)
        .limit(20)
        .offset(0)
        .fetch("published = $1", .{true});

    try ctx.ok(posts);
}

fn getPost(ctx: *korent.Context, post_id: korent.Uuid) !void {
    const db = ctx.db orelse return ctx.status(500, .{ .detail = "Database not configured" });

    const post = (try korent.Model(Post).findById(db, ctx.arena, post_id)) orelse {
        return ctx.status(404, .{ .detail = "Post not found" });
    };
    const author = try korent.Model(Post).belongsTo(db, ctx.arena, User, post.user_id);

    try ctx.ok(.{
        .post = post,
        .author = author,
    });
}

fn createPost(ctx: *korent.Context, user: korent.AuthUser, body: korent.Body(CreatePostReq)) !void {
    const db = ctx.db orelse return ctx.status(500, .{ .detail = "Database not configured" });
    const author_id = korent.Uuid.parse(user.sub) catch return ctx.status(401, .{ .detail = "Invalid token subject" });

    const post = try korent.Model(Post).create(db, ctx.arena, .{
        .id = .{ .value = korent.Uuid.v4(ctx.io) },
        .user_id = .{ .value = author_id },
        .title = .{ .value = body.data.title.value },
        .slug = .{ .value = body.data.slug.value },
        .body = .{ .value = body.data.body.value },
        .published = .{ .value = body.data.published },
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

    try ctx.created(post);
}

fn updatePost(ctx: *korent.Context, _: korent.AuthUser, post_id: korent.Uuid, body: korent.Body(UpdatePostReq)) !void {
    const db = ctx.db orelse return ctx.status(500, .{ .detail = "Database not configured" });

    const updated = (try korent.Model(Post).update(db, ctx.arena, post_id, .{
        .title = body.data.title.value,
        .body = body.data.body.value,
    })) orelse return ctx.status(404, .{ .detail = "Post not found" });

    try ctx.ok(updated);
}

fn deletePost(ctx: *korent.Context, _: korent.AuthUser, post_id: korent.Uuid) !void {
    const db = ctx.db orelse return ctx.status(500, .{ .detail = "Database not configured" });

    const deleted = try korent.Model(Post).deleteById(db, post_id);
    if (!deleted) return ctx.status(404, .{ .detail = "Post not found" });
    try ctx.ok(.{ .deleted = true });
}

fn getAuthorPosts(ctx: *korent.Context, user_id: korent.Uuid) !void {
    const db = ctx.db orelse return ctx.status(500, .{ .detail = "Database not configured" });

    const author = (try korent.Model(User).exclude(&.{.password_hash}).findById(db, ctx.arena, user_id)) orelse {
        return ctx.status(404, .{ .detail = "User not found" });
    };
    const posts = try korent.Model(User).hasMany(db, ctx.arena, Post, .user_id, user_id);

    try ctx.ok(.{
        .author = author,
        .posts = posts,
    });
}

fn uploadAvatar(ctx: *korent.Context, user: korent.AuthUser) !void {
    const store = ctx.storage orelse return ctx.status(500, .{ .detail = "Storage not configured" });

    const form = try ctx.req.multiFormData();
    const file = form.get("file") orelse return ctx.status(400, .{ .detail = "Missing 'file' field" });

    const key = try std.fmt.allocPrint(ctx.arena, "avatars/{s}/{s}", .{
        user.sub,
        file.filename orelse "avatar.bin",
    });
    try store.put(ctx.arena, key, file.value, "application/octet-stream");
    try ctx.created(.{ .key = key, .size = file.value.len });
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
    var env = try korent.Env.load(init, ".env");
    defer env.deinit();

    var app = korent.Korent(.{
        .port = env.getInt(u16, "PORT", 8080),
        .debug = true,
        .cors = korent.Cors(.{}),
        .rate_limit = korent.RateLimit(.{ .max_requests = 120, .window_seconds = 60 }),
        .docs = korent.Docs(.{
            .title = "Korent Blog API",
            .version = "0.1.0",
        }),
        .auth = korent.Auth(.{
            .jwt_secret = env.get("JWT_SECRET", "dev-blog-secret-change-me"),
            .token_ttl_seconds = 3600,
        }),
        .db = korent.Database(.{
            .host = env.get("DB_HOST", "127.0.0.1"),
            .port = env.getInt(u16, "DB_PORT", 5432),
            .username = env.get("DB_USER", "korent"),
            .password = env.get("DB_PASS", "korent"),
            .database = env.get("DB_NAME", "korent_blog"),
        }),
        .redis = korent.Redis(.{
            .host = env.get("REDIS_HOST", "127.0.0.1"),
            .port = env.getInt(u16, "REDIS_PORT", 6379),
        }),
        .storage = korent.LocalStorage(.{
            .dir = env.get("UPLOAD_DIR", "./uploads"),
        }),
        .migrations = &.{
            korent.autoMigration(1, "init_blog_schema", .{ User, Post }),
        },
        .worker_queue = "notifications",
        .worker_handler = processNotificationJob,
        .routes = &.{
            korent.Include("/auth", &.{
                korent.Post("/register", register),
                korent.Post("/login", login),
                korent.Get("/me", me),
            }),
            korent.Include("/posts", &.{
                korent.Get("", listPosts),
                korent.Post("", createPost),
                korent.Get("/:post_id", getPost),
                korent.Put("/:post_id", updatePost),
                korent.Delete("/:post_id", deletePost),
            }),
            korent.Include("/users", &.{
                korent.Get("/:user_id/posts", getAuthorPosts),
                korent.Post("/avatar", uploadAvatar),
            }),
            korent.Ws("/ws/:room", onFeedMessage),
        },
    });
    defer app.deinit();

    try app.run(init);
}

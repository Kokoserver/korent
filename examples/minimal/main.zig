const std = @import("std");
const korent = @import("korent");
const v = korent.validation;
const m = korent.models;

// --- Declarative Django-style Models ---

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
    title: m.CharField(.{ .min_len = 2, .max_len = 200 }),
    body: ?m.TextField(.{}),
};

// --- Request Schemas ---

const Address = struct {
    city: v.StringField(.{ .min_len = 2, .max_len = 80 }),
    zip_code: v.StringField(.{ .min_len = 5, .max_len = 10 }),
};

const CreateUser = struct {
    username: v.StringField(.{ .min_len = 3, .max_len = 30 }),
    email: v.EmailField,
    address: Address,
};

// --- Handlers ---

fn welcome(ctx: *korent.Context) !void {
    var data = ctx.dict();
    try data.set("framework", "Korent");
    try data.set("status", "running");
    try ctx.ok(data);
}

fn getUser(ctx: *korent.Context, user_id: korent.Uuid) !void {
    try ctx.ok(.{ .user_id = user_id });
}

fn getUserWithPosts(ctx: *korent.Context, user_id: korent.Uuid) !void {
    const db = ctx.db orelse return ctx.status(500, .{ .detail = "Database not configured" });

    const user = (try korent.Model(User).exclude(&.{.password_hash}).findById(db, ctx.arena, user_id)) orelse {
        return ctx.status(404, .{ .detail = "User not found" });
    };
    const posts = try korent.Model(User).hasMany(db, ctx.arena, Post, .user_id, user_id);

    try ctx.ok(.{
        .user = user,
        .posts = posts,
    });
}

fn createUser(ctx: *korent.Context, body: korent.Body(CreateUser)) !void {
    try ctx.created(.{
        .username = body.data.username.value,
        .email = body.data.email.value,
        .city = body.data.address.city.value,
    });
}

fn login(ctx: *korent.Context) !void {
    const token = try ctx.signToken("550e8400-e29b-41d4-a716-446655440000", "admin");
    try ctx.ok(.{
        .access_token = token,
        .token_type = "bearer",
    });
}

fn me(ctx: *korent.Context, user: korent.AuthUser) !void {
    try ctx.ok(.{
        .user_id = user.sub,
        .role = user.role,
    });
}

fn onChatMessage(hub: *korent.WsHub, room: []const u8, conn: *korent.WsConn, data: []const u8) !void {
    hub.broadcast(room, data, conn);
}

pub fn main(init: std.process.Init) !void {
    var env = try korent.Env.load(init, ".env");
    defer env.deinit();

    var app = korent.Korent(.{
        .port = env.getInt(u16, "PORT", 8080),
        .debug = true,
        .cors = korent.Cors(.{}),
        .docs = korent.Docs(.{
            .title = "Korent Demo API",
            .version = "0.1.0",
        }),
        .auth = korent.Auth(.{
            .jwt_secret = env.get("JWT_SECRET", "super-secret-key"),
            .token_ttl_seconds = 3600,
        }),
        .migrations = &.{
            korent.autoMigration(1, "init_schema", .{ User, Post }),
        },
        .routes = &.{
            korent.Get("/", welcome),
            korent.Post("/login", login),
            korent.Get("/me", me),
            korent.Ws("/ws/:room", onChatMessage),
            korent.Include("/users", &.{
                korent.Get("/:user_id", getUser),
                korent.Get("/:user_id/posts", getUserWithPosts),
                korent.Post("", createUser),
            }),
        },
    });
    defer app.deinit();

    try app.run(init);
}

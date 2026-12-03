//! Starter project templates used by `korent new <app-name> [--simple]`.

pub const gitignore =
    \\.zig-cache/
    \\zig-out/
    \\zig-pkg/
    \\.env
    \\uploads/
    \\
;

pub const simple_env_fmt =
    \\PORT=8080
    \\JWT_SECRET={s}
    \\
;

pub const simple_env_example =
    \\PORT=8080
    \\JWT_SECRET=change-me
    \\
;

pub const simple_main_zig =
    \\const std = @import("std");
    \\const korent = @import("korent");
    \\
    \\fn hello(ctx: *korent.Context) !void {
    \\    try ctx.ok(.{ .message = "Hello from Korent!" });
    \\}
    \\
    \\pub fn main(init: std.process.Init) !void {
    \\    var env = try korent.Env.load(init, ".env");
    \\    defer env.deinit();
    \\
    \\    var app = korent.Korent(.{
    \\        .port = env.getInt(u16, "PORT", 8080),
    \\        .cors = korent.Cors(.{}),
    \\        .docs = korent.Docs(.{ .title = "My Korent API" }),
    \\        .routes = &.{
    \\            korent.Get("/", hello),
    \\        },
    \\    });
    \\    defer app.deinit();
    \\    try app.run(init);
    \\}
    \\
;

pub const full_env_fmt =
    \\PORT=8080
    \\JWT_SECRET={s}
    \\DB_HOST=127.0.0.1
    \\DB_PORT=5432
    \\DB_USER=postgres
    \\DB_PASS=postgres
    \\DB_NAME=app_db
    \\REDIS_HOST=127.0.0.1
    \\REDIS_PORT=6379
    \\UPLOAD_DIR=./uploads
    \\
;

pub const full_env_example =
    \\PORT=8080
    \\JWT_SECRET=change-me-in-production
    \\DB_HOST=127.0.0.1
    \\DB_PORT=5432
    \\DB_USER=postgres
    \\DB_PASS=postgres
    \\DB_NAME=app_db
    \\REDIS_HOST=127.0.0.1
    \\REDIS_PORT=6379
    \\UPLOAD_DIR=./uploads
    \\
;

pub const full_docker_compose =
    \\services:
    \\  postgres:
    \\    image: postgres:16-alpine
    \\    environment:
    \\      POSTGRES_USER: postgres
    \\      POSTGRES_PASSWORD: postgres
    \\      POSTGRES_DB: app_db
    \\    ports:
    \\      - "5432:5432"
    \\  redis:
    \\    image: redis:7-alpine
    \\    ports:
    \\      - "6379:6379"
    \\
;

pub const full_main_zig =
    \\const std = @import("std");
    \\const korent = @import("korent");
    \\const routes = @import("routes/mod.zig");
    \\const migrations = @import("migrations/mod.zig");
    \\const middleware = @import("middleware/mod.zig");
    \\
    \\pub const std_options: std.Options = .{
    \\    .logFn = korent.jsonLogFn,
    \\};
    \\
    \\pub fn main(init: std.process.Init) !void {
    \\    var env = try korent.Env.load(init, ".env");
    \\    defer env.deinit();
    \\
    \\    var app = korent.Korent(.{
    \\        .port = env.getInt(u16, "PORT", 8080),
    \\        .cors = korent.Cors(.{}),
    \\        .docs = korent.Docs(.{ .title = "Korent API", .version = "0.1.0" }),
    \\        .auth = korent.Auth(.{
    \\            .jwt_secret = env.get("JWT_SECRET", "change-me-in-production"),
    \\            .token_ttl_seconds = 3600,
    \\        }),
    \\        .db = korent.Database(.{
    \\            .host = env.get("DB_HOST", "127.0.0.1"),
    \\            .port = env.getInt(u16, "DB_PORT", 5432),
    \\            .username = env.get("DB_USER", "postgres"),
    \\            .password = env.get("DB_PASS", "postgres"),
    \\            .database = env.get("DB_NAME", "app_db"),
    \\        }),
    \\        .storage = korent.LocalStorage(.{
    \\            .dir = env.get("UPLOAD_DIR", "./uploads"),
    \\        }),
    \\        .middleware = &.{middleware.requestAudit},
    \\        .migrations = migrations.all,
    \\        .routes = routes.all,
    \\    });
    \\    defer app.deinit();
    \\    try app.run(init);
    \\}
    \\
;

pub const full_user_model_zig =
    \\const korent = @import("korent");
    \\const m = korent.models;
    \\
    \\pub const User = struct {
    \\    pub const table_name = "users";
    \\    pub const hidden = &.{"password_hash"};
    \\
    \\    id: m.UuidField(.{ .primary_key = true }),
    \\    username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
    \\    email: m.EmailField(.{ .unique = true }),
    \\    password_hash: m.TextField(.{}),
    \\    is_active: m.BoolField(.{ .default = true }),
    \\};
    \\
;

pub const full_migrations_zig =
    \\const korent = @import("korent");
    \\const User = @import("../models/user.zig").User;
    \\
    \\pub const all = &[_]korent.Migration{
    \\    korent.autoMigration(1, "init_schema", .{User}),
    \\};
    \\
;

pub const full_auth_service_zig =
    \\const std = @import("std");
    \\const korent = @import("korent");
    \\
    \\pub fn hashPassword(ctx: *korent.Context, plaintext: []const u8) ![]u8 {
    \\    return korent.password.hash(ctx.arena, ctx.io, plaintext);
    \\}
    \\
    \\pub fn verifyPassword(ctx: *korent.Context, encoded: []const u8, plaintext: []const u8) bool {
    \\    return korent.password.verify(ctx.arena, ctx.io, encoded, plaintext);
    \\}
    \\
;

pub const full_middleware_zig =
    \\const korent = @import("korent");
    \\
    \\pub fn requestAudit(_: *korent.Context) !bool {
    \\    return true;
    \\}
    \\
;

pub const full_health_route_zig =
    \\const korent = @import("korent");
    \\
    \\pub fn index(ctx: *korent.Context) !void {
    \\    try ctx.ok(.{ .status = "ok" });
    \\}
    \\
;

pub const full_users_route_zig =
    \\const korent = @import("korent");
    \\const v = korent.validation;
    \\const User = @import("../models/user.zig").User;
    \\const auth_service = @import("../services/auth_service.zig");
    \\
    \\const RegisterReq = struct {
    \\    username: v.StringField(.{ .min_len = 3, .max_len = 30, .alphanumeric = true }),
    \\    email: v.EmailField,
    \\    password: v.PasswordField(.{ .min_len = 8 }),
    \\};
    \\
    \\pub fn register(ctx: *korent.Context, body: korent.Body(RegisterReq)) !void {
    \\    const db = ctx.db orelse return ctx.serverError("Database not configured");
    \\    if (try korent.Model(User).findBy(db, ctx.arena, .email, body.data.email)) |_| {
    \\        return ctx.conflict("Email already registered");
    \\    }
    \\    const hash = try auth_service.hashPassword(ctx, body.data.password.value);
    \\    const user = try korent.Model(User).create(db, ctx.arena, .{
    \\        .id = .{ .value = korent.Uuid.v4(ctx.io) },
    \\        .username = .{ .value = body.data.username.value },
    \\        .email = .{ .value = body.data.email.value },
    \\        .password_hash = .{ .value = hash },
    \\        .is_active = .{ .value = true },
    \\    });
    \\    try ctx.created(user);
    \\}
    \\
    \\pub fn getById(ctx: *korent.Context, user_id: korent.Uuid) !void {
    \\    const db = ctx.db orelse return ctx.serverError("Database not configured");
    \\    const user = (try korent.Model(User).exclude(&.{.password_hash}).findById(db, ctx.arena, user_id)) orelse {
    \\        return ctx.notFound("User not found");
    \\    };
    \\    try ctx.ok(user);
    \\}
    \\
    \\pub const routes = &[_]korent.Route{
    \\    korent.Post("/register", register),
    \\    korent.Get("/:user_id", getById),
    \\};
    \\
;

pub const full_routes_mod_zig =
    \\const korent = @import("korent");
    \\const health = @import("health.zig");
    \\const users = @import("users.zig");
    \\
    \\pub const all = &[_]korent.Route{
    \\    korent.Get("/", health.index),
    \\    korent.Include("/api/v1/users", users.routes),
    \\};
    \\
;

pub const full_test_zig =
    \\const std = @import("std");
    \\const korent = @import("korent");
    \\const health = @import("../src/routes/health.zig");
    \\
    \\test "GET / returns 200 ok" {
    \\    const allocator = std.testing.allocator;
    \\    var client = korent.TestClient.init(allocator, .{ .io = std.testing.io });
    \\    const res = try client.call(korent.Get("/", health.index), .{});
    \\    defer allocator.free(res.body);
    \\    try std.testing.expectEqual(korent.status.OK, res.status);
    \\}
    \\
;

pub const build_zig_fmt =
    \\const std = @import("std");
    \\
    \\pub fn build(b: *std.Build) void {{
    \\    const target = b.standardTargetOptions(.{{}});
    \\    const optimize = b.standardOptimizeOption(.{{}});
    \\
    \\    const korent_dep = b.dependency("korent", .{{
    \\        .target = target,
    \\        .optimize = optimize,
    \\    }});
    \\
    \\    const exe_mod = b.createModule(.{{
    \\        .root_source_file = b.path("src/main.zig"),
    \\        .target = target,
    \\        .optimize = optimize,
    \\        .imports = &.{{
    \\            .{{ .name = "korent", .module = korent_dep.module("korent") }},
    \\        }},
    \\    }});
    \\
    \\    const exe = b.addExecutable(.{{
    \\        .name = "{s}",
    \\        .root_module = exe_mod,
    \\    }});
    \\    b.installArtifact(exe);
    \\
    \\    const run_cmd = b.addRunArtifact(exe);
    \\    run_cmd.step.dependOn(b.getInstallStep());
    \\    if (b.args) |a| run_cmd.addArgs(a);
    \\    b.step("run", "Run {s}").dependOn(&run_cmd.step);
    \\}}
    \\
;

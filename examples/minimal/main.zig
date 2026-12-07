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
    user_id: m.ForeignKey(User, .{ .on_delete = .cascade, .index = true }),
    title: m.CharField(.{ .min_len = 2, .max_len = 200 }),
    body: ?m.TextField(.{}) = null,
};

// --- Shared App State (FastAPI-style lifecycle) ---

const AppServices = struct {
    app_name: []const u8,
    boot_count: u64 = 0,
};

var app_services = AppServices{ .app_name = "Korent Minimal Demo" };

fn onBeforeStart(app: *korent.AppState) !void {
    app.setState(AppServices, &app_services);
}

fn onAfterStart(app: *korent.AppState) !void {
    if (app.state(AppServices)) |svc| {
        svc.boot_count += 1;
        std.log.info("{s} ready (boot #{d})", .{ svc.app_name, svc.boot_count });
    }
}

fn onBeforeShutdown(app: *korent.AppState) !void {
    if (app.state(AppServices)) |svc| {
        std.log.info("Shutting down {s} cleanly", .{svc.app_name});
    }
}

// --- Request & Response Schemas ---

const Address = struct {
    city: v.StringField(.{ .min_len = 2, .max_len = 80 }),
    zip_code: v.StringField(.{ .min_len = 5, .max_len = 10 }),
};

const CreateUser = struct {
    username: v.StringField(.{ .min_len = 3, .max_len = 30 }),
    email: v.EmailField,
    address: Address,
};

const UserSummary = struct {
    username: []const u8,
    email: []const u8,
    city: []const u8,
};

// --- Embedded Jinja2 Templates (inheritance + slot components) ---

const base_tmpl =
    \\<!DOCTYPE html>
    \\<html lang="en">
    \\<head><meta charset="utf-8"><title>{% block title %}Korent{% endblock %}</title></head>
    \\<body style="font-family: system-ui, sans-serif; max-width: 640px; margin: 40px auto; padding: 0 16px;">
    \\  {% block content %}{% endblock %}
    \\</body>
    \\</html>
;

const ui_components_tmpl =
    \\{% macro card(title) -%}
    \\<section style="border: 1px solid #e5e7eb; border-radius: 12px; padding: 20px;">
    \\  <h1 style="margin-top: 0;">{{ title }}</h1>
    \\  <div>{{ caller() }}</div>
    \\</section>
    \\{%- endmacro %}
;

const home_tmpl =
    \\{% extends "base.html" %}
    \\{% import "components/ui.html" as ui %}
    \\{% block title %}{{ app_name }}{% endblock %}
    \\{% block content %}
    \\  {% call ui.card(app_name) %}
    \\    <p>Status: <strong>{{ status | upper }}</strong></p>
    \\    <p>Interactive API docs: <a href="/docs">/docs</a></p>
    \\  {% endcall %}
    \\{% endblock %}
;

// --- Handlers ---

fn homePage(ctx: *korent.Context) !void {
    const svc = ctx.appState(AppServices);
    try ctx.render("home.html", .{
        .app_name = if (svc) |s| s.app_name else "Korent",
        .status = "running",
    });
}

fn getUser(ctx: *korent.Context, user_id: korent.Uuid) !void {
    try ctx.ok(.{ .user_id = user_id });
}

fn createUser(body: korent.Body(CreateUser)) !korent.Created(UserSummary) {
    return .{ .data = .{
        .username = body.data.username.value,
        .email = body.data.email.value,
        .city = body.data.address.city.value,
    } };
}

fn login(ctx: *korent.Context) !void {
    const tokens = try ctx.setAuthCookies("550e8400-e29b-41d4-a716-446655440000", "admin");
    try ctx.ok(.{
        .access_token = tokens.access_token,
        .token_type = "bearer",
    });
}

fn logout(ctx: *korent.Context) !korent.NoContent {
    try ctx.clearAuthCookies();
    return .{};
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
    var env = try korent.Env.loadFiles(init, &.{".env"});
    defer env.deinit();

    const app_origin = env.get("APP_ORIGIN", "http://localhost:5173");

    var app = korent.Korent(.{
        .port = env.getInt(u16, "PORT", 8080),
        .debug = env.getBool("DEBUG", true),
        .cors = korent.Cors(.{
            .allow_origins = &.{app_origin},
            .allow_credentials = true,
        }),
        .csrf = korent.Csrf(.{}),
        .cache = korent.MemoryCache(.{ .max_entries = 1024 }),
        .templates = korent.Templates(.{
            .embedded = &.{
                .{ .name = "base.html", .source = base_tmpl },
                .{ .name = "components/ui.html", .source = ui_components_tmpl },
                .{ .name = "home.html", .source = home_tmpl },
            },
        }),
        .middleware = &.{
            korent.securityHeaders(.{}),
        },
        .docs = korent.Docs(.{
            .title = "Korent Demo API",
            .version = "0.5.0",
        }),
        .auth = korent.Auth(.{
            .jwt_secret = env.get("JWT_SECRET", "dev-minimal-secret-key-at-least-32-bytes!"),
            .token_ttl_seconds = 3600,
        }),
        .migrations = korent.Migrations(.{
            korent.autoMigration(1, "init_schema", .{ User, Post }),
        }),
        .routes = korent.Routes(.{
            korent.Get("/", homePage).tag("Pages"),
            korent.Include("/auth", korent.Routes(.{
                korent.Post("/login", login),
                korent.Post("/logout", logout),
                korent.Get("/me", me),
            })).tag("Auth"),
            korent.Include("/users", korent.Routes(.{
                korent.Get("/:user_id", getUser),
                korent.Post("", createUser),
            })).tag("Users"),
            korent.Ws("/ws/:room", onChatMessage),
        }),
    });
    defer app.deinit();

    _ = app.beforeStartup(&.{onBeforeStart})
        .afterStartup(&.{onAfterStart})
        .beforeShutdown(&.{onBeforeShutdown});

    try app.run(init);
}

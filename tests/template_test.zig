const std = @import("std");
const korent = @import("korent");
const tmpl = korent.template;

test "template.render preserves full memori compatibility (variables, fallbacks, filters, conditionals)" {
    const allocator = std.testing.allocator;
    const source =
        \\Hello {{ full_name }}!
        \\{% if days_until is not none %}
        \\{% if days_until == 0 %}Today{% elif days_until == 1 %}Tomorrow{% else %}In {{ days_until }} days{% endif %}
        \\{% endif %}
        \\{% if message %}<p>{{ message }}</p>{% endif %}
        \\{{ (inviter_name or 'A team member') | title }}
        \\{{ subject | urlencode }}
    ;
    const output = try tmpl.render(allocator, source, .{
        .full_name = "Ada & Co",
        .days_until = @as(?i64, 3),
        .message = @as(?[]const u8, null),
        .inviter_name = @as(?[]const u8, "ada lovelace"),
        .subject = "Re: a & b",
    });
    defer allocator.free(output);

    try std.testing.expect(std.mem.indexOf(u8, output, "Hello Ada &amp; Co!") != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "In 3 days") != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "<p>") == null);
    try std.testing.expect(std.mem.indexOf(u8, output, "Ada Lovelace") != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "Re%3A%20a%20%26%20b") != null);
}

test "template supports loops, loop metadata, empty else, nested structs, and indexing" {
    const allocator = std.testing.allocator;
    const Item = struct { name: []const u8, qty: i64 };
    const source =
        \\{%- for item in items -%}
        \\{{ loop.index }}:{{ item.name }}({{ item.qty }}){% if not loop.last %}, {% endif %}
        \\{%- else -%}
        \\empty
        \\{%- endfor -%}
        \\ | last={{ items[-1].name }} | nums={% for n in range(1, 4) %}{{ n }}{% endfor %}
    ;
    const items = [_]Item{
        .{ .name = "Album", .qty = 2 },
        .{ .name = "Print", .qty = 5 },
    };
    const out = try tmpl.render(allocator, source, .{ .items = items[0..] });
    defer allocator.free(out);
    try std.testing.expectEqualStrings("1:Album(2), 2:Print(5)| last=Print | nums=123", out);

    const empty_items: []const Item = &.{};
    const empty_out = try tmpl.render(allocator, "{% for x in items %}{{ x }}{% else %}Nothing yet{% endfor %}", .{ .items = empty_items });
    defer allocator.free(empty_out);
    try std.testing.expectEqualStrings("Nothing yet", empty_out);
}

test "template supports filters with args, safe HTML, expressions, set, with, comments, and raw" {
    const allocator = std.testing.allocator;
    const source =
        \\{# ignored comment #}
        \\{%- set greeting = "hello " ~ name -%}
        \\{{ greeting | title }} | {{ missing | default('fallback') }} | {{ tags | join(', ') }}
        \\ | {{ "  hi  " | trim | upper }} | {{ "foo bar" | replace("bar", "baz") }}
        \\ | {{ "abcdefghij" | truncate(7) }} | {{ raw_html | safe }}
        \\ | {{ 'even' if count is even else 'odd' }} | {{ 'zig' in tags }}
        \\ | {% with x = 2 + 3 * 4 %}{{ x }}{% endwith %}
        \\ | {% raw %}{{ literal }}{% endraw %}
    ;
    const tags = [_][]const u8{ "zig", "korent" };
    const out = try tmpl.render(allocator, source, .{
        .name = "ada",
        .missing = @as(?[]const u8, null),
        .tags = tags[0..],
        .raw_html = "<b>bold</b>",
        .count = @as(i64, 4),
    });
    defer allocator.free(out);

    try std.testing.expect(std.mem.indexOf(u8, out, "Hello Ada") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "fallback") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "zig, korent") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "HI") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "foo baz") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "abcd...") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "<b>bold</b>") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "even") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "true") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "14") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "{{ literal }}") != null);
}

test "template Engine supports multi-level extends, blocks, and super()" {
    const allocator = std.testing.allocator;
    var engine = try tmpl.Engine.initEmbedded(allocator, &.{
        .{
            .name = "base.html",
            .source = "<html><head><title>{% block title %}Base{% endblock %}</title></head><body>{% block body %}Default{% endblock %}</body></html>",
        },
        .{
            .name = "section.html",
            .source = "{% extends 'base.html' %}{% block title %}{{ super() }} - Section{% endblock %}",
        },
        .{
            .name = "page.html",
            .source = "{% extends 'section.html' %}{% block title %}{{ super() }} - {{ page_name }}{% endblock %}{% block body %}<h1>{{ page_name }}</h1>{% endblock %}",
        },
    });
    defer engine.deinit();

    const out = try engine.render("page.html", .{ .page_name = "Dashboard" });
    defer allocator.free(out);
    try std.testing.expectEqualStrings(
        "<html><head><title>Base - Section - Dashboard</title></head><body><h1>Dashboard</h1></body></html>",
        out,
    );
}

test "template Engine supports include (with, only, ignore missing), macros, imports, and call/caller components" {
    const allocator = std.testing.allocator;
    var engine = try tmpl.Engine.initEmbedded(allocator, &.{
        .{
            .name = "components/ui.html",
            .source =
                \\{% macro button(label, href="#", variant="primary") -%}
                \\<a href="{{ href }}" class="btn-{{ variant }}">{{ label }}</a>
                \\{%- endmacro %}
                \\{% macro card(title) -%}
                \\<section class="card"><h2>{{ title }}</h2><div>{{ caller() }}</div></section>
                \\{%- endmacro %}
            ,
        },
        .{
            .name = "partials/badge.html",
            .source = "<span class=\"badge\">{{ label }}{% if secret %}-LEAK{% endif %}</span>",
        },
        .{
            .name = "emails/invite.html",
            .source =
                \\{%- import "components/ui.html" as ui -%}
                \\{%- from "components/ui.html" import button as cta -%}
                \\{%- call ui.card("Invite for " ~ tenant) -%}
                \\  <p>Hello {{ user }}!</p>
                \\  {{ cta("Accept", href=invite_url, variant="dark") }}
                \\  {% include "partials/badge.html" with { label: "Pro" } only %}
                \\  {% include "partials/optional.html" ignore missing %}
                \\{%- endcall -%}
            ,
        },
    });
    defer engine.deinit();

    const out = try engine.render("emails/invite.html", .{
        .tenant = "Tichly",
        .user = "Ada <Admin>",
        .invite_url = "https://tichly.app/join/123",
        .secret = "should-not-leak",
    });
    defer allocator.free(out);

    try std.testing.expect(std.mem.indexOf(u8, out, "<section class=\"card\"><h2>Invite for Tichly</h2>") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "<p>Hello Ada &lt;Admin&gt;!</p>") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "<a href=\"https://tichly.app/join/123\" class=\"btn-dark\">Accept</a>") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "<span class=\"badge\">Pro</span>") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "LEAK") == null);
}

test "template Engine filesystem loader rejects path traversal and integrates with ctx.render" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const dir = ".zig-cache/korent_templates_test";
    try std.Io.Dir.cwd().createDirPath(io, dir);
    defer std.Io.Dir.cwd().deleteTree(io, dir) catch {};

    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = dir ++ "/hello.html",
        .data = "<h1>Hello {{ name }}</h1>",
    });

    var engine = tmpl.Engine.initDir(io, allocator, dir);
    defer engine.deinit();

    try std.testing.expectError(error.InvalidTemplateName, engine.render("../secret.html", .{}));
    try std.testing.expectError(error.InvalidTemplateName, engine.render("/etc/passwd", .{}));

    const H = struct {
        fn page(ctx: *korent.Context) !void {
            try ctx.render("hello.html", .{ .name = "Korent" });
        }
    };
    var client = korent.TestClient.init(allocator, .{
        .io = io,
        .templates = &engine,
    });
    const res = try client.call(korent.Get("/hello", H.page), .{});
    defer allocator.free(res.body);

    try std.testing.expectEqual(@as(u16, 200), res.status);
    try std.testing.expectEqualStrings("<h1>Hello Korent</h1>", res.body);
}

test "named routes populate url_for() in templates and ctx.urlFor() in handlers" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const H = struct {
        fn noop(_: *korent.Context) !void {}
        fn nav(ctx: *korent.Context) !void {
            const direct = try ctx.urlFor("users.show", .{ .user_id = 42, .tab = "posts" });
            try ctx.render("nav.html", .{ .direct = direct });
        }
    };

    const cfg = korent.Config{
        .templates = korent.Templates(.{
            .embedded = &.{
                .{
                    .name = "nav.html",
                    .source = "index={{ url_for('users.index') }}|show={{ url_for('users.show', user_id=7, tab='bio') }}|direct={{ direct }}|path={{ request.path }}",
                },
            },
        }),
        .routes = korent.Routes(.{
            korent.Include("/users", korent.Routes(.{
                korent.Get("", H.noop).name("index"),
                korent.Get("/:user_id", H.noop).name("show"),
            })).name("users"),
            korent.Get("/nav", H.nav).name("nav"),
        }),
    };

    var app = korent.AppState.init(io, alloc, &cfg);
    defer app.deinit();
    try app.initTemplates();

    const eng = app.templates.?;
    try std.testing.expectError(error.RouteNotFound, eng.urlFor(alloc, "missing.route", .{}));
    try std.testing.expectError(error.MissingRouteParam, eng.urlFor(alloc, "users.show", .{}));

    var client = korent.TestClient.init(alloc, .{
        .io = io,
        .templates = eng,
    });
    const res = try client.call(korent.Get("/nav", H.nav), .{});
    defer alloc.free(res.body);

    try std.testing.expectEqual(@as(u16, 200), res.status);
    try std.testing.expect(std.mem.indexOf(u8, res.body, "index=/users|") != null);
    try std.testing.expect(std.mem.indexOf(u8, res.body, "show=/users/7?tab=bio|") != null);
    try std.testing.expect(std.mem.indexOf(u8, res.body, "direct=/users/42?tab=posts|") != null);
}

test "ctx.render automatically injects user (without hidden fields), is_authenticated, and request" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const User = struct {
        pub const hidden = &.{"password_hash"};
        id: i64,
        username: []const u8,
        password_hash: []const u8,
    };

    const H = struct {
        fn attachUser(ctx: *korent.Context) !bool {
            _ = try ctx.setUser(User, .{
                .id = 9,
                .username = "ada",
                .password_hash = "super-secret-hash",
            });
            return true;
        }
        fn profile(ctx: *korent.Context) !void {
            try ctx.render("profile.html", .{});
        }
        fn overrideUser(ctx: *korent.Context) !void {
            try ctx.render("profile.html", .{ .user = .{ .username = "guest" } });
        }
    };

    var engine = try tmpl.Engine.initEmbedded(alloc, &.{
        .{
            .name = "profile.html",
            .source = "{% if is_authenticated %}hi {{ user.username }}|secret={{ user.password_hash }}{% else %}anon{% endif %}",
        },
    });
    defer engine.deinit();

    // 1. Authenticated request: user & is_authenticated auto-injected, hidden password_hash stripped!
    {
        var client = korent.TestClient.init(alloc, .{
            .io = io,
            .templates = &engine,
            .middleware = &.{H.attachUser},
        });
        const res = try client.call(korent.Get("/profile", H.profile), .{});
        defer alloc.free(res.body);
        try std.testing.expectEqual(@as(u16, 200), res.status);
        try std.testing.expectEqualStrings("hi ada|secret=", res.body);
    }

    // 2. Unauthenticated request: is_authenticated is false
    {
        var client = korent.TestClient.init(alloc, .{
            .io = io,
            .templates = &engine,
        });
        const res = try client.call(korent.Get("/profile", H.profile), .{});
        defer alloc.free(res.body);
        try std.testing.expectEqual(@as(u16, 200), res.status);
        try std.testing.expectEqualStrings("anon", res.body);
    }

    // 3. Explicit data overrides auto-injected user
    {
        var client = korent.TestClient.init(alloc, .{
            .io = io,
            .templates = &engine,
            .middleware = &.{H.attachUser},
        });
        const res = try client.call(korent.Get("/override", H.overrideUser), .{});
        defer alloc.free(res.body);
        try std.testing.expectEqual(@as(u16, 200), res.status);
        try std.testing.expectEqualStrings("hi guest|secret=", res.body);
    }
}

test "template context callback receives AppState and adds dynamic defaults" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const SiteSettings = struct {
        name: []const u8,
    };
    const Hooks = struct {
        fn populate(app: *korent.AppState, context: *korent.TemplateContext) anyerror!void {
            const settings = app.state(SiteSettings) orelse return error.SiteSettingsNotConfigured;
            try context.set("site_name", settings.name);
            try context.set("debug_mode", app.debug);
        }

        fn page(ctx: *korent.Context) !void {
            try ctx.render("page.html", .{});
        }
    };

    const cfg = korent.Config{
        .debug = true,
        .templates = korent.Templates(.{
            .context = Hooks.populate,
            .embedded = &.{
                .{
                    .name = "page.html",
                    .source = "{{ site_name }}|{{ debug_mode }}|{{ request.path }}",
                },
            },
        }),
    };
    var app = korent.AppState.init(io, alloc, &cfg);
    defer app.deinit();
    var settings = SiteSettings{ .name = "Korent" };
    app.setState(SiteSettings, &settings);
    try app.initTemplates();

    var client = korent.TestClient.init(alloc, .{
        .io = io,
        .templates = app.templates,
        .app = &app,
    });
    const res = try client.call(korent.Get("/page", Hooks.page), .{});
    defer alloc.free(res.body);

    try std.testing.expectEqual(@as(u16, 200), res.status);
    try std.testing.expectEqualStrings("Korent|true|/", res.body);
}

test "Kora supports directory-only config, multi-dir fallback, default globals, and custom helpers" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const app_dir = ".zig-cache/kora_app_dir";
    const shared_dir = ".zig-cache/kora_shared_dir";
    try std.Io.Dir.cwd().createDirPath(io, app_dir);
    try std.Io.Dir.cwd().createDirPath(io, shared_dir);
    defer std.Io.Dir.cwd().deleteTree(io, app_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, shared_dir) catch {};

    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = shared_dir ++ "/base.html",
        .data = "[{{ site_name }}:{{ year }}]{% block body %}{% endblock %}",
    });
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = app_dir ++ "/price.html",
        .data = "{% extends 'base.html' %}{% block body %}={{ money(cents) }}{% endblock %}",
    });

    const Helpers = struct {
        fn money(a: std.mem.Allocator, args: korent.kora.CallArgs) korent.kora.Error!korent.kora.Value {
            const c = if (args.positional.len > 0 and args.positional[0] == .integer) args.positional[0].integer else 0;
            const s = try std.fmt.allocPrint(a, "${d}.{d:0>2}", .{ @divTrunc(c, 100), @mod(@abs(c), 100) });
            return .{ .string = s };
        }
    };

    const cfg = korent.Config{
        .templates = korent.Templates(.{
            .dir = app_dir,
            .dirs = &.{shared_dir},
            .globals = &.{
                .{ .key = "site_name", .value = .{ .string = "Korent" } },
                .{ .key = "year", .value = .{ .integer = 2026 } },
            },
            .helpers = &.{
                .{ .name = "money", .func = Helpers.money },
            },
        }),
    };

    var app = korent.AppState.init(io, alloc, &cfg);
    defer app.deinit();
    try app.initTemplates();

    const eng = app.templates.?;
    const out = try eng.render("price.html", .{ .cents = @as(i64, 1995) });
    defer alloc.free(out);
    try std.testing.expectEqualStrings("[Korent:2026]=$19.95", out);

    // Explicit per-render field overrides global `site_name`
    const overridden = try eng.render("price.html", .{ .site_name = "Custom", .cents = @as(i64, 500) });
    defer alloc.free(overridden);
    try std.testing.expectEqualStrings("[Custom:2026]=$5.00", overridden);
}

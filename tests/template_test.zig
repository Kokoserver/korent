const std = @import("std");
const korent = @import("korent");
const tmpl = korent.template;

test "template renders new interpolation and brace-delimited conditional syntax" {
    const allocator = std.testing.allocator;
    const source =
        \\Hello {full_name}!
        \\@if (days_until is not none) {
        \\@if (days_until == 0) {
        \\Today
        \\}
        \\@else if (days_until == 1) {
        \\Tomorrow
        \\}
        \\@else {
        \\In {days_until} days
        \\}
        \\}
        \\@if (message) {<p>{message}</p>}
        \\{(inviter_name or 'A team member') | title}
        \\{subject | urlencode}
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

test "template supports lexical loops, loop metadata, and control-line whitespace stripping" {
    const allocator = std.testing.allocator;
    const Item = struct { name: []const u8, qty: i64 };
    const source =
        \\@for (item in items) {
        \\{loop.index}:{item.name}({item.qty})@if (not loop.last) {, }
        \\}
        \\@else {
        \\empty
        \\}
        \\ | last={items[-1].name}
    ;
    const items = [_]Item{
        .{ .name = "Album", .qty = 2 },
        .{ .name = "Print", .qty = 5 },
    };
    const out = try tmpl.render(allocator, source, .{ .items = items[0..] });
    defer allocator.free(out);
    try std.testing.expectEqualStrings("1:Album(2), \n2:Print(5)\n | last=Print", out);

    const empty_items: []const Item = &.{};
    const empty_out = try tmpl.render(allocator, "@for (x in items) {\n{x}\n}\n@else {Nothing yet}", .{ .items = empty_items });
    defer allocator.free(empty_out);
    try std.testing.expectEqualStrings("Nothing yet", empty_out);
}

test "template strips only directive-only lines and preserves content newlines" {
    const allocator = std.testing.allocator;
    const source =
        \\<ul>
        \\@for (item in items) {
        \\  <li>{item}</li>
        \\}
        \\@* note *@
        \\</ul>
    ;
    const items = [_][]const u8{ "a", "b" };
    const out = try tmpl.render(allocator, source, .{ .items = items[0..] });
    defer allocator.free(out);
    try std.testing.expectEqualStrings("<ul>\n  <li>a</li>\n  <li>b</li>\n</ul>", out);
}

test "template supports raw output, safe/escape filters, strict undefined values, and lexical assignment" {
    const allocator = std.testing.allocator;
    const source =
        \\@* comment removed *@
        \\@set count = count + 1
        \\@for (tag in tags) {
        \\  @set count = count + 1
        \\  {tag}
        \\}
        \\| {count} | {("  hi  " | trim | upper)} | {("foo bar" | replace("bar", "baz"))}
        \\| {! raw_html !} | {raw_html | safe} | {raw_html | escape} | @if (count is even) {even}
        \\@else {odd}
        \\| @@literal user@example.com | {{ literal }}
    ;
    const tags = [_][]const u8{ "zig", "korent" };
    const raw_html = "<b>bold & \"quoted\"</b>";
    const out = try tmpl.render(allocator, source, .{
        .tags = tags[0..],
        .raw_html = raw_html,
        .count = @as(i64, 1),
    });
    defer allocator.free(out);

    try std.testing.expect(std.mem.indexOf(u8, out, "zig") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "korent") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "| 4 | HI | foo baz") != null);
    // `{! ... !}` and `| safe` emit trusted HTML verbatim; `| escape` escapes exactly once.
    try std.testing.expect(std.mem.indexOf(u8, out, "| <b>bold & \"quoted\"</b> | <b>bold & \"quoted\"</b> |") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "&lt;b&gt;bold &amp; &#34;quoted&#34;&lt;/b&gt;") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "&amp;lt;") == null);
    try std.testing.expect(std.mem.indexOf(u8, out, "even") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "@literal user@example.com") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "{ literal }") != null);
    try std.testing.expectError(error.UndefinedVariable, tmpl.render(allocator, "{missing}", .{}));
    try std.testing.expectError(error.UndefinedProperty, tmpl.render(allocator, "{user.missing}", .{ .user = .{ .name = "x" } }));
}

test "template escape sequences cover literal @, braces in inline CSS/JS, and raw blocks" {
    const allocator = std.testing.allocator;
    const source =
        \\Email: user@example.com | Handle: @@ada
        \\<style>body {{ background: #fff; }} .card {{ color: red; }}</style>
        \\<script>const config = {{ "ok": true, "count": 2 }};</script>
        \\@raw {body { margin: 0; } .inline { color: blue; }}
        \\{{ not an interpolation }}
    ;
    const out = try tmpl.render(allocator, source, .{});
    defer allocator.free(out);

    try std.testing.expect(std.mem.indexOf(u8, out, "Email: user@example.com | Handle: @ada") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "<style>body { background: #fff; } .card { color: red; }</style>") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "<script>const config = { \"ok\": true, \"count\": 2 };</script>") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "body { margin: 0; } .inline { color: blue; }") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "{ not an interpolation }") != null);

    // A lone `<` at the end of a template is plain text, not the start of an unterminated tag.
    const lt = try tmpl.render(allocator, "a <", .{});
    defer allocator.free(lt);
    try std.testing.expectEqualStrings("a <", lt);
}

test "template components support self-closing tags and named slot fallbacks" {
    const allocator = std.testing.allocator;
    var engine = try tmpl.Engine.initEmbedded(allocator, &.{
        .{
            .name = "components/Icon.kora",
            .source = "@props(name, size)\n<i class=\"icon icon-{name}\" data-size=\"{size}\"></i>",
        },
        .{
            .name = "components/Panel.kora",
            .source = "@props(title)\n<section><h2>{title}</h2><slot name=\"body\">Empty</slot></section>",
        },
    });
    defer engine.deinit();

    try engine.addTemplate("icon.kora", "<Icon name=\"chart\" size={size} />");
    const icon = try engine.render("icon.kora", .{ .size = @as(i64, 24) });
    defer allocator.free(icon);
    try std.testing.expectEqualStrings("<i class=\"icon icon-chart\" data-size=\"24\"></i>", icon);

    try engine.addTemplate("fallback.kora", "<Panel title=\"Stats\" />");
    const fallback = try engine.render("fallback.kora", .{});
    defer allocator.free(fallback);
    try std.testing.expectEqualStrings("<section><h2>Stats</h2>Empty</section>", fallback);

    try engine.addTemplate("filled.kora", "<Panel title=\"Stats\"><template slot=\"body\"><p>OK</p></template></Panel>");
    const filled = try engine.render("filled.kora", .{});
    defer allocator.free(filled);
    try std.testing.expectEqualStrings("<section><h2>Stats</h2><p>OK</p></section>", filled);
}

test "template include, with, and keyed iteration" {
    const allocator = std.testing.allocator;
    var engine = try tmpl.Engine.initEmbedded(allocator, &.{
        .{ .name = "partials/item.html", .source = "<li>{label}</li>" },
    });
    defer engine.deinit();

    try engine.addTemplate("list.kora",
        \\@include("partials/item.html")
        \\@with (heading = 'Tags') {<h2>{heading}</h2>}
        \\<ul>@for (i, tag in tags) {<li>{i}:{tag}</li>}</ul>
    );
    const tags = [_][]const u8{ "a", "b" };
    const out = try engine.render("list.kora", .{ .label = "Hi", .tags = tags[0..] });
    defer allocator.free(out);
    // `@include`/`@with` are control-only lines there, so their line breaks are stripped.
    try std.testing.expectEqualStrings("<li>Hi</li><h2>Tags</h2>\n<ul><li>0:a</li><li>1:b</li></ul>", out);
}

test "template props enforce required top-level inputs" {
    const allocator = std.testing.allocator;
    const source = "@props(user, items)\n{user}|{items | length}";

    try std.testing.expectError(error.MissingTemplateProp, tmpl.render(allocator, source, .{ .user = "Ada" }));

    const items = [_][]const u8{ "a", "b" };
    const out = try tmpl.render(allocator, source, .{ .user = "Ada", .items = items[0..] });
    defer allocator.free(out);
    try std.testing.expectEqualStrings("Ada|2", out);
}

test "template components support required props and default and named slots" {
    const allocator = std.testing.allocator;
    var engine = try tmpl.Engine.initEmbedded(allocator, &.{
        .{
            .name = "components/Layout.kora",
            .source = "@props(title)\n<main><h1>{title}</h1><slot></slot><footer><slot name=\"actions\">No actions</slot></footer></main>",
        },
    });
    defer engine.deinit();

    try engine.addTemplate("page.kora", "<Layout title=\"Home\"><p>{name}</p><template slot=\"actions\"><a href=\"/\">Go</a></template></Layout>");
    const out = try engine.render("page.kora", .{ .name = "Ada & Co" });
    defer allocator.free(out);
    try std.testing.expectEqualStrings("<main><h1>Home</h1><p>Ada &amp; Co</p><footer><a href=\"/\">Go</a></footer></main>", out);
    try engine.addTemplate("missing-prop.kora", "<Layout></Layout>");
    try std.testing.expectError(error.MissingTemplateProp, engine.render("missing-prop.kora", .{}));
}

test "blog-api example welcome email renders its component tree and slots" {
    const allocator = std.testing.allocator;
    var engine = tmpl.Engine.initDir(std.testing.io, allocator, "examples/blog-api/templates");
    defer engine.deinit();

    const out = try engine.render("emails/welcome.html", .{
        .site_name = "Korent Blog",
        .username = "ada lovelace",
        .dashboard_url = "https://blog.example.com/dashboard",
    });
    defer allocator.free(out);

    try std.testing.expect(std.mem.indexOf(u8, out, "<title>Welcome to Korent Blog, Ada Lovelace</title>") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, ">Welcome to Korent Blog</h1>") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "Hi <strong>Ada Lovelace</strong>, your writer account is ready.") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "<a href=\"https://blog.example.com/dashboard\" class=\"button button-primary\">Open Dashboard</a>") != null);
}

test "template resolves .kora.html names for .html and extensionless paths" {
    const allocator = std.testing.allocator;
    var engine = try tmpl.Engine.initEmbedded(allocator, &.{
        .{ .name = "pages/home.kora.html", .source = "home:{name}" },
        .{ .name = "pages/about.kora", .source = "about" },
    });
    defer engine.deinit();

    const from_html = try engine.render("pages/home.html", .{ .name = "Ada" });
    defer allocator.free(from_html);
    try std.testing.expectEqualStrings("home:Ada", from_html);

    const exact = try engine.render("pages/home.kora.html", .{ .name = "Ada" });
    defer allocator.free(exact);
    try std.testing.expectEqualStrings("home:Ada", exact);

    const extensionless = try engine.render("pages/about", .{});
    defer allocator.free(extensionless);
    try std.testing.expectEqualStrings("about", extensionless);
}

test "template resolves .kora.html components, includes, and pages on disk" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const dir = ".zig-cache/kora_double_ext_test";
    try std.Io.Dir.cwd().createDirPath(io, dir ++ "/components");
    try std.Io.Dir.cwd().createDirPath(io, dir ++ "/partials");
    defer std.Io.Dir.cwd().deleteTree(io, dir) catch {};

    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = dir ++ "/components/Card.kora.html",
        .data = "@props(title)\n<article><h2>{title}</h2><slot></slot></article>",
    });
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = dir ++ "/partials/footer.kora.html",
        .data = "<footer>{year}</footer>",
    });
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = dir ++ "/page.kora.html",
        .data = "<Card title=\"Hi\"><p>Body</p></Card>\n@include(\"partials/footer.html\")\n",
    });

    var engine = tmpl.Engine.initDir(io, allocator, dir);
    defer engine.deinit();

    const out = try engine.render("page.html", .{ .year = @as(i64, 2026) });
    defer allocator.free(out);
    try std.testing.expectEqualStrings("<article><h2>Hi</h2><p>Body</p></article>\n<footer>2026</footer>", out);
}

test "template Engine filesystem loader rejects path traversal and integrates with ctx.render" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const dir = ".zig-cache/korent_templates_test";
    try std.Io.Dir.cwd().createDirPath(io, dir);
    defer std.Io.Dir.cwd().deleteTree(io, dir) catch {};

    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = dir ++ "/hello.html",
        .data = "<h1>Hello {name}</h1>",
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
                    .source = "index={url_for('users.index')}|show={url_for('users.show', user_id=7, tab='bio')}|direct={direct}|path={request.path}",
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
            .source = "@if (is_authenticated) {hi {user.username}}\n@else {anon}",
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
        try std.testing.expectEqualStrings("hi ada", res.body);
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
        try std.testing.expectEqualStrings("hi guest", res.body);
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
                    .source = "{site_name}|{debug_mode}|{request.path}",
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
    try std.Io.Dir.cwd().createDirPath(io, shared_dir ++ "/components");
    defer std.Io.Dir.cwd().deleteTree(io, app_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, shared_dir) catch {};

    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = shared_dir ++ "/components/Base.kora",
        .data = "@props(site_name, year)\n[{site_name}:{year}]<slot></slot>",
    });
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = app_dir ++ "/price.html",
        .data = "<Base site_name={site_name} year={year}>={money(cents)}</Base>",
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

test "Kora reuses filesystem components within a render and precompiles selected production templates" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    const cwd = std.Io.Dir.cwd();
    const dir = ".zig-cache/kora_component_cache";
    const path = dir ++ "/components/Label.kora";
    try cwd.createDirPath(io, dir ++ "/components");
    defer cwd.deleteTree(io, dir) catch {};
    try cwd.writeFile(io, .{ .sub_path = path, .data = "original" });

    const Helper = struct {
        fn replace(_: std.mem.Allocator, _: korent.kora.CallArgs) korent.kora.Error!korent.kora.Value {
            std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = path, .data = "updated" }) catch
                return error.InvalidExpression;
            return .{ .string = "" };
        }
    };
    const cfg = korent.Config{
        .templates = korent.Templates(.{
            .dir = dir,
            .precompile = &.{"components/Label.kora"},
            .helpers = &.{.{ .name = "replace", .func = Helper.replace }},
        }),
    };
    var app = korent.AppState.init(io, allocator, &cfg);
    defer app.deinit();
    try app.initTemplates();

    var debug_cfg = cfg;
    debug_cfg.debug = true;
    var debug_app = korent.AppState.init(io, allocator, &debug_cfg);
    defer debug_app.deinit();
    try debug_app.initTemplates();
    const repeated = try debug_app.templates.?.renderString("<Label />{replace()}<Label />", .{});
    defer allocator.free(repeated);
    try std.testing.expectEqualStrings("originaloriginal", repeated);

    const refreshed = try debug_app.templates.?.renderString("<Label />", .{});
    defer allocator.free(refreshed);
    try std.testing.expectEqualStrings("updated", refreshed);
    const compiled = try app.templates.?.renderString("<Label />", .{});
    defer allocator.free(compiled);
    try std.testing.expectEqualStrings("original", compiled);
}

test "template Value.fromPublic strips hidden fields recursively in nested structs and slices" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    const SecretKey = struct {
        pub const hidden = &.{"secret"};
        label: []const u8,
        secret: []const u8,
    };
    const Account = struct {
        name: []const u8,
        primary: SecretKey,
        backup: ?SecretKey,
        keys: []const SecretKey,
    };

    const acct = Account{
        .name = "Ada",
        .primary = .{ .label = "main", .secret = "TOP_SECRET_1" },
        .backup = .{ .label = "secondary", .secret = "TOP_SECRET_2" },
        .keys = &.{.{ .label = "ci", .secret = "TOP_SECRET_3" }},
    };

    const val = try tmpl.Value.fromPublic(alloc, acct);
    const primary_obj = val.getField("primary").?;
    try std.testing.expectEqualStrings("main", primary_obj.getField("label").?.string);
    try std.testing.expect(primary_obj.getField("secret") == null);

    const backup_obj = val.getField("backup").?;
    try std.testing.expect(backup_obj.getField("secret") == null);

    const keys_list = val.getField("keys").?.list;
    try std.testing.expect(keys_list[0].getField("secret") == null);
}

test "Kora components preserve slot content across nested slot forwarding" {
    const alloc = std.testing.allocator;

    var engine = tmpl.Engine.init(alloc);
    defer engine.deinit();

    try engine.addTemplate("components/Inner.kora", "[<slot></slot>]");
    try engine.addTemplate("components/Outer.kora", "<Inner><slot></slot></Inner>");
    try engine.addTemplate("page.html", "<Outer>{greeting}</Outer>");

    const out = try engine.render("page.html", .{ .greeting = "hello" });
    defer alloc.free(out);
    try std.testing.expectEqualStrings("[hello]", out);
}

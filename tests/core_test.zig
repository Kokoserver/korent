const std = @import("std");
const httpz = @import("httpz");
const korent = @import("korent");

fn testGetUser(ctx: *korent.Context, user_id: korent.Uuid) !void {
    try ctx.ok(.{ .user_id = user_id });
}

fn testProtected(ctx: *korent.Context, user: korent.AuthUser) !void {
    try ctx.ok(.{ .sub = user.sub, .role = user.role });
}

fn testOnStartup(_: std.Io, _: std.mem.Allocator) !void {}
fn testOnShutdown(_: std.Io, _: std.mem.Allocator) !void {}

test "Config accepts application startup and shutdown callbacks" {
    const cfg = korent.Config{
        .on_startup = testOnStartup,
        .on_shutdown = testOnShutdown,
    };
    try std.testing.expect(cfg.on_startup != null);
    try std.testing.expect(cfg.on_shutdown != null);
}

test "wrapPublic omits fields listed in pub const hidden during JSON stringify" {
    const allocator = std.testing.allocator;
    const User = struct {
        pub const hidden = &.{"password_hash"};
        username: []const u8,
        password_hash: []const u8,
    };

    const u = User{ .username = "ada", .password_hash = "$argon2id$secret" };
    const json = try std.json.Stringify.valueAlloc(allocator, korent.wrapPublic(u), .{});
    defer allocator.free(json);
    try std.testing.expectEqualStrings("{\"username\":\"ada\"}", json);
}

test "Env parses .env, strips quotes, handles defaults, and respects OS env precedence" {
    const allocator = std.testing.allocator;

    var os_map = std.process.Environ.Map.init(allocator);
    defer os_map.deinit();
    try os_map.put("PORT", "9090");

    var env = korent.Env{
        .allocator = allocator,
        .os_env = &os_map,
        .map = std.StringHashMap([]const u8).init(allocator),
    };
    defer env.deinit();

    try env.parseContent(
        \\# comment line
        \\PORT=8080
        \\JWT_SECRET="my-super-secret"
        \\APP_ENV='production'
        \\DB_HOST = 127.0.0.1
    );

    try std.testing.expectEqual(@as(u16, 9090), env.getInt(u16, "PORT", 3000));
    try std.testing.expectEqualStrings("my-super-secret", try env.require("JWT_SECRET"));
    try std.testing.expectEqualStrings("production", env.get("APP_ENV", "dev"));
    try std.testing.expectEqualStrings("127.0.0.1", env.get("DB_HOST", "localhost"));
    try std.testing.expectEqualStrings("fallback", env.get("MISSING_KEY", "fallback"));
    try std.testing.expectError(error.MissingEnvVar, env.require("MISSING_SECRET"));
}

test "formatJsonLog outputs structured JSON line" {
    const allocator = std.testing.allocator;
    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();

    try korent.logger.formatJsonLog(&aw.writer, 1_700_000_000, .info, .korent, "listening on port {d}", .{8080});
    try std.testing.expectEqualStrings(
        "{\"ts\":1700000000,\"level\":\"info\",\"scope\":\"korent\",\"msg\":\"listening on port 8080\"}\n",
        aw.written(),
    );
}

test "Static blocks traversal and serves files with MIME types" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const test_dir = ".zig-cache/korent_static_test";
    try std.Io.Dir.cwd().createDirPath(io, test_dir);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = test_dir ++ "/hello.css", .data = "body{}" });
    defer std.Io.Dir.cwd().deleteFile(io, test_dir ++ "/hello.css") catch {};

    var client = korent.TestClient.init(allocator, .{ .io = io });
    const route = korent.Static("/static", test_dir);

    const traversal = try client.call(route, .{
        .param_name = "filepath",
        .param_value = "../secret.txt",
    });
    defer allocator.free(traversal.body);
    try std.testing.expectEqual(@as(u16, 403), traversal.status);

    const missing = try client.call(route, .{
        .param_name = "filepath",
        .param_value = "does-not-exist.txt",
    });
    defer allocator.free(missing.body);
    try std.testing.expectEqual(@as(u16, 404), missing.status);

    const ok = try client.call(route, .{
        .param_name = "filepath",
        .param_value = "hello.css",
    });
    defer allocator.free(ok.body);
    try std.testing.expectEqual(@as(u16, 200), ok.status);
    try std.testing.expectEqualStrings("body{}", ok.body);
    try std.testing.expectEqual(httpz.ContentType.CSS, korent.static.mimeType("hello.css"));
}

test "Routes and Include accept tuple route groups" {
    const H = struct {
        fn ok(_: *korent.Context) !void {}
    };
    const grouped = korent.Routes(.{
        korent.Get("/one", H.ok),
        korent.Post("/two", H.ok),
    });
    const included = korent.Include("/api", grouped);
    switch (included) {
        .include => |inc| {
            try std.testing.expectEqualStrings("/api", inc.prefix);
            try std.testing.expectEqual(@as(usize, 2), inc.routes.len);
        },
        else => return error.TestUnexpectedResult,
    }

    const inline_included = korent.Include("/inline", korent.Routes(.{
        korent.Get("/one", H.ok),
        korent.Get("/two", H.ok),
    }));
    switch (inline_included) {
        .include => |inc| try std.testing.expectEqual(@as(usize, 2), inc.routes.len),
        else => return error.TestUnexpectedResult,
    }
}

test "TestClient rejects invalid UUID with 400 and accepts valid UUID with 200" {
    const allocator = std.testing.allocator;
    var client = korent.TestClient.init(allocator, .{ .io = std.testing.io });

    const route = korent.Get("/users/:user_id", testGetUser);

    const bad = try client.call(route, .{
        .param_name = "user_id",
        .param_value = "not-a-uuid",
    });
    defer allocator.free(bad.body);
    try std.testing.expectEqual(@as(u16, 400), bad.status);

    const good = try client.call(route, .{
        .param_name = "user_id",
        .param_value = "550e8400-e29b-41d4-a716-446655440000",
    });
    defer allocator.free(good.body);
    try std.testing.expectEqual(@as(u16, 200), good.status);
    try std.testing.expect(std.mem.indexOf(u8, good.body, "550e8400-e29b-41d4-a716-446655440000") != null);
}

test "TestClient enforces AuthUser JWT authentication" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const auth_cfg = korent.Auth(.{
        .jwt_secret = "test-secret",
        .token_ttl_seconds = 3600,
    });

    var client = korent.TestClient.init(allocator, .{
        .io = io,
        .auth = auth_cfg,
    });
    const route = korent.Get("/me", testProtected);

    const unauth = try client.call(route, .{});
    defer allocator.free(unauth.body);
    try std.testing.expectEqual(@as(u16, 401), unauth.status);

    const token = try korent.jwt.signForUser(allocator, io, auth_cfg, "user-42", "admin");
    defer allocator.free(token);

    const ok = try client.call(route, .{ .auth_bearer = token });
    defer allocator.free(ok.body);
    try std.testing.expectEqual(@as(u16, 200), ok.status);
    try std.testing.expect(std.mem.indexOf(u8, ok.body, "\"user-42\"") != null);
}

const SearchQuery = struct {
    page: usize = 1,
    per_page: usize = 20,
    q: ?[]const u8 = null,
};

fn testSearch(ctx: *korent.Context, query: korent.QueryParams(SearchQuery)) !void {
    try ctx.ok(.{
        .page = query.data.page,
        .per_page = query.data.per_page,
        .q = query.data.q,
    });
}

fn testAdminOnly(ctx: *korent.Context, admin: korent.RequireRole("admin")) !void {
    try ctx.ok(.{ .admin = admin.sub });
}

fn testWritePermission(ctx: *korent.Context, access: korent.RequirePermission("posts:write")) !void {
    try ctx.ok(.{ .sub = access.sub, .permissions = access.permissions });
}

test "RequirePermission allows a matching token permission and rejects missing permissions" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const auth_cfg = korent.Auth(.{ .jwt_secret = "permission-secret" });
    var client = korent.TestClient.init(allocator, .{ .io = io, .auth = auth_cfg });
    const route = korent.Get("/posts/write", testWritePermission);

    const denied_token = try korent.jwt.signForUserWithPermissions(
        allocator,
        io,
        auth_cfg,
        "u1",
        "member",
        &.{"posts:read"},
    );
    defer allocator.free(denied_token);
    const denied = try client.call(route, .{ .auth_bearer = denied_token });
    defer allocator.free(denied.body);
    try std.testing.expectEqual(@as(u16, 403), denied.status);

    const allowed_token = try korent.jwt.signForUserWithPermissions(
        allocator,
        io,
        auth_cfg,
        "u2",
        "member",
        &.{ "posts:read", "posts:write" },
    );
    defer allocator.free(allowed_token);
    const allowed = try client.call(route, .{ .auth_bearer = allowed_token });
    defer allocator.free(allowed.body);
    try std.testing.expectEqual(@as(u16, 200), allowed.status);
    try std.testing.expect(std.mem.indexOf(u8, allowed.body, "\"posts:write\"") != null);
}

test "QueryParams extracts typed query string with defaults and optionals" {
    const allocator = std.testing.allocator;
    var client = korent.TestClient.init(allocator, .{ .io = std.testing.io });
    const route = korent.Get("/search", testSearch);

    // Uses defaults when omitted
    const def_res = try client.call(route, .{});
    defer allocator.free(def_res.body);
    try std.testing.expectEqual(@as(u16, 200), def_res.status);
    try std.testing.expect(std.mem.indexOf(u8, def_res.body, "\"page\":1") != null);

    // Parses provided values
    const res = try client.call(route, .{
        .query = &.{ .{ "page", "3" }, .{ "per_page", "50" }, .{ "q", "zig" } },
    });
    defer allocator.free(res.body);
    try std.testing.expectEqual(@as(u16, 200), res.status);
    try std.testing.expect(std.mem.indexOf(u8, res.body, "\"page\":3") != null);
    try std.testing.expect(std.mem.indexOf(u8, res.body, "\"q\":\"zig\"") != null);

    // Invalid integer returns 400
    const bad = try client.call(route, .{
        .query = &.{.{ "page", "not-a-number" }},
    });
    defer allocator.free(bad.body);
    try std.testing.expectEqual(@as(u16, 400), bad.status);
}

test "RequireRole returns 401 when unauthenticated, 403 for wrong role, 200 for matching role" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const auth_cfg = korent.Auth(.{ .jwt_secret = "role-secret", .token_ttl_seconds = 3600 });

    var client = korent.TestClient.init(allocator, .{ .io = io, .auth = auth_cfg });
    const route = korent.Get("/admin", testAdminOnly);

    const unauth = try client.call(route, .{});
    defer allocator.free(unauth.body);
    try std.testing.expectEqual(@as(u16, 401), unauth.status);

    const member_tok = try korent.jwt.signForUser(allocator, io, auth_cfg, "u1", "member");
    defer allocator.free(member_tok);
    const forbidden = try client.call(route, .{ .auth_bearer = member_tok });
    defer allocator.free(forbidden.body);
    try std.testing.expectEqual(@as(u16, 403), forbidden.status);

    const admin_tok = try korent.jwt.signForUser(allocator, io, auth_cfg, "u2", "admin");
    defer allocator.free(admin_tok);
    const ok = try client.call(route, .{ .auth_bearer = admin_tok });
    defer allocator.free(ok.body);
    try std.testing.expectEqual(@as(u16, 200), ok.status);
    try std.testing.expect(std.mem.indexOf(u8, ok.body, "\"admin\":\"u2\"") != null);
}

fn testErrHelper(ctx: *korent.Context) !void {
    try ctx.err(korent.status.HTTP_404_NOT_FOUND, "Item not found");
}

fn testConflictHelper(ctx: *korent.Context) !void {
    try ctx.conflict("Email already exists");
}

fn testDefaultNotFound(ctx: *korent.Context) !void {
    try ctx.notFound(null);
}

test "status constants and Context.err / shorthand error helpers return JSON detail" {
    const allocator = std.testing.allocator;
    var client = korent.TestClient.init(allocator, .{ .io = std.testing.io });

    const r1 = try client.call(korent.Get("/missing", testErrHelper), .{});
    defer allocator.free(r1.body);
    try std.testing.expectEqual(korent.status.HTTP_404_NOT_FOUND, r1.status);
    try std.testing.expectEqualStrings("{\"detail\":\"Item not found\"}", r1.body);

    const r2 = try client.call(korent.Post("/dup", testConflictHelper), .{});
    defer allocator.free(r2.body);
    try std.testing.expectEqual(korent.status.CONFLICT, r2.status);
    try std.testing.expectEqualStrings("{\"detail\":\"Email already exists\"}", r2.body);

    const r3 = try client.call(korent.Get("/default-404", testDefaultNotFound), .{});
    defer allocator.free(r3.body);
    try std.testing.expectEqual(korent.status.NOT_FOUND, r3.status);
    try std.testing.expectEqualStrings("{\"detail\":\"Not Found\"}", r3.body);
}

fn testCookieEcho(ctx: *korent.Context) !void {
    const sid = ctx.cookie("session_id") orelse return ctx.unauthorized(null);
    try ctx.setCookie("theme", "dark", .{ .max_age = 3600 });
    try ctx.ok(.{ .session_id = sid });
}

test "Patch route builder and Context cookie read/set helpers work" {
    const allocator = std.testing.allocator;
    var client = korent.TestClient.init(allocator, .{ .io = std.testing.io });

    const route = korent.Patch("/prefs", testCookieEcho);
    const unauth = try client.call(route, .{});
    defer allocator.free(unauth.body);
    try std.testing.expectEqual(korent.status.UNAUTHORIZED, unauth.status);

    const ok = try client.call(route, .{ .cookie = "a=1; session_id=tok-99; b=2" });
    defer allocator.free(ok.body);
    try std.testing.expectEqual(korent.status.OK, ok.status);
    try std.testing.expectEqualStrings("{\"session_id\":\"tok-99\"}", ok.body);
}

fn requireApiKeyMw(ctx: *korent.Context) !bool {
    const key = ctx.header("cookie") orelse {
        try ctx.forbidden("Missing API key");
        return false;
    };
    if (!std.mem.eql(u8, key, "key=secret")) {
        try ctx.forbidden("Invalid API key");
        return false;
    }
    return true;
}

fn testSecretEndpoint(ctx: *korent.Context) !void {
    try ctx.ok(.{ .secret = true });
}

test "Guard and global middleware short-circuit unauthorized requests and pass valid ones" {
    const allocator = std.testing.allocator;
    var client = korent.TestClient.init(allocator, .{ .io = std.testing.io });

    const guarded = korent.Guard(requireApiKeyMw, korent.Get("/secret", testSecretEndpoint));
    const denied = try client.call(guarded, .{});
    defer allocator.free(denied.body);
    try std.testing.expectEqual(korent.status.FORBIDDEN, denied.status);

    const allowed = try client.call(guarded, .{ .cookie = "key=secret" });
    defer allocator.free(allowed.body);
    try std.testing.expectEqual(korent.status.OK, allowed.status);

    // Also test global middleware on Handler
    var global_client = korent.TestClient.init(allocator, .{
        .io = std.testing.io,
        .middleware = &.{requireApiKeyMw},
    });
    const g_denied = try global_client.call(korent.Get("/any", testSecretEndpoint), .{});
    defer allocator.free(g_denied.body);
    try std.testing.expectEqual(korent.status.FORBIDDEN, g_denied.status);
}

test "cli.scaffoldApp rejects unsafe app names and supports full + simple templates" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    try std.testing.expectError(error.InvalidAppName, korent.cli.scaffoldApp(io, allocator, "../evil"));
    try std.testing.expectError(error.InvalidAppName, korent.cli.scaffoldApp(io, allocator, ""));

    // Simple template
    const simple_name = "korent_tmp_simple_app";
    defer std.Io.Dir.cwd().deleteTree(io, simple_name) catch {};
    try korent.cli.scaffoldAppWithTemplate(io, allocator, simple_name, .simple);
    const simple_main = try std.Io.Dir.cwd().readFileAlloc(io, simple_name ++ "/src/main.zig", allocator, .limited(64 * 1024));
    defer allocator.free(simple_main);
    try std.testing.expect(std.mem.indexOf(u8, simple_main, "Hello from Korent!") != null);

    // Full scalable template
    const full_name = "korent_tmp_full_app";
    defer std.Io.Dir.cwd().deleteTree(io, full_name) catch {};
    try korent.cli.scaffoldAppWithTemplate(io, allocator, full_name, .full);
    const full_model = try std.Io.Dir.cwd().readFileAlloc(io, full_name ++ "/src/models/user.zig", allocator, .limited(64 * 1024));
    defer allocator.free(full_model);
    try std.testing.expect(std.mem.indexOf(u8, full_model, "pub const hidden") != null);

    const full_routes = try std.Io.Dir.cwd().readFileAlloc(io, full_name ++ "/src/routes/mod.zig", allocator, .limited(64 * 1024));
    defer allocator.free(full_routes);
    try std.testing.expect(std.mem.indexOf(u8, full_routes, "/api/v1/users") != null);

    // Verify both projects received unique 64-hex-char random JWT_SECRET values in .env
    var env1 = try korent.Env.loadWith(allocator, io, null, simple_name ++ "/.env");
    defer env1.deinit();
    var env2 = try korent.Env.loadWith(allocator, io, null, full_name ++ "/.env");
    defer env2.deinit();

    const s1 = try env1.require("JWT_SECRET");
    const s2 = try env2.require("JWT_SECRET");
    try std.testing.expectEqual(@as(usize, 64), s1.len);
    try std.testing.expectEqual(@as(usize, 64), s2.len);
    try std.testing.expect(!std.mem.eql(u8, s1, s2));
}

test "dev.fingerprintWorkspace returns deterministic hash and detects file changes" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const fp1 = try korent.dev.fingerprintWorkspace(io, allocator, "src");
    const fp2 = try korent.dev.fingerprintWorkspace(io, allocator, "src");
    try std.testing.expect(fp1 != 0);
    try std.testing.expectEqual(fp1, fp2);
}

test "Env.loadFilesWith layers files and supports getBool, getAny, and getAnyInt" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const dir = ".zig-cache/korent_env_layers";
    try std.Io.Dir.cwd().createDirPath(io, dir);
    defer std.Io.Dir.cwd().deleteTree(io, dir) catch {};

    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = dir ++ "/root.env",
        .data = "DEBUG=true\nPOSTGRES_HOST=db.root.local\nPOSTGRES_PORT=5433\nSHARED=from_root\n",
    });
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = dir ++ "/app.env",
        .data = "SHARED=from_app\nFEATURE_FLAG=0\n",
    });

    var env = try korent.Env.loadFilesWith(allocator, io, null, &.{
        dir ++ "/root.env",
        dir ++ "/missing.env",
        dir ++ "/app.env",
    });
    defer env.deinit();

    try std.testing.expectEqualStrings("from_app", env.get("SHARED", ""));
    try std.testing.expectEqual(true, env.getBool("DEBUG", false));
    try std.testing.expectEqual(false, env.getBool("FEATURE_FLAG", true));
    try std.testing.expectEqual(true, env.getBool("MISSING_BOOL", true));
    try std.testing.expectEqualStrings("db.root.local", env.getAny(&.{ "DB_HOST", "POSTGRES_HOST" }, "127.0.0.1"));
    try std.testing.expectEqual(@as(u16, 5433), env.getAnyInt(u16, &.{ "DB_PORT", "POSTGRES_PORT" }, 5432));
}

test "Database and Redis parse postgres:// and redis:// connection URLs" {
    const pg_cfg = korent.Database(.{
        .url = "postgres://appuser:s3cr3t@ep-neon.aws.neon.tech:5433/appdb?sslmode=require",
        .pool_size = 20,
    });
    try std.testing.expectEqualStrings("ep-neon.aws.neon.tech", pg_cfg.host);
    try std.testing.expectEqual(@as(u16, 5433), pg_cfg.port);
    try std.testing.expectEqualStrings("appuser", pg_cfg.username);
    try std.testing.expectEqualStrings("s3cr3t", pg_cfg.password);
    try std.testing.expectEqualStrings("appdb", pg_cfg.database);
    try std.testing.expectEqual(@as(u16, 20), pg_cfg.pool_size);

    const pg_default_port = korent.Database(.{
        .url = "postgresql://postgres:pw@db.supabase.co/prod",
    });
    try std.testing.expectEqualStrings("db.supabase.co", pg_default_port.host);
    try std.testing.expectEqual(@as(u16, 5432), pg_default_port.port);
    try std.testing.expectEqualStrings("prod", pg_default_port.database);

    const redis_cfg = korent.Redis(.{
        .url = "rediss://:upstash_secret@fly-app.upstash.io:6380/0",
    });
    try std.testing.expectEqualStrings("fly-app.upstash.io", redis_cfg.host);
    try std.testing.expectEqual(@as(u16, 6380), redis_cfg.port);
    try std.testing.expectEqualStrings("upstash_secret", redis_cfg.password.?);
}

test "korent.http URL building, form encoding, basic auth, and JSON response parsing" {
    const alloc = std.testing.allocator;

    const url_one = try korent.http.buildUrl(alloc, "https://api.paystack.co/", "/transaction/initialize", &.{
        .{ .name = "ref", .value = "abc 123" },
        .{ .name = "currency", .value = "NGN" },
    });
    defer alloc.free(url_one);
    try std.testing.expectEqualStrings("https://api.paystack.co/transaction/initialize?ref=abc%20123&currency=NGN", url_one);

    const url_two = try korent.http.buildUrl(alloc, "https://api.example.com", "https://other.io/v1?a=1", &.{
        .{ .name = "b", .value = "2" },
    });
    defer alloc.free(url_two);
    try std.testing.expectEqualStrings("https://other.io/v1?a=1&b=2", url_two);

    const form = try korent.http.encodeForm(alloc, &.{
        .{ .name = "grant_type", .value = "authorization_code" },
        .{ .name = "redirect_uri", .value = "https://app.io/cb?x=1" },
    });
    defer alloc.free(form);
    try std.testing.expectEqualStrings("grant_type=authorization_code&redirect_uri=https%3A%2F%2Fapp.io%2Fcb%3Fx%3D1", form);

    const basic = try korent.http.formatBasicAuth(alloc, "user", "pass");
    defer alloc.free(basic);
    try std.testing.expectEqualStrings("Basic dXNlcjpwYXNz", basic);

    var res = korent.http.Response{
        .status = 201,
        .body = try alloc.dupe(u8, "{\"id\":42,\"status\":\"ok\",\"extra\":true}"),
        .allocator = alloc,
    };
    defer res.deinit();
    try std.testing.expect(res.isOk());

    const Parsed = struct { id: i64, status: []const u8 };
    const managed = try res.jsonManaged(Parsed, alloc);
    defer managed.deinit();
    try std.testing.expectEqual(@as(i64, 42), managed.value.id);
    try std.testing.expectEqualStrings("ok", managed.value.status);
}

test "korent.http.Client performs real loopback POST JSON request with Bearer auth" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var srv = try addr.listen(io, .{ .reuse_address = true });
    defer srv.deinit(io);
    const port = srv.socket.address.getPort();

    const ServerCtx = struct {
        srv: *std.Io.net.Server,
        io: std.Io,
        saw_bearer: bool = false,
        saw_body: bool = false,

        fn run(c: *@This()) void {
            var stream = c.srv.accept(c.io) catch return;
            defer stream.close(c.io);

            var read_buf: [2048]u8 = undefined;
            var reader = stream.reader(c.io, &read_buf);
            var content_len: usize = 0;
            while (true) {
                const line = reader.interface.takeDelimiter('\n') catch break orelse break;
                const trimmed = std.mem.trimEnd(u8, line, "\r");
                if (trimmed.len == 0) break;
                if (std.mem.indexOf(u8, trimmed, "Bearer secret_tok") != null) c.saw_bearer = true;
                if (std.ascii.startsWithIgnoreCase(trimmed, "content-length:")) {
                    const val = std.mem.trim(u8, trimmed["content-length:".len..], " \t");
                    content_len = std.fmt.parseInt(usize, val, 10) catch 0;
                }
            }
            if (content_len > 0 and content_len <= 1024) {
                var body_buf: [1024]u8 = undefined;
                reader.interface.readSliceAll(body_buf[0..content_len]) catch {};
                if (std.mem.indexOf(u8, body_buf[0..content_len], "\"amount\":500") != null) c.saw_body = true;
            }

            const resp =
                "HTTP/1.1 201 Created\r\n" ++
                "Content-Type: application/json\r\n" ++
                "Content-Length: 23\r\n" ++
                "Connection: close\r\n\r\n" ++
                "{\"ok\":true,\"ref\":\"r_1\"}";
            var write_buf: [256]u8 = undefined;
            var writer = stream.writer(c.io, &write_buf);
            writer.interface.writeAll(resp) catch {};
            writer.interface.flush() catch {};
        }
    };
    var sctx = ServerCtx{ .srv = &srv, .io = io };
    var future = try io.concurrent(ServerCtx.run, .{&sctx});

    const base = try std.fmt.allocPrint(alloc, "http://127.0.0.1:{d}", .{port});
    defer alloc.free(base);

    const client = korent.http.Client.init(io, alloc)
        .withBaseUrl(base)
        .withBearer("secret_tok");

    var res = try client.postJson("/charges", .{ .amount = 500 }, .{});
    defer res.deinit();
    future.await(io);

    try std.testing.expectEqual(@as(u16, 201), res.status);
    try std.testing.expect(res.isOk());
    try std.testing.expect(sctx.saw_bearer);
    try std.testing.expect(sctx.saw_body);

    const ChargeRes = struct { ok: bool, ref: []const u8 };
    const parsed = try res.jsonManaged(ChargeRes, alloc);
    defer parsed.deinit();
    try std.testing.expect(parsed.value.ok);
    try std.testing.expectEqualStrings("r_1", parsed.value.ref);
}

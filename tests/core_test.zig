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
        \\EMPTY_VAR=
    );

    try std.testing.expectEqual(@as(u16, 9090), env.getInt(u16, "PORT", 3000));
    try std.testing.expectEqualStrings("my-super-secret", try env.require("JWT_SECRET"));
    try std.testing.expectEqualStrings("production", env.get("APP_ENV", "dev"));
    try std.testing.expectEqualStrings("127.0.0.1", env.get("DB_HOST", "localhost"));
    try std.testing.expectEqualStrings("fallback", env.get("MISSING_KEY", "fallback"));
    try std.testing.expectEqualStrings("9090", env.getOptional("PORT").?);
    try std.testing.expectEqualStrings("production", env.getOptional("APP_ENV").?);
    try std.testing.expect(env.getOptional("EMPTY_VAR") == null);
    try std.testing.expect(env.getOptional("MISSING_KEY") == null);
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
    const full_model = try std.Io.Dir.cwd().readFileAlloc(io, full_name ++ "/src/apps/accounts/models.zig", allocator, .limited(64 * 1024));
    defer allocator.free(full_model);
    try std.testing.expect(std.mem.indexOf(u8, full_model, "pub const hidden") != null);

    const full_routes = try std.Io.Dir.cwd().readFileAlloc(io, full_name ++ "/src/urls.zig", allocator, .limited(64 * 1024));
    defer allocator.free(full_routes);
    try std.testing.expect(std.mem.indexOf(u8, full_routes, "/api/v1/accounts") != null);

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

test "ctx.http reuses an application connection across request arenas and recovers from an idle close" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var srv = try addr.listen(io, .{});
    const port = srv.socket.address.getPort();
    var closed: std.Io.Event = .unset;

    const Upstream = struct {
        fn run(server: *std.Io.net.Server, first_closed: *std.Io.Event) !void {
            defer server.deinit(io);
            defer first_closed.set(io);
            const first = try server.accept(io);
            defer first.close(io);
            try serve(first, &.{ "/one", "/two" }, &.{ "one", "two" });
            try first.shutdown(io, .send);
            first_closed.set(io);
            const second = try server.accept(io);
            defer second.close(io);
            try serve(second, &.{"/three"}, &.{"tri"});
        }

        fn serve(stream: std.Io.net.Stream, paths: []const []const u8, bodies: []const []const u8) !void {
            var read_buf: [2048]u8 = undefined;
            var write_buf: [256]u8 = undefined;
            var reader = stream.reader(io, &read_buf);
            var writer = stream.writer(io, &write_buf);
            for (paths, bodies) |path, body| {
                var line_buf: [32]u8 = undefined;
                const expected = try std.fmt.bufPrint(&line_buf, "GET {s} HTTP/1.1\r\n", .{path});
                try std.testing.expectEqualStrings(expected, try reader.interface.takeDelimiterInclusive('\n'));
                while (!std.mem.eql(u8, try reader.interface.takeDelimiterInclusive('\n'), "\r\n")) {}
                try writer.interface.print("HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\n{s}", .{body});
                try writer.interface.flush();
            }
        }
    };
    var future = io.concurrent(Upstream.run, .{ &srv, &closed }) catch |err| {
        srv.deinit(io);
        return err;
    };
    defer _ = future.cancel(io) catch {};

    const cfg = korent.Config{};
    var app = korent.AppState.init(io, allocator, &cfg);
    defer app.deinit();
    var url_buf: [40]u8 = undefined;
    const base = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}", .{port});
    for ([_][]const u8{ "/one", "/two" }, [_][]const u8{ "one", "two" }) |path, body| {
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        var ctx = korent.Context{ .req = undefined, .res = undefined, .io = io, .arena = arena.allocator(), .app = &app };
        const response = try ctx.http().withBaseUrl(base).get(path, .{});
        try std.testing.expectEqualStrings(body, response.body);
    }
    try closed.wait(io);
    var ctx = korent.Context{ .req = undefined, .res = undefined, .io = io, .arena = allocator, .app = &app };
    var response = try ctx.http().withBaseUrl(base).get("/three", .{});
    defer response.deinit();
    try std.testing.expectEqualStrings("tri", response.body);
    try future.await(io);
}

test "Context.redirect helpers set Location header and expected 3xx status codes" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var eng = korent.Kora.init(allocator);
    defer eng.deinit();
    try eng.addRoute("users.show", "/users/:id");

    // 1. Default 302 redirect
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        var ctx = korent.Context{ .req = ht.req, .res = ht.res, .arena = ht.arena, .io = io };
        ctx.redirect("/login");
        try std.testing.expectEqual(@as(u16, 302), ht.res.status);
        try std.testing.expectEqualStrings("/login", ht.res.headers.get("Location").?);
        try std.testing.expectEqualStrings("", ht.res.body);
    }

    // 2. Explicit status (307), permanent (301), and See Other (303)
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        var ctx = korent.Context{ .req = ht.req, .res = ht.res, .arena = ht.arena, .io = io };
        ctx.redirectStatus(307, "/v2/items");
        try std.testing.expectEqual(@as(u16, 307), ht.res.status);
        try std.testing.expectEqualStrings("/v2/items", ht.res.headers.get("Location").?);
    }
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        var ctx = korent.Context{ .req = ht.req, .res = ht.res, .arena = ht.arena, .io = io };
        ctx.redirectPermanent("https://korent.dev");
        try std.testing.expectEqual(@as(u16, 301), ht.res.status);
        try std.testing.expectEqualStrings("https://korent.dev", ht.res.headers.get("Location").?);
    }
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        var ctx = korent.Context{ .req = ht.req, .res = ht.res, .arena = ht.arena, .io = io };
        ctx.redirectSeeOther("/dashboard");
        try std.testing.expectEqual(@as(u16, 303), ht.res.status);
        try std.testing.expectEqualStrings("/dashboard", ht.res.headers.get("Location").?);
    }

    // 3. Named-route redirect via redirectTo
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        var ctx = korent.Context{
            .req = ht.req,
            .res = ht.res,
            .arena = ht.arena,
            .io = io,
            .templates = &eng,
        };
        try ctx.redirectTo("users.show", .{ .id = 42, .tab = "profile" });
        try std.testing.expectEqual(@as(u16, 302), ht.res.status);
        try std.testing.expectEqualStrings("/users/42?tab=profile", ht.res.headers.get("Location").?);
    }
}

test "Form(T) extractor decodes URL-encoded bodies and runs validation" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const LoginForm = struct {
        email: korent.validation.EmailField,
        note: korent.validation.StringField(.{ .min_len = 2 }),
        remember: korent.validation.BooleanField = .{ .value = false },
    };

    const H = struct {
        fn submit(ctx: *korent.Context, form: korent.Form(LoginForm)) !void {
            try ctx.ok(.{
                .email = form.data.email.value,
                .note = form.data.note.value,
                .remember = form.data.remember.value,
            });
        }
    };

    const route = korent.Post("/login", H.submit);
    var client = korent.TestClient.init(allocator, .{ .io = io });

    // Valid URL-encoded form with '+' and '%40' percent-encoding
    const ok_res = try client.call(route, .{
        .body = "email=ada%40korent.dev&note=hello+zig%21&remember=true",
    });
    defer allocator.free(ok_res.body);
    try std.testing.expectEqual(@as(u16, 200), ok_res.status);
    try std.testing.expect(std.mem.indexOf(u8, ok_res.body, "\"email\":\"ada@korent.dev\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, ok_res.body, "\"note\":\"hello zig!\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, ok_res.body, "\"remember\":true") != null);

    // Validation failure returns 422
    const invalid_res = try client.call(route, .{
        .body = "email=not-an-email&note=ok",
    });
    defer allocator.free(invalid_res.body);
    try std.testing.expectEqual(@as(u16, 422), invalid_res.status);

    // Missing required field returns 400
    const missing_res = try client.call(route, .{
        .body = "email=ada%40korent.dev",
    });
    defer allocator.free(missing_res.body);
    try std.testing.expectEqual(@as(u16, 400), missing_res.status);
}

test "TestClient.request matches Include routes, params, headers, custom 404/500, and Metrics" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const H = struct {
        fn showUser(ctx: *korent.Context, id: u64) !void {
            try ctx.ok(.{ .id = id });
        }
        fn goHome(ctx: *korent.Context) !void {
            ctx.redirect("/home");
        }
        fn boom(_: *korent.Context) !void {
            return error.Exploded;
        }
        fn custom404(ctx: *korent.Context) !void {
            ctx.htmlStatus(404, "<h1>Custom 404</h1>");
        }
        fn custom500(ctx: *korent.Context, _: anyerror) void {
            ctx.htmlStatus(500, "<h1>Custom 500</h1>");
        }
    };

    const api_routes = comptime korent.Routes(.{
        korent.Get("/users/:id", H.showUser),
        korent.Get("/go", H.goHome),
        korent.Get("/boom", H.boom),
    });
    const routes = comptime korent.Routes(.{
        korent.Include("/api/v1", api_routes),
    });

    var metrics = korent.Metrics{};
    var client = korent.TestClient.init(allocator, .{
        .io = io,
        .not_found_handler = H.custom404,
        .error_handler = H.custom500,
        .metrics = &metrics,
    });

    const r1 = try client.request(routes, .GET, "/api/v1/users/99", .{});
    defer r1.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 200), r1.status);
    try std.testing.expectEqualStrings("{\"id\":99}", r1.body);
    try std.testing.expect(r1.header("X-Request-ID") != null);

    const r2 = try client.request(routes, .GET, "/api/v1/go", .{});
    defer r2.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 302), r2.status);
    try std.testing.expectEqualStrings("/home", r2.header("Location").?);

    const r404 = try client.request(routes, .GET, "/does-not-exist", .{});
    defer r404.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 404), r404.status);
    try std.testing.expectEqualStrings("<h1>Custom 404</h1>", r404.body);

    const r500 = try client.request(routes, .GET, "/api/v1/boom", .{});
    defer r500.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 500), r500.status);
    try std.testing.expectEqualStrings("<h1>Custom 500</h1>", r500.body);

    const prom = try metrics.formatPrometheus(allocator);
    defer allocator.free(prom);
    try std.testing.expect(std.mem.indexOf(u8, prom, "korent_http_requests_total 3") != null);
    try std.testing.expect(std.mem.indexOf(u8, prom, "korent_http_responses_total{class=\"2xx\"} 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, prom, "korent_http_responses_total{class=\"3xx\"} 1") != null);
}

test "MemoryRateLimiter enforces fixed-window limits and trust_proxy X-Forwarded-For" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var limiter = korent.MemoryRateLimiter.init(io, allocator, 64);
    defer limiter.deinit();

    // Deterministic window reset test
    try std.testing.expectEqual(@as(u64, 1), try limiter.hitAt("rl:1.2.3.4", 60, 1000));
    try std.testing.expectEqual(@as(u64, 2), try limiter.hitAt("rl:1.2.3.4", 60, 1030));
    try std.testing.expectEqual(@as(u64, 1), try limiter.hitAt("rl:1.2.3.4", 60, 1060));

    // Integration with Handler + trust_proxy
    const H = struct {
        fn ping(ctx: *korent.Context) !void {
            try ctx.ok(.{ .ok = true });
        }
    };
    const route = korent.Get("/ping", H.ping);
    var client = korent.TestClient.init(allocator, .{
        .io = io,
        .rate_limit = .{ .max_requests = 2, .window_seconds = 60, .trust_proxy = true },
        .rate_limiter = &limiter,
    });

    const a1 = try client.call(route, .{ .headers = &.{.{ "x-forwarded-for", "203.0.113.10, 10.0.0.1" }} });
    defer allocator.free(a1.body);
    try std.testing.expectEqual(@as(u16, 200), a1.status);

    const a2 = try client.call(route, .{ .headers = &.{.{ "x-forwarded-for", "203.0.113.10" }} });
    defer allocator.free(a2.body);
    try std.testing.expectEqual(@as(u16, 200), a2.status);

    const a3 = try client.call(route, .{ .headers = &.{.{ "x-forwarded-for", "203.0.113.10" }} });
    defer allocator.free(a3.body);
    try std.testing.expectEqual(@as(u16, 429), a3.status);

    // Different client IP via X-Forwarded-For gets its own bucket
    const b1 = try client.call(route, .{ .headers = &.{.{ "x-forwarded-for", "203.0.113.99" }} });
    defer allocator.free(b1.body);
    try std.testing.expectEqual(@as(u16, 200), b1.status);
}

test "Context.sendFile and download serve files and sanitize Content-Disposition" {
    const io = std.testing.io;

    const test_dir = ".zig-cache/korent_download_test";
    const file_path = test_dir ++ "/report.txt";
    try std.Io.Dir.cwd().createDirPath(io, test_dir);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = file_path, .data = "hello report" });
    defer std.Io.Dir.cwd().deleteFile(io, file_path) catch {};

    var ht = httpz.testing.init(.{});
    defer ht.deinit();
    var ctx = korent.Context{ .req = ht.req, .res = ht.res, .arena = ht.arena, .io = io };

    try ctx.download(file_path, "q1\"\r\n/report.txt");
    try std.testing.expectEqual(@as(u16, 200), ht.res.status);
    try std.testing.expectEqualStrings("hello report", ht.res.body);
    try std.testing.expectEqualStrings("attachment; filename=\"q1report.txt\"", ht.res.headers.get("Content-Disposition").?);
}

test "Query(T) typed whereEq/whereGt filters build parameterized SQL" {
    const allocator = std.testing.allocator;
    const User = struct {
        pub const table_name = "users";
        pub const hidden = .{"password_hash"};
        id: i64,
        email: []const u8,
        age: i32,
        password_hash: []const u8,
    };

    const Q = korent.Query(User);
    const q = (Q{ .allocator = allocator })
        .whereEq(.email, "ada@korent.dev")
        .whereGt(.age, 18)
        .orderBy(.id, .desc)
        .limit(10);

    const sql = try q.buildFilteredSql();
    defer allocator.free(sql);
    try std.testing.expectEqualStrings(
        "SELECT id, email, age FROM users WHERE email = $1 AND age > $2 ORDER BY id DESC LIMIT 10",
        sql,
    );
}

test "Laravel-style error negotiation renders HTML debug/prod/Kora pages for browsers and JSON for APIs" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const H = struct {
        fn secret(ctx: *korent.Context) !void {
            return ctx.abort(403, "Admins only");
        }
        fn explode(_: *korent.Context) !void {
            return error.DatabaseDown;
        }
    };

    const routes = comptime korent.Routes(.{
        korent.Get("/secret", H.secret),
        korent.Get("/explode", H.explode),
    });

    // 1. Browser in debug mode gets Ignition-style HTML with redacted Authorization
    var debug_client = korent.TestClient.init(allocator, .{ .io = io, .debug = true });
    const dbg_res = try debug_client.request(routes, .GET, "/explode", .{
        .headers = &.{
            .{ "accept", "text/html" },
            .{ "authorization", "Bearer super-secret-token" },
        },
    });
    defer dbg_res.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 500), dbg_res.status);
    try std.testing.expect(std.mem.indexOf(u8, dbg_res.body, "DatabaseDown") != null);
    try std.testing.expect(std.mem.indexOf(u8, dbg_res.body, "[REDACTED]") != null);
    try std.testing.expect(std.mem.indexOf(u8, dbg_res.body, "super-secret-token") == null);

    // 2. API client gets JSON from ctx.abort(403, ...)
    const api_res = try debug_client.request(routes, .GET, "/secret", .{
        .headers = &.{.{ "accept", "application/json" }},
    });
    defer api_res.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 403), api_res.status);
    try std.testing.expectEqualStrings("{\"detail\":\"Admins only\"}", api_res.body);

    // 3. Browser with custom Kora `errors/404.kora.html` template renders it automatically
    var eng = korent.Kora.init(allocator);
    defer eng.deinit();
    try eng.addTemplate("errors/404.kora.html", "<p>Missing { path }: { status }</p>");

    var prod_client = korent.TestClient.init(allocator, .{ .io = io, .debug = false, .templates = &eng });
    const kora_404 = try prod_client.request(routes, .GET, "/nope", .{
        .headers = &.{.{ "accept", "text/html" }},
    });
    defer kora_404.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 404), kora_404.status);
    try std.testing.expectEqualStrings("<p>Missing /nope: 404</p>", kora_404.body);
}

test "Signed FlashBag cookie round-trip, tamper rejection, and Kora auto-injection" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const secret = "0123456789abcdef0123456789abcdef";

    const bag = korent.FlashBag{
        .messages = &.{.{ .key = "success", .value = "Saved!" }},
        .errors = &.{.{ .key = "email", .value = "Invalid email" }},
        .old = &.{.{ .key = "email", .value = "bad@" }},
    };
    const encoded = try korent.flash.encode(allocator, bag, secret);
    defer allocator.free(encoded);

    // Tampered cookie is rejected (returns empty bag)
    const tampered = try allocator.dupe(u8, encoded);
    defer allocator.free(tampered);
    tampered[0] = if (tampered[0] == 'a') 'b' else 'a';
    const bad_bag = korent.flash.decode(allocator, tampered, secret);
    try std.testing.expect(bad_bag.isEmpty());

    // Valid cookie is automatically injected into Kora templates as {flash}, {errors}, {old}
    var eng = korent.Kora.init(allocator);
    defer eng.deinit();
    try eng.addTemplate("form.kora", "{ flash.success }|{ errors.email }|{ old.email }");

    const cookie_hdr = try std.fmt.allocPrint(allocator, "{s}={s}", .{ korent.flash.cookie_name, encoded });
    defer allocator.free(cookie_hdr);

    var ht = httpz.testing.init(.{});
    defer ht.deinit();
    ht.header("cookie", cookie_hdr);

    var ctx = korent.Context{
        .req = ht.req,
        .res = ht.res,
        .arena = ht.arena,
        .io = io,
        .auth = .{ .jwt_secret = secret },
        .templates = &eng,
    };
    try ctx.render("form.kora", .{});
    try std.testing.expectEqualStrings("Saved!|Invalid email|bad@", ht.res.body);
    try std.testing.expect(std.mem.indexOf(u8, ht.res.headers.get("Set-Cookie").?, "Max-Age=0") != null);
}

test "korent.utils slugify, truncate, maskEmail, random tokens, and safe redirects" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const slug = try korent.utils.slugify(allocator, "  Hello, Zig World! 2026  ");
    defer allocator.free(slug);
    try std.testing.expectEqualStrings("hello-zig-world-2026", slug);

    const trunc = try korent.utils.truncate(allocator, "Korent Framework", 10);
    defer allocator.free(trunc);
    try std.testing.expectEqualStrings("Korent ...", trunc);

    const masked = try korent.utils.maskEmail(allocator, "ada@korent.dev");
    defer allocator.free(masked);
    try std.testing.expectEqualStrings("a**@korent.dev", masked);

    const hex_tok = try korent.utils.randomHex(io, allocator, 16);
    defer allocator.free(hex_tok);
    try std.testing.expectEqual(@as(usize, 32), hex_tok.len);

    const b64_tok = try korent.utils.randomToken(io, allocator, 24);
    defer allocator.free(b64_tok);
    try std.testing.expectEqual(@as(usize, 32), b64_tok.len);

    try std.testing.expect(korent.utils.isSafeRedirectUrl("/dashboard?tab=1"));
    try std.testing.expect(!korent.utils.isSafeRedirectUrl("//evil.com/phish"));
    try std.testing.expect(!korent.utils.isSafeRedirectUrl("https://evil.com"));
}

test "Static serves weak ETag and returns 304 Not Modified on matching If-None-Match" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const test_dir = ".zig-cache/korent_etag_test";
    try std.Io.Dir.cwd().createDirPath(io, test_dir);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = test_dir ++ "/app.js", .data = "console.log(1);" });
    defer std.Io.Dir.cwd().deleteFile(io, test_dir ++ "/app.js") catch {};

    const routes = comptime korent.Routes(.{
        korent.Static("/assets", test_dir),
    });
    var client = korent.TestClient.init(allocator, .{ .io = io });

    const first = try client.request(routes, .GET, "/assets/app.js", .{});
    defer first.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 200), first.status);
    const etag = first.header("ETag").?;
    try std.testing.expect(std.mem.startsWith(u8, etag, "W/\""));

    const second = try client.request(routes, .GET, "/assets/app.js", .{
        .headers = &.{.{ "if-none-match", etag }},
    });
    defer second.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 304), second.status);
    try std.testing.expectEqualStrings("", second.body);
}

test "korent.str provides ergonomic comparisons, slicing, and transformations" {
    const allocator = std.testing.allocator;
    const s = korent.str;

    try std.testing.expect(s.eql("zig", "zig"));
    try std.testing.expect(s.equal("zig", "zig"));
    try std.testing.expect(!s.eql("zig", "Zig"));
    try std.testing.expect(s.eqlIgnoreCase("Korent", "korent"));
    try std.testing.expect(s.isEmpty(""));
    try std.testing.expect(s.isBlank(" \t\r\n "));
    try std.testing.expect(!s.isBlank(" a "));

    try std.testing.expect(s.startsWith("/api/v1/users", "/api/"));
    try std.testing.expect(s.endsWith("photo.png", ".png"));
    try std.testing.expect(s.contains("hello world", "world"));
    try std.testing.expect(s.containsIgnoreCase("Hello Korent", "korent"));
    try std.testing.expectEqual(@as(?usize, 6), s.indexOf("hello world", "world"));
    try std.testing.expectEqual(@as(usize, 2), s.count("a-b-a", "a"));

    try std.testing.expectEqualStrings("hi", s.trim("  hi\n"));
    try std.testing.expectEqualStrings("users", s.stripPrefix("/api/users", "/api/"));
    try std.testing.expectEqualStrings("index", s.stripSuffix("index.html", ".html"));
    try std.testing.expectEqualStrings("ada", s.before("ada@korent.dev", "@").?);
    try std.testing.expectEqualStrings("korent.dev", s.after("ada@korent.dev", "@").?);

    const low = try s.lower(allocator, "KoReNt");
    defer allocator.free(low);
    try std.testing.expectEqualStrings("korent", low);

    const up = try s.upper(allocator, "korent");
    defer allocator.free(up);
    try std.testing.expectEqualStrings("KORENT", up);

    const cap = try s.capitalize(allocator, "hELLO");
    defer allocator.free(cap);
    try std.testing.expectEqualStrings("Hello", cap);

    const rep = try s.replace(allocator, "a_b_c", "_", "-");
    defer allocator.free(rep);
    try std.testing.expectEqualStrings("a-b-c", rep);

    const joined = try s.join(allocator, ", ", &.{ "zig", "http", "db" });
    defer allocator.free(joined);
    try std.testing.expectEqualStrings("zig, http, db", joined);

    const parts = try s.split(allocator, "a,b,c", ",");
    defer allocator.free(parts);
    try std.testing.expectEqual(@as(usize, 3), parts.len);
    try std.testing.expectEqualStrings("b", parts[1]);

    const rep_str = try s.repeat(allocator, "ha", 3);
    defer allocator.free(rep_str);
    try std.testing.expectEqualStrings("hahaha", rep_str);
}

test "korent.date parses ISO-8601, formats UTC, performs arithmetic, and diffForHumans" {
    const allocator = std.testing.allocator;
    const DateTime = korent.DateTime;

    // 1. Parse ISO-8601 with Z, timezone offset, and leap year validation
    const dt = try DateTime.parseIso8601("2026-12-09T10:45:43Z");
    try std.testing.expectEqual(@as(i32, 2026), dt.year);
    try std.testing.expectEqual(@as(u8, 12), dt.month);
    try std.testing.expectEqual(@as(u8, 9), dt.day);
    try std.testing.expectEqual(korent.date.Weekday.wednesday, dt.weekday());

    var iso_buf: [20]u8 = undefined;
    try std.testing.expectEqualStrings("2026-12-09T10:45:43Z", dt.formatIso8601Buf(&iso_buf));

    const shifted = try DateTime.parseIso8601("2026-12-09T11:45:43+01:00");
    try std.testing.expectEqual(dt.toTimestamp(), shifted.toTimestamp());

    try std.testing.expectError(error.InvalidDate, DateTime.parseDate("2025-02-29"));
    const leap = try DateTime.parseDate("2024-02-29");
    try std.testing.expectEqual(@as(u8, 29), leap.day);

    // 2. Round-trip timestamp & Carbon-style arithmetic
    const next_week = dt.addDays(7);
    try std.testing.expectEqual(@as(u8, 16), next_week.day);
    try std.testing.expect(dt.isBefore(next_week));
    try std.testing.expectEqual(@as(i64, 7 * 86400), next_week.diffSeconds(dt));

    // 3. JSON round-trip
    const json = try std.json.Stringify.valueAlloc(allocator, dt, .{});
    defer allocator.free(json);
    try std.testing.expectEqualStrings("\"2026-12-09T10:45:43Z\"", json);
    const parsed = try std.json.parseFromSlice(DateTime, allocator, json, .{});
    defer parsed.deinit();
    try std.testing.expectEqual(dt.toTimestamp(), parsed.value.toTimestamp());

    // 4. diffForHumans
    const h1 = try korent.date.diffForHumans(allocator, 1000, 1005);
    defer allocator.free(h1);
    try std.testing.expectEqualStrings("just now", h1);

    const h2 = try korent.date.diffForHumans(allocator, 1000, 1300);
    defer allocator.free(h2);
    try std.testing.expectEqualStrings("5 minutes ago", h2);

    const h3 = try korent.date.diffForHumans(allocator, 1000 + 2 * 86400, 1000);
    defer allocator.free(h3);
    try std.testing.expectEqualStrings("in 2 days", h3);
}

test "multipart.parseWithOptions enforces allowed_types, wildcards, and allowed_extensions" {
    const allocator = std.testing.allocator;
    const ct = "multipart/form-data; boundary=----KorentTest";
    const body =
        "------KorentTest\r\n" ++
        "Content-Disposition: form-data; name=\"avatar\"; filename=\"photo.PNG\"\r\n" ++
        "Content-Type: image/png; charset=binary\r\n" ++
        "\r\n" ++
        "PNGDATA\r\n" ++
        "------KorentTest--\r\n";

    // Exact MIME + case-insensitive extension (with or without leading dot)
    const ok_form = try korent.multipart.parseWithOptions(allocator, ct, body, .{
        .max_file_bytes = 1024,
        .allowed_types = &.{ "image/png", "image/jpeg" },
        .allowed_extensions = &.{ "png", ".jpg" },
    });
    defer {
        allocator.free(ok_form.fields);
        allocator.free(ok_form.files);
    }
    const f = ok_form.file("avatar").?;
    try std.testing.expectEqualStrings("PNGDATA", f.data);

    // Wildcard MIME ("image/*")
    const wild_form = try korent.multipart.parseWithOptions(allocator, ct, body, .{
        .allowed_types = &.{"image/*"},
    });
    defer {
        allocator.free(wild_form.fields);
        allocator.free(wild_form.files);
    }
    try std.testing.expect(wild_form.file("avatar") != null);

    // Rejected MIME type
    try std.testing.expectError(
        error.UnsupportedFileType,
        korent.multipart.parseWithOptions(allocator, ct, body, .{
            .allowed_types = &.{"application/pdf"},
        }),
    );

    // Rejected extension even when MIME matches
    try std.testing.expectError(
        error.UnsupportedFileType,
        korent.multipart.parseWithOptions(allocator, ct, body, .{
            .allowed_types = &.{"image/*"},
            .allowed_extensions = &.{".jpg"},
        }),
    );

    // Per-field validation via fileChecked
    try std.testing.expect((try ok_form.fileChecked("avatar", .{
        .allowed_types = &.{"image/*"},
        .allowed_extensions = &.{".png"},
    })) != null);
    try std.testing.expectError(
        error.UnsupportedFileType,
        ok_form.fileChecked("avatar", .{ .allowed_types = &.{"application/pdf"} }),
    );
}

test "cli.makeMigration generates Laravel-style Blueprint migration files" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    // 1. Naming convention inference
    const t1 = korent.cli.inferMigrationTarget("create_posts_table", .{});
    try std.testing.expectEqual(korent.cli.MigrationKind.create, t1.kind);
    try std.testing.expectEqualStrings("posts", t1.table.?);

    const t2 = korent.cli.inferMigrationTarget("add_bio_to_users_table", .{});
    try std.testing.expectEqual(korent.cli.MigrationKind.alter, t2.kind);
    try std.testing.expectEqualStrings("users", t2.table.?);

    const t3 = korent.cli.inferMigrationTarget("remove_legacy_from_orders", .{});
    try std.testing.expectEqual(korent.cli.MigrationKind.alter, t3.kind);
    try std.testing.expectEqualStrings("orders", t3.table.?);

    const t4 = korent.cli.inferMigrationTarget("seed_roles", .{});
    try std.testing.expectEqual(korent.cli.MigrationKind.blank, t4.kind);
    try std.testing.expect(t4.table == null);

    // 2. Generate create migration file on disk
    const out_dir = ".zig-cache/korent_make_migration_test";
    const created_path = try korent.cli.makeMigration(io, allocator, "create_posts_table", .{
        .dir = out_dir,
        .version = 20261209150000,
    });
    defer allocator.free(created_path);
    defer std.Io.Dir.cwd().deleteFile(io, created_path) catch {};

    const content = try std.Io.Dir.cwd().readFileAlloc(io, created_path, allocator, .limited(64 * 1024));
    defer allocator.free(content);
    try std.testing.expect(std.mem.indexOf(u8, content, ".version = 20261209150000,") != null);
    try std.testing.expect(std.mem.indexOf(u8, content, "try s.create(\"posts\", struct {") != null);
    try std.testing.expect(std.mem.indexOf(u8, content, "try s.dropIfExists(\"posts\");") != null);

    // 3. Generate alter migration file via explicit --table
    const alter_path = try korent.cli.makeMigration(io, allocator, "add_avatar", .{
        .dir = out_dir,
        .alter_table = "users",
        .version = 20261209150001,
    });
    defer allocator.free(alter_path);
    defer std.Io.Dir.cwd().deleteFile(io, alter_path) catch {};

    const alter_content = try std.Io.Dir.cwd().readFileAlloc(io, alter_path, allocator, .limited(64 * 1024));
    defer allocator.free(alter_content);
    try std.testing.expect(std.mem.indexOf(u8, alter_content, "try s.alter(\"users\", struct {") != null);

    // 4. Reject unsafe migration / table names
    try std.testing.expectError(
        error.InvalidMigrationName,
        korent.cli.makeMigration(io, allocator, "../evil", .{ .dir = out_dir }),
    );
    try std.testing.expectError(
        error.InvalidTableName,
        korent.cli.makeMigration(io, allocator, "bad_table", .{ .dir = out_dir, .create_table = "1invalid" }),
    );
}

test "static.mimeType handles uppercase/mixed-case extensions cleanly" {
    try std.testing.expectEqual(httpz.ContentType.PNG, korent.static.mimeType("logo.PNG"));
    try std.testing.expectEqual(httpz.ContentType.CSS, korent.static.mimeType("app.Css"));
    try std.testing.expectEqual(httpz.ContentType.JSON, korent.static.mimeType("data.JSON"));
    try std.testing.expectEqual(httpz.ContentType.HTML, korent.static.mimeType("index.HTML"));
    try std.testing.expectEqual(httpz.ContentType.WOFF2, korent.static.mimeType("inter.WOFF2"));
    try std.testing.expectEqual(httpz.ContentType.BINARY, korent.static.mimeType("blob.UNKNOWN"));
    try std.testing.expectEqual(httpz.ContentType.BINARY, korent.static.mimeType("README"));
}

test "Route.name().returns() preserves logical route name on RouteMeta" {
    const UserOut = struct { id: korent.Uuid };
    const r = korent.Get("/users/:user_id", testGetUser)
        .name("users.show")
        .returns(UserOut);

    try std.testing.expectEqualStrings("users.show", r.path.meta.name.?);
    try std.testing.expect(r.path.meta.response != null);
}

test "Form extractor decodes percent-encoded strings, validated fields, duplicates, and unknown keys" {
    const alloc = std.testing.allocator;
    const FormDto = struct {
        email: korent.validation.EmailField,
        age: i64,
        remember: bool = false,
        note: ?[]const u8 = null,
    };
    const S = struct {
        fn submit(ctx: *korent.Context, form: korent.Form(FormDto)) !void {
            try ctx.ok(.{
                .email = form.data.email.value,
                .age = form.data.age,
                .remember = form.data.remember,
                .note = form.data.note orelse "",
            });
        }
    };

    var client = korent.TestClient.init(alloc, .{ .io = std.testing.io });
    const route = korent.Post("/submit", S.submit);

    const res = try client.call(route, .{
        .body = "email=ada%40example.com&age=10&age=42&remember=true&extra=ignore&note=hello+world",
    });
    defer alloc.free(res.body);

    try std.testing.expectEqual(@as(u16, 200), res.status);
    try std.testing.expect(std.mem.indexOf(u8, res.body, "\"email\":\"ada@example.com\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, res.body, "\"age\":42") != null);
    try std.testing.expect(std.mem.indexOf(u8, res.body, "\"remember\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, res.body, "\"note\":\"hello world\"") != null);
}

test "TestClient does not match /:id on root / and matches bare /* wildcard" {
    const alloc = std.testing.allocator;
    const S = struct {
        fn showItem(ctx: *korent.Context, id: []const u8) !void {
            try ctx.ok(.{ .id = id });
        }
        fn fallback(ctx: *korent.Context) void {
            ctx.html("wildcard");
        }
    };

    const item_only = korent.Routes(.{
        korent.Get("/:id", S.showItem),
    });
    var client = korent.TestClient.init(alloc, .{ .io = std.testing.io });

    const root_miss = try client.request(item_only, .GET, "/", .{});
    defer root_miss.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 404), root_miss.status);

    const bare_wild = korent.Routes(.{
        korent.Get("/*", S.fallback),
    });
    const wild_hit = try client.request(bare_wild, .GET, "/assets/app.js", .{});
    defer wild_hit.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 200), wild_hit.status);
    try std.testing.expectEqualStrings("wildcard", wild_hit.body);
}

test "middleware gzip compression handles Accept-Encoding, content types, min_bytes, and roundtrip decompression" {
    const alloc = std.testing.allocator;

    // 1. Accept-Encoding parsing
    try std.testing.expect(korent.middleware.acceptsGzip("gzip"));
    try std.testing.expect(korent.middleware.acceptsGzip("br, gzip, deflate"));
    try std.testing.expect(korent.middleware.acceptsGzip("GZIP;q=0.5"));
    try std.testing.expect(!korent.middleware.acceptsGzip("gzip;q=0"));
    try std.testing.expect(!korent.middleware.acceptsGzip("gzip;q=0.0"));
    try std.testing.expect(!korent.middleware.acceptsGzip("deflate, br"));
    try std.testing.expect(!korent.middleware.acceptsGzip(null));

    // 2. Content-type eligibility
    try std.testing.expect(korent.middleware.isCompressibleContentType(.JSON, null));
    try std.testing.expect(korent.middleware.isCompressibleContentType(.HTML, null));
    try std.testing.expect(korent.middleware.isCompressibleContentType(null, "application/problem+json; charset=utf-8"));
    try std.testing.expect(!korent.middleware.isCompressibleContentType(.PNG, null));
    try std.testing.expect(!korent.middleware.isCompressibleContentType(.BINARY, null));

    // 3. End-to-end TestClient compression for both res.buffer (JSON) and res.body (HTML)
    const repeated: [2048]u8 = @splat('a');
    const S = struct {
        const big_str: []const u8 = &repeated;
        fn bigJson(ctx: *korent.Context) !void {
            try ctx.ok(.{ .payload = big_str });
        }
        fn bigHtml(ctx: *korent.Context) void {
            ctx.html(big_str);
        }
        fn smallText(ctx: *korent.Context) void {
            ctx.res.content_type = .TEXT;
            ctx.res.body = "tiny";
        }
        fn bigBinary(ctx: *korent.Context) void {
            ctx.res.content_type = .PNG;
            ctx.res.body = big_str;
        }
    };

    const routes = korent.Routes(.{
        korent.Get("/json", S.bigJson),
        korent.Get("/html", S.bigHtml),
        korent.Get("/small", S.smallText),
        korent.Get("/png", S.bigBinary),
    });

    var client = korent.TestClient.init(alloc, .{
        .io = std.testing.io,
        .compression = korent.Compression(.{ .min_bytes = 256, .level = .fastest }),
    });

    // Large JSON with Accept-Encoding: gzip -> compressed & roundtrips cleanly
    const json_res = try client.request(routes, .GET, "/json", .{
        .headers = &.{.{ "accept-encoding", "gzip, deflate" }},
    });
    defer json_res.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 200), json_res.status);
    try std.testing.expectEqualStrings("gzip", json_res.header("content-encoding").?);
    try std.testing.expectEqualStrings("Accept-Encoding", json_res.header("vary").?);
    try std.testing.expect(json_res.body.len < 200);

    // Decompress with std.compress.flate.Decompress and verify exact payload
    const expected_json = try std.fmt.allocPrint(alloc, "{{\"payload\":\"{s}\"}}", .{&repeated});
    defer alloc.free(expected_json);
    var in_reader = std.Io.Reader.fixed(json_res.body);
    const dec_buf = try alloc.alloc(u8, std.compress.flate.max_window_len);
    defer alloc.free(dec_buf);
    var decomp = std.compress.flate.Decompress.init(&in_reader, .gzip, dec_buf);
    var out_aw = std.Io.Writer.Allocating.init(alloc);
    defer out_aw.deinit();
    _ = try decomp.reader.streamRemaining(&out_aw.writer);
    try std.testing.expectEqualStrings(expected_json, out_aw.written());

    // Large HTML with Accept-Encoding: gzip -> compressed
    const html_res = try client.request(routes, .GET, "/html", .{
        .headers = &.{.{ "accept-encoding", "gzip" }},
    });
    defer html_res.deinit(alloc);
    try std.testing.expectEqualStrings("gzip", html_res.header("content-encoding").?);
    try std.testing.expect(html_res.body.len < 200);

    // Without Accept-Encoding -> uncompressed, still sets Vary: Accept-Encoding
    const plain_res = try client.request(routes, .GET, "/html", .{});
    defer plain_res.deinit(alloc);
    try std.testing.expect(plain_res.header("content-encoding") == null);
    try std.testing.expectEqualStrings("Accept-Encoding", plain_res.header("vary").?);
    try std.testing.expectEqualStrings(&repeated, plain_res.body);

    // Small response below min_bytes -> uncompressed
    const small_res = try client.request(routes, .GET, "/small", .{
        .headers = &.{.{ "accept-encoding", "gzip" }},
    });
    defer small_res.deinit(alloc);
    try std.testing.expect(small_res.header("content-encoding") == null);
    try std.testing.expectEqualStrings("tiny", small_res.body);

    // Binary PNG response -> skipped
    const png_res = try client.request(routes, .GET, "/png", .{
        .headers = &.{.{ "accept-encoding", "gzip" }},
    });
    defer png_res.deinit(alloc);
    try std.testing.expect(png_res.header("content-encoding") == null);
    try std.testing.expectEqualStrings(&repeated, png_res.body);
}

test "middleware zstd, deflate, and custom brotli compression negotiation and roundtrip" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    // 1. Accept-Encoding negotiation priority & q-values
    const default_cfg = korent.Compression(.{});
    try std.testing.expectEqual(korent.CompressionEncoding.zstd, korent.middleware.negotiateEncoding("gzip, deflate, br, zstd", default_cfg).?);
    try std.testing.expectEqual(korent.CompressionEncoding.gzip, korent.middleware.negotiateEncoding("zstd;q=0.5, gzip;q=0.9", default_cfg).?);
    try std.testing.expectEqual(korent.CompressionEncoding.deflate, korent.middleware.negotiateEncoding("zstd;q=0, gzip;q=0, deflate", default_cfg).?);
    try std.testing.expectEqual(korent.CompressionEncoding.zstd, korent.middleware.negotiateEncoding("*", default_cfg).?);
    try std.testing.expect(korent.middleware.negotiateEncoding("identity", default_cfg) == null);

    // 2. Roundtrip zstd compression on repetitive JSON payload via std.compress.zstd.Decompress
    var payload_buf: [2048]u8 = undefined;
    const pattern = "{\"id\":42,\"framework\":\"Korent\",\"status\":\"ok\",\"tags\":[\"zig\",\"web\",\"orm\"]},";
    var pos: usize = 0;
    while (pos + pattern.len <= payload_buf.len) : (pos += pattern.len) {
        @memcpy(payload_buf[pos .. pos + pattern.len], pattern);
    }
    const sample = payload_buf[0..pos];

    const zstd_bytes = try korent.middleware.zstdCompress(alloc, sample, .fastest);
    defer alloc.free(zstd_bytes);
    try std.testing.expect(zstd_bytes.len < sample.len / 2);

    var z_in = std.Io.Reader.fixed(zstd_bytes);
    const z_window = try alloc.alloc(u8, std.compress.zstd.default_window_len + std.compress.zstd.block_size_max);
    defer alloc.free(z_window);
    var z_decomp = std.compress.zstd.Decompress.init(&z_in, z_window, .{});
    var z_out = std.Io.Writer.Allocating.init(alloc);
    defer z_out.deinit();
    _ = try z_decomp.reader.streamRemaining(&z_out.writer);
    try std.testing.expectEqualStrings(sample, z_out.written());

    // 3. Roundtrip empty and incompressible payloads with zstd
    const empty_zstd = try korent.middleware.zstdCompress(alloc, "", .fastest);
    defer alloc.free(empty_zstd);
    var empty_in = std.Io.Reader.fixed(empty_zstd);
    var empty_decomp = std.compress.zstd.Decompress.init(&empty_in, z_window, .{});
    var empty_out = std.Io.Writer.Allocating.init(alloc);
    defer empty_out.deinit();
    _ = try empty_decomp.reader.streamRemaining(&empty_out.writer);
    try std.testing.expectEqualStrings("", empty_out.written());

    // 4. End-to-end TestClient negotiation for zstd, deflate, and custom brotli_encoder
    const H = struct {
        fn bigJson(ctx: *korent.Context) !void {
            var buf: [2048]u8 = undefined;
            const pat = "Korent zstd & deflate compression test payload! ";
            var p: usize = 0;
            while (p + pat.len <= buf.len) : (p += pat.len) {
                @memcpy(buf[p .. p + pat.len], pat);
            }
            try ctx.ok(.{ .data = buf[0..p] });
        }

        fn mockBrotli(a: std.mem.Allocator, input: []const u8, _: korent.CompressionLevel) ![]u8 {
            _ = input;
            return a.dupe(u8, "BR-MOCK-SMALL");
        }
    };

    const routes = korent.Routes(.{
        korent.Get("/data", H.bigJson),
    });

    var client = korent.TestClient.init(alloc, .{
        .io = io,
        .compression = korent.Compression(.{ .min_bytes = 256, .level = .fastest }),
    });

    // Client prefers zstd + gzip -> selects zstd
    const z_res = try client.request(routes, .GET, "/data", .{
        .headers = &.{.{ "accept-encoding", "gzip, zstd" }},
    });
    defer z_res.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 200), z_res.status);
    try std.testing.expectEqualStrings("zstd", z_res.header("content-encoding").?);
    try std.testing.expectEqualStrings("Accept-Encoding", z_res.header("vary").?);
    try std.testing.expect(z_res.body.len < 400);

    // Client only accepts deflate -> selects deflate & roundtrips via zlib
    const d_res = try client.request(routes, .GET, "/data", .{
        .headers = &.{.{ "accept-encoding", "deflate" }},
    });
    defer d_res.deinit(alloc);
    try std.testing.expectEqualStrings("deflate", d_res.header("content-encoding").?);
    var d_in = std.Io.Reader.fixed(d_res.body);
    const d_buf = try alloc.alloc(u8, std.compress.flate.max_window_len);
    defer alloc.free(d_buf);
    var d_decomp = std.compress.flate.Decompress.init(&d_in, .zlib, d_buf);
    var d_out = std.Io.Writer.Allocating.init(alloc);
    defer d_out.deinit();
    _ = try d_decomp.reader.streamRemaining(&d_out.writer);
    try std.testing.expect(std.mem.indexOf(u8, d_out.written(), "Korent zstd & deflate") != null);

    // Custom Brotli encoder hook -> prefers br when Accept-Encoding includes br
    var br_client = korent.TestClient.init(alloc, .{
        .io = io,
        .compression = korent.Compression(.{
            .min_bytes = 256,
            .brotli_encoder = H.mockBrotli,
        }),
    });

    const br_res = try br_client.request(routes, .GET, "/data", .{
        .headers = &.{.{ "accept-encoding", "gzip, br, zstd" }},
    });
    defer br_res.deinit(alloc);
    try std.testing.expectEqualStrings("br", br_res.header("content-encoding").?);
    try std.testing.expectEqualStrings("BR-MOCK-SMALL", br_res.body);
}

test "server-side Session lifecycle (save, load, regenerate, destroy) and Kora csrf_field helper" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    var mem_cache = korent.MemoryCacheStore.init(io, alloc, 128);
    defer mem_cache.deinit();

    var kora_eng = korent.Kora.init(alloc);
    defer kora_eng.deinit();
    try kora_eng.addTemplate("form.html", "<form>{! csrf_field() !}<span>{csrf_token()}</span></form>");

    const S = struct {
        fn startSession(ctx: *korent.Context) !void {
            var sess = try ctx.session();
            sess.setUserId("u-42");
            try sess.set("role", "editor");
            try sess.save();
            try ctx.render("form.html", .{});
        }
        fn readSession(ctx: *korent.Context) !void {
            const sess = try ctx.session();
            try ctx.ok(.{
                .is_new = sess.is_new,
                .user_id = sess.user_id,
                .role = sess.get("role"),
                .csrf_ok = sess.verifyCsrf(sess.csrfToken()),
                .csrf_bad = sess.verifyCsrf("wrong"),
            });
        }
        fn destroySession(ctx: *korent.Context) !void {
            var sess = try ctx.session();
            try sess.destroy();
            try ctx.ok(.{ .destroyed = true });
        }
    };

    const routes = korent.Routes(.{
        korent.Post("/session", S.startSession),
        korent.Get("/session", S.readSession),
        korent.Delete("/session", S.destroySession),
    });

    var client = korent.TestClient.init(alloc, .{
        .io = io,
        .debug = true,
        .cache = .{ .memory = &mem_cache },
        .templates = &kora_eng,
    });

    // 1. Create session + render Kora template with {! csrf_field() !} and {csrf_token()}
    const r1 = try client.request(routes, .POST, "/session", .{});
    defer r1.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 200), r1.status);
    try std.testing.expect(std.mem.indexOf(u8, r1.body, "<input type=\"hidden\" name=\"_csrf\" value=\"") != null);

    const set_cookie = r1.header("set-cookie").?;
    try std.testing.expect(std.mem.startsWith(u8, set_cookie, "korent_sid="));
    try std.testing.expect(std.mem.indexOf(u8, set_cookie, "HttpOnly") != null);
    const semi = std.mem.indexOfScalar(u8, set_cookie, ';').?;
    const cookie_pair = set_cookie[0..semi];

    // 2. Subsequent request with session cookie restores user_id + entries + csrf
    const r2 = try client.request(routes, .GET, "/session", .{ .cookie = cookie_pair });
    defer r2.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 200), r2.status);
    try std.testing.expect(std.mem.indexOf(u8, r2.body, "\"is_new\":false") != null);
    try std.testing.expect(std.mem.indexOf(u8, r2.body, "\"user_id\":\"u-42\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, r2.body, "\"role\":\"editor\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, r2.body, "\"csrf_ok\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, r2.body, "\"csrf_bad\":false") != null);

    // 3. Destroy session -> subsequent request sees fresh empty session
    const r3 = try client.request(routes, .DELETE, "/session", .{ .cookie = cookie_pair });
    defer r3.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 200), r3.status);

    const r4 = try client.request(routes, .GET, "/session", .{ .cookie = cookie_pair });
    defer r4.deinit(alloc);
    try std.testing.expect(std.mem.indexOf(u8, r4.body, "\"is_new\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, r4.body, "\"user_id\":null") != null);
}

test "multipart.streamToDir streams large files to disk across chunk boundaries and enforces size/type caps" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const upload_dir = ".zig-cache/korent_stream_upload_test";
    defer std.Io.Dir.cwd().deleteTree(io, upload_dir) catch {};

    // Build a >40 KiB payload so streamToDir crosses multiple 16 KiB read chunks
    const big_file: [40 * 1024]u8 = @splat('Z');
    const body = try std.fmt.allocPrint(
        alloc,
        "--BOUND99\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nArchive\r\n--BOUND99\r\nContent-Disposition: form-data; name=\"blob\"; filename=\"../evil/report.txt\"\r\nContent-Type: text/plain\r\n\r\n{s}\r\n--BOUND99--\r\n",
        .{&big_file},
    );
    defer alloc.free(body);

    var reader = std.Io.Reader.fixed(body);
    const res = try korent.multipart.streamToDir(
        io,
        alloc,
        "multipart/form-data; boundary=BOUND99",
        &reader,
        upload_dir,
        .{
            .max_file_bytes = 64 * 1024,
            .allowed_types = &.{"text/plain"},
            .allowed_extensions = &.{".txt"},
        },
    );
    defer res.deinit(alloc);

    try std.testing.expectEqualStrings("Archive", res.field("title").?);
    const saved = res.file("blob").?;
    try std.testing.expectEqual(@as(usize, big_file.len), saved.size);
    // Filename sanitized (no path traversal)
    try std.testing.expect(std.mem.indexOf(u8, saved.saved_path, "..") == null);

    const on_disk = try std.Io.Dir.cwd().readFileAlloc(io, saved.saved_path, alloc, .limited(64 * 1024));
    defer alloc.free(on_disk);
    try std.testing.expectEqualStrings(&big_file, on_disk);

    // Reject oversized file while streaming
    var reader2 = std.Io.Reader.fixed(body);
    try std.testing.expectError(
        error.FileTooLarge,
        korent.multipart.streamToDir(
            io,
            alloc,
            "multipart/form-data; boundary=BOUND99",
            &reader2,
            upload_dir,
            .{ .max_file_bytes = 1024 },
        ),
    );
}

test "cli.scaffoldDeploy generates Fly.io, Railway, and VPS deployment files" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const base_dir = ".zig-cache/korent_deploy_scaffold_test";
    defer std.Io.Dir.cwd().deleteTree(io, base_dir) catch {};

    // 1. Fly.io
    try korent.cli.scaffoldDeploy(io, alloc, .fly, .{
        .dir = base_dir ++ "/fly",
        .app_name = "acme-api",
        .region = "fra",
        .binary_name = "acme-bin",
    });
    const fly_toml = try std.Io.Dir.cwd().readFileAlloc(io, base_dir ++ "/fly/fly.toml", alloc, .limited(16 * 1024));
    defer alloc.free(fly_toml);
    try std.testing.expect(std.mem.indexOf(u8, fly_toml, "app = \"acme-api\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, fly_toml, "primary_region = \"fra\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, fly_toml, "release_command = \"/korent migrate\"") != null);

    const fly_df = try std.Io.Dir.cwd().readFileAlloc(io, base_dir ++ "/fly/Dockerfile", alloc, .limited(16 * 1024));
    defer alloc.free(fly_df);
    try std.testing.expect(std.mem.indexOf(u8, fly_df, "zig-out/bin/acme-bin /korent") != null);

    // 2. Railway
    try korent.cli.scaffoldDeploy(io, alloc, .railway, .{
        .dir = base_dir ++ "/railway",
        .app_name = "rail-api",
    });
    const rail_toml = try std.Io.Dir.cwd().readFileAlloc(io, base_dir ++ "/railway/railway.toml", alloc, .limited(16 * 1024));
    defer alloc.free(rail_toml);
    try std.testing.expect(std.mem.indexOf(u8, rail_toml, "healthcheckPath = \"/health\"") != null);

    // 3. VPS (Docker Compose + Caddyfile)
    try korent.cli.scaffoldDeploy(io, alloc, .vps, .{
        .dir = base_dir ++ "/vps",
        .app_name = "vps-api",
        .domain = "api.acme.dev",
    });
    const caddy = try std.Io.Dir.cwd().readFileAlloc(io, base_dir ++ "/vps/Caddyfile", alloc, .limited(16 * 1024));
    defer alloc.free(caddy);
    try std.testing.expect(std.mem.indexOf(u8, caddy, "api.acme.dev {") != null);
    const compose = try std.Io.Dir.cwd().readFileAlloc(io, base_dir ++ "/vps/docker-compose.prod.yml", alloc, .limited(16 * 1024));
    defer alloc.free(compose);
    try std.testing.expect(std.mem.indexOf(u8, compose, "postgres:16-alpine") != null);

    // Target parser aliases
    try std.testing.expectEqual(korent.cli.DeployTarget.fly, korent.cli.DeployTarget.parse("fly.io").?);
    try std.testing.expectEqual(korent.cli.DeployTarget.vps, korent.cli.DeployTarget.parse("docker").?);
    try std.testing.expect(korent.cli.DeployTarget.parse("unknown") == null);
}

test "Observables EventBus dispatches sync, async, wildcard, and JSON-typed events with error isolation" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const State = struct {
        var sync_hits: std.atomic.Value(usize) = .init(0);
        var async_hits: std.atomic.Value(usize) = .init(0);
        var wildcard_hits: std.atomic.Value(usize) = .init(0);
        var last_email_len: std.atomic.Value(usize) = .init(0);

        const UserRegistered = struct {
            email: []const u8,
            role: []const u8 = "member",
        };

        fn onSyncUser(ev: korent.Event) anyerror!void {
            const data = try ev.json(UserRegistered);
            last_email_len.store(data.email.len, .release);
            _ = sync_hits.fetchAdd(1, .acq_rel);
        }

        fn onAsyncUser(ev: korent.Event) anyerror!void {
            const data = try ev.json(UserRegistered);
            try std.testing.expectEqualStrings("ada@korent.dev", data.email);
            _ = async_hits.fetchAdd(1, .acq_rel);
        }

        fn onFailing(_: korent.Event) anyerror!void {
            return error.DownstreamUnavailable;
        }

        fn onWildcard(_: korent.Event) anyerror!void {
            _ = wildcard_hits.fetchAdd(1, .acq_rel);
        }
    };

    State.sync_hits.store(0, .release);
    State.async_hits.store(0, .release);
    State.wildcard_hits.store(0, .release);
    State.last_email_len.store(0, .release);

    const static_listeners = comptime korent.Listeners(.{
        korent.ListenSync("user.registered", State.onFailing),
        korent.ListenSync("user.registered", State.onSyncUser),
        korent.Listen("user.registered", State.onAsyncUser),
        korent.ListenSync("user.*", State.onWildcard),
    });

    var bus = korent.EventBus.init(io, alloc, static_listeners);
    defer bus.deinit();

    // Dynamic listener subscription
    try bus.onSync("*", State.onWildcard);

    try bus.emitJson("user.registered", State.UserRegistered{ .email = "ada@korent.dev" });
    bus.waitAll();

    try std.testing.expectEqual(@as(usize, 1), State.sync_hits.load(.acquire));
    try std.testing.expectEqual(@as(usize, 1), State.async_hits.load(.acquire));
    // Both "user.*" and "*" matched once
    try std.testing.expectEqual(@as(usize, 2), State.wildcard_hits.load(.acquire));
    try std.testing.expectEqual(@as(usize, "ada@korent.dev".len), State.last_email_len.load(.acquire));
}

test "Observables Route.emit and ctx.emitJson fire on 2xx responses and skip 4xx failures" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const Hooks = struct {
        var registered_count: std.atomic.Value(usize) = .init(0);
        var audit_count: std.atomic.Value(usize) = .init(0);
        var custom_count: std.atomic.Value(usize) = .init(0);

        const RegRes = struct { registered: bool, email: []const u8 };

        fn registerOk(ctx: *korent.Context) !void {
            try ctx.emitJson("custom_event", .{ .ok = true });
            try ctx.created(RegRes{ .registered = true, .email = "neo@korent.dev" });
        }

        fn registerFail(ctx: *korent.Context) !void {
            ctx.res.status = 422;
            try ctx.res.json(.{ .detail = "invalid email" }, .{});
        }

        fn onRegistered(ev: korent.Event) anyerror!void {
            const parsed = try ev.json(RegRes);
            try std.testing.expect(parsed.registered);
            try std.testing.expectEqualStrings("neo@korent.dev", parsed.email);
            _ = registered_count.fetchAdd(1, .acq_rel);
        }

        fn onAudit(_: korent.Event) anyerror!void {
            _ = audit_count.fetchAdd(1, .acq_rel);
        }

        fn onCustom(_: korent.Event) anyerror!void {
            _ = custom_count.fetchAdd(1, .acq_rel);
        }
    };

    Hooks.registered_count.store(0, .release);
    Hooks.audit_count.store(0, .release);
    Hooks.custom_count.store(0, .release);

    const listeners = comptime korent.Listeners(.{
        korent.Listen("user_registered", Hooks.onRegistered),
        korent.ListenSync("audit.register", Hooks.onAudit),
        korent.ListenSync("custom_event", Hooks.onCustom),
    });

    var bus = korent.EventBus.init(io, alloc, listeners);
    defer bus.deinit();

    const routes = comptime korent.Routes(.{
        korent.Post("/register", Hooks.registerOk).emitMany(&.{ "user_registered", "audit.register" }),
        korent.Post("/register-fail", Hooks.registerFail).emit("user_registered"),
    });

    var client = korent.TestClient.init(alloc, .{
        .io = io,
        .events = &bus,
    });

    const ok_res = try client.request(routes, .POST, "/register", .{});
    defer ok_res.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 201), ok_res.status);

    const fail_res = try client.request(routes, .POST, "/register-fail", .{});
    defer fail_res.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 422), fail_res.status);

    bus.waitAll();

    // Only the 201 route emitted; the 422 route was skipped.
    try std.testing.expectEqual(@as(usize, 1), Hooks.registered_count.load(.acquire));
    try std.testing.expectEqual(@as(usize, 1), Hooks.audit_count.load(.acquire));
    try std.testing.expectEqual(@as(usize, 1), Hooks.custom_count.load(.acquire));
}

test "cli.scaffoldApp generates Ravyn-style modular project layout (apps/, configs/, urls.zig)" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const app_name = "korent_modular_scaffold_test_tmp";
    defer std.Io.Dir.cwd().deleteTree(io, app_name) catch {};

    try korent.cli.scaffoldApp(io, alloc, app_name);

    const expected_files = [_][]const u8{
        "build.zig",
        ".env",
        "docker-compose.yml",
        "src/main.zig",
        "src/urls.zig",
        "src/configs/settings.zig",
        "src/middleware/mod.zig",
        "src/migrations/mod.zig",
        "src/apps/health/routes.zig",
        "src/apps/accounts/mod.zig",
        "src/apps/accounts/models.zig",
        "src/apps/accounts/schemas.zig",
        "src/apps/accounts/service.zig",
        "src/apps/accounts/listeners.zig",
        "src/apps/accounts/v1/handlers.zig",
        "src/apps/accounts/v1/urls.zig",
        "tests/api_test.zig",
    };

    for (expected_files) |rel| {
        const full = try std.fs.path.join(alloc, &.{ app_name, rel });
        defer alloc.free(full);
        const content = try std.Io.Dir.cwd().readFileAlloc(io, full, alloc, .limited(32 * 1024));
        defer alloc.free(content);
        try std.testing.expect(content.len > 0);
    }

    const v1_urls = try std.Io.Dir.cwd().readFileAlloc(io, app_name ++ "/src/apps/accounts/v1/urls.zig", alloc, .limited(16 * 1024));
    defer alloc.free(v1_urls);
    try std.testing.expect(std.mem.indexOf(u8, v1_urls, ".emit(\"account.registered\")") != null);
}

test "cli.scaffoldAppWithTemplateInDir supports '.' for current directory" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    // Unsafe dot variants are still rejected
    try std.testing.expectError(error.InvalidAppName, korent.cli.scaffoldApp(io, alloc, ".."));
    try std.testing.expectError(error.InvalidAppName, korent.cli.scaffoldApp(io, alloc, ".hidden"));

    // Full template into current directory
    const full_dir_path = ".zig-cache/korent-dot-full-app";
    std.Io.Dir.cwd().deleteTree(io, full_dir_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, full_dir_path) catch {};
    try std.Io.Dir.cwd().createDirPath(io, full_dir_path);

    var full_dir = try std.Io.Dir.cwd().openDir(io, full_dir_path, .{});
    defer full_dir.close(io);

    try korent.cli.scaffoldAppWithTemplateInDir(io, alloc, full_dir, ".", .full);

    const full_build = try full_dir.readFileAlloc(io, "build.zig", alloc, .limited(16 * 1024));
    defer alloc.free(full_build);
    try std.testing.expect(std.mem.indexOf(u8, full_build, ".name = \"korent-dot-full-app\"") != null);

    const full_zon = try full_dir.readFileAlloc(io, "build.zig.zon", alloc, .limited(16 * 1024));
    defer alloc.free(full_zon);
    try std.testing.expect(std.mem.indexOf(u8, full_zon, ".name = .korent_dot_full_app,") != null);
    try std.testing.expect(std.mem.indexOf(u8, full_zon, ".fingerprint = 0x") != null);
    // Verify fingerprint upper 32 bits match CRC32("korent_dot_full_app")
    const fp = korent.cli.generateZonFingerprint(io, "app");
    try std.testing.expectEqual(@as(u32, 0xc96e70cf), @as(u32, @truncate(fp >> 32)));
    try std.testing.expect(@as(u32, @truncate(fp)) != 0);

    const full_main = try full_dir.readFileAlloc(io, "src/main.zig", alloc, .limited(16 * 1024));
    defer alloc.free(full_main);
    try std.testing.expect(full_main.len > 0);

    // Simple template into current directory (with "./" and a directory name needing sanitization)
    const simple_dir_path = ".zig-cache/my.cool app";
    std.Io.Dir.cwd().deleteTree(io, simple_dir_path) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, simple_dir_path) catch {};
    try std.Io.Dir.cwd().createDirPath(io, simple_dir_path);

    var simple_dir = try std.Io.Dir.cwd().openDir(io, simple_dir_path, .{});
    defer simple_dir.close(io);

    try korent.cli.scaffoldAppWithTemplateInDir(io, alloc, simple_dir, "./", .simple);

    const simple_build = try simple_dir.readFileAlloc(io, "build.zig", alloc, .limited(16 * 1024));
    defer alloc.free(simple_build);
    try std.testing.expect(std.mem.indexOf(u8, simple_build, ".name = \"my-cool-app\"") != null);

    const simple_main = try simple_dir.readFileAlloc(io, "src/main.zig", alloc, .limited(16 * 1024));
    defer alloc.free(simple_main);
    try std.testing.expect(std.mem.indexOf(u8, simple_main, "Hello from Korent!") != null);
}

test "cli.scaffoldAppModule generates a modular domain app inside src/apps/<name>/" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const base_dir = ".zig-cache/korent_make_app_test";
    defer std.Io.Dir.cwd().deleteTree(io, base_dir) catch {};

    try korent.cli.scaffoldAppModule(io, alloc, "order-items", .{
        .dir = base_dir,
        .api_version = "v2",
    });

    const mod_src = try std.Io.Dir.cwd().readFileAlloc(io, base_dir ++ "/order_items/mod.zig", alloc, .limited(16 * 1024));
    defer alloc.free(mod_src);
    try std.testing.expect(std.mem.indexOf(u8, mod_src, "pub const OrderItems = models.OrderItems;") != null);
    try std.testing.expect(std.mem.indexOf(u8, mod_src, "pub const v2_routes = @import(\"v2/urls.zig\").routes;") != null);

    const model_src = try std.Io.Dir.cwd().readFileAlloc(io, base_dir ++ "/order_items/models.zig", alloc, .limited(16 * 1024));
    defer alloc.free(model_src);
    try std.testing.expect(std.mem.indexOf(u8, model_src, "pub const table_name = \"order_items\";") != null);
    try std.testing.expect(std.mem.indexOf(u8, model_src, ".default = korent.Uuid.v4") != null);

    const urls_src = try std.Io.Dir.cwd().readFileAlloc(io, base_dir ++ "/order_items/v2/urls.zig", alloc, .limited(16 * 1024));
    defer alloc.free(urls_src);
    try std.testing.expect(std.mem.indexOf(u8, urls_src, ".emit(\"order_items.created\")") != null);

    try std.testing.expectError(error.InvalidAppName, korent.cli.scaffoldAppModule(io, alloc, "../evil", .{ .dir = base_dir }));
}

test "xml.stringify and Context XML responses (ctx.xml, ctx.xmlStatus, ctx.xmlRaw, ctx.negotiate)" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const User = struct {
        pub const hidden = &.{"password_hash"};
        id: i64,
        name: []const u8,
        password_hash: []const u8,
        active: bool,
        bio: ?[]const u8 = null,
        tags: []const []const u8,
    };

    const sample = User{
        .id = 42,
        .name = "Ada & <Grace>",
        .password_hash = "super-secret",
        .active = true,
        .bio = null,
        .tags = &.{ "zig", "web" },
    };

    const xml_doc = try korent.xml.stringify(alloc, "user", sample);
    defer alloc.free(xml_doc);

    try std.testing.expectEqualStrings(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?><user><id>42</id><name>Ada &amp; &lt;Grace&gt;</name><active>true</active><tags><item>zig</item><item>web</item></tags></user>",
        xml_doc,
    );
    try std.testing.expect(std.mem.indexOf(u8, xml_doc, "password_hash") == null);
    try std.testing.expect(std.mem.indexOf(u8, xml_doc, "super-secret") == null);

    const H = struct {
        fn getUserXml(ctx: *korent.Context) !void {
            try ctx.xml("user", .{ .id = 7, .name = "Ada" });
        }
        fn createXml(ctx: *korent.Context) !void {
            try ctx.xmlStatus(201, "created", .{ .ok = true });
        }
        fn rawFeed(ctx: *korent.Context) !void {
            ctx.xmlRaw("<?xml version=\"1.0\"?><rss version=\"2.0\"/>");
        }
        fn negotiateUser(ctx: *korent.Context) !void {
            try ctx.negotiate("user", .{ .id = 9, .name = "Linus" });
        }
    };

    const routes = korent.Routes(.{
        korent.Get("/user.xml", H.getUserXml),
        korent.Post("/items", H.createXml),
        korent.Get("/feed.xml", H.rawFeed),
        korent.Get("/user", H.negotiateUser),
    });

    var client = korent.TestClient.init(alloc, .{ .io = io });

    const r1 = try client.request(routes, .GET, "/user.xml", .{});
    defer r1.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 200), r1.status);
    try std.testing.expectEqualStrings(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?><user><id>7</id><name>Ada</name></user>",
        r1.body,
    );

    const r2 = try client.request(routes, .POST, "/items", .{});
    defer r2.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 201), r2.status);
    try std.testing.expect(std.mem.indexOf(u8, r2.body, "<created><ok>true</ok></created>") != null);

    const r3 = try client.request(routes, .GET, "/feed.xml", .{});
    defer r3.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 200), r3.status);
    try std.testing.expectEqualStrings("<?xml version=\"1.0\"?><rss version=\"2.0\"/>", r3.body);

    // Content negotiation: Accept: application/xml -> XML
    const r4 = try client.request(routes, .GET, "/user", .{
        .headers = &.{.{ "accept", "application/xml" }},
    });
    defer r4.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 200), r4.status);
    try std.testing.expect(std.mem.startsWith(u8, r4.body, "<?xml version=\"1.0\""));

    // Content negotiation: Accept: application/json -> JSON
    const r5 = try client.request(routes, .GET, "/user", .{
        .headers = &.{.{ "accept", "application/json" }},
    });
    defer r5.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 200), r5.status);
    try std.testing.expect(std.mem.indexOf(u8, r5.body, "\"name\":\"Linus\"") != null);
}

test "xml.parse, korent.XmlBody(T), auto-XML Body(T), and ctx.parseXml(T)" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    const v = korent.validation;

    const Address = struct {
        city: []const u8,
    };
    const CreateUser = struct {
        username: v.StringField(.{ .min_len = 3, .max_len = 30 }),
        email: v.EmailField,
        age: i32 = 18,
        note: ?[]const u8 = null,
        address: Address,
        tags: []const []const u8,
    };

    // 1. Direct xml.parse with XML declaration, comments, entities, CDATA, nested struct, slices, defaults
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const xml_in =
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<!-- incoming user -->
        \\<user>
        \\  <username>ada_lovelace</username>
        \\  <email>ada@korent.dev</email>
        \\  <note><![CDATA[A & B <tag>]]></note>
        \\  <address><city>London &amp; Bath</city></address>
        \\  <tags><item>zig</item><item>xml</item></tags>
        \\</user>
    ;
    const parsed = try korent.xml.parse(CreateUser, arena_state.allocator(), xml_in);
    try std.testing.expectEqualStrings("ada_lovelace", parsed.username.value);
    try std.testing.expectEqualStrings("ada@korent.dev", parsed.email.value);
    try std.testing.expectEqual(@as(i32, 18), parsed.age);
    try std.testing.expectEqualStrings("A & B <tag>", parsed.note.?);
    try std.testing.expectEqualStrings("London & Bath", parsed.address.city);
    try std.testing.expectEqual(@as(usize, 2), parsed.tags.len);
    try std.testing.expectEqualStrings("zig", parsed.tags[0]);
    try std.testing.expectEqualStrings("xml", parsed.tags[1]);

    // 2. End-to-end XmlBody(T) and Body(T) auto-XML with validation
    const SimpleInput = struct {
        username: v.StringField(.{ .min_len = 3, .max_len = 30 }),
        email: v.EmailField,
    };

    const H = struct {
        fn viaXmlBody(ctx: *korent.Context, body: korent.XmlBody(SimpleInput)) !void {
            try ctx.xmlStatus(201, "user", .{
                .username = body.data.username.value,
                .email = body.data.email.value,
            });
        }
        fn viaAutoBody(ctx: *korent.Context, body: korent.Body(SimpleInput)) !void {
            try ctx.negotiate("user", .{
                .username = body.data.username.value,
                .email = body.data.email.value,
            });
        }
    };

    const routes = korent.Routes(.{
        korent.Post("/xml-users", H.viaXmlBody),
        korent.Post("/users", H.viaAutoBody),
    });

    var client = korent.TestClient.init(alloc, .{ .io = io });

    // Valid XML -> 201 XML
    const ok_res = try client.request(routes, .POST, "/xml-users", .{
        .body = "<user><username>grace</username><email>grace@navy.mil</email></user>",
        .headers = &.{.{ "content-type", "application/xml" }},
    });
    defer ok_res.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 201), ok_res.status);
    try std.testing.expect(std.mem.indexOf(u8, ok_res.body, "<username>grace</username>") != null);

    // Invalid email in XML -> 422 Validation failed
    const val_res = try client.request(routes, .POST, "/xml-users", .{
        .body = "<user><username>grace</username><email>not-an-email</email></user>",
        .headers = &.{.{ "content-type", "application/xml" }},
    });
    defer val_res.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 422), val_res.status);

    // Malformed XML -> 400 Bad Request
    const bad_res = try client.request(routes, .POST, "/xml-users", .{
        .body = "<user><username>grace",
        .headers = &.{.{ "content-type", "application/xml" }},
    });
    defer bad_res.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 400), bad_res.status);

    // Body(T) with Content-Type: application/xml + Accept: application/xml -> full XML roundtrip!
    const auto_res = try client.request(routes, .POST, "/users", .{
        .body = "<?xml version=\"1.0\"?><user><username>linus</username><email>linus@kernel.org</email></user>",
        .headers = &.{
            .{ "content-type", "application/xml" },
            .{ "accept", "application/xml" },
        },
    });
    defer auto_res.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 200), auto_res.status);
    try std.testing.expect(std.mem.indexOf(u8, auto_res.body, "<username>linus</username>") != null);
}

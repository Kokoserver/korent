const std = @import("std");
const httpz = @import("httpz");
const korent = @import("korent");

test "LocalBackend blocks path traversal, absolute paths, drive letters, and null bytes" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const backend = try korent.LocalBackend.init(io, .{ .dir = ".zig-cache/korent_sec_uploads" });
    try std.testing.expectError(error.InvalidStorageKey, backend.put(allocator, "../escape.txt", "x"));
    try std.testing.expectError(error.InvalidStorageKey, backend.get(allocator, "/etc/passwd", 1024));
    try std.testing.expectError(error.InvalidStorageKey, backend.delete(allocator, "C:\\Windows\\win.ini"));
    try std.testing.expectError(error.InvalidStorageKey, backend.put(allocator, "bad\x00key", "x"));
    try std.testing.expectError(error.InvalidStorageKey, backend.put(allocator, "", "x"));
}

test "formatJsonLog escapes quotes and newlines to prevent log injection" {
    const allocator = std.testing.allocator;
    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();

    const hostile = "ok\",\"level\":\"err\",\"msg\":\"forged\nline2";
    try korent.logger.formatJsonLog(&aw.writer, 1_700_000_000, .info, .http, "path={s}", .{hostile});
    const out = aw.written();

    // Must remain a single valid JSON line parseable by std.json.
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, out, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("info", parsed.value.object.get("level").?.string);
}

test "buildDocsHtml escapes HTML special characters to prevent XSS" {
    const allocator = std.testing.allocator;
    const html = try korent.openapi.buildDocsHtml(allocator, .{
        .title = "<script>alert(1)</script>",
        .openapi_path = "/openapi.json\" onload=\"alert(1)",
    });
    defer allocator.free(html);

    try std.testing.expect(std.mem.indexOf(u8, html, "<script>alert(1)</script>") == null);
    try std.testing.expect(std.mem.indexOf(u8, html, "&lt;script&gt;alert(1)&lt;/script&gt;") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "&quot; onload=&quot;") != null);
}

test "middleware.isSafeRequestId rejects CRLF, whitespace, and oversized IDs" {
    try std.testing.expect(korent.middleware.isSafeRequestId("req-1234-abcd"));
    try std.testing.expect(!korent.middleware.isSafeRequestId(""));
    try std.testing.expect(!korent.middleware.isSafeRequestId("bad\r\nX-Evil: 1"));
    try std.testing.expect(!korent.middleware.isSafeRequestId("has space"));
    try std.testing.expect(!korent.middleware.isSafeRequestId(&@as([129]u8, @splat('a'))));
}

test "jwt rejects empty secret and oversized tokens" {
    const allocator = std.testing.allocator;
    try std.testing.expectError(error.InvalidSignature, korent.jwt.verifyAt(allocator, "", "a.b.c", 100));

    const huge = try allocator.alloc(u8, 9000);
    defer allocator.free(huge);
    @memset(huge, 'a');
    try std.testing.expectError(error.InvalidFormat, korent.jwt.verifyAt(allocator, "secret", huge, 100));
}

test "AuthConfig rejects JWT secrets shorter than 32 bytes" {
    try std.testing.expectError(
        error.WeakJwtSecret,
        (korent.Auth(.{ .jwt_secret = "short" })).validate(),
    );
    try (korent.Auth(.{ .jwt_secret = &@as([32]u8, @splat('a')) })).validate();
}

test "jwt revocation lookup propagates Redis failures" {
    const BrokenRedis = struct {
        pub fn get(_: *@This(), _: std.mem.Allocator, _: []const u8) error{Unavailable}!?[]u8 {
            return error.Unavailable;
        }
    };
    var rc = BrokenRedis{};
    try std.testing.expectError(
        error.Unavailable,
        korent.jwt.isRevoked(std.testing.allocator, &rc, "token-id"),
    );
}

test "configured rate limiting fails closed when Redis is unavailable" {
    var ht = httpz.testing.init(.{});
    defer ht.deinit();

    const continued = try korent.middleware.beforeRequest(
        std.testing.io,
        ht.req,
        ht.res,
        null,
        null,
        .{ .max_requests = 10, .window_seconds = 60 },
        null,
        false,
    );
    try std.testing.expect(!continued);
    try std.testing.expectEqual(@as(u16, 503), ht.res.status);
}

test "Blueprint rejects SQL injection in table and column identifiers" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    var bp = korent.Blueprint.init(alloc, "users; DROP TABLE users;--");
    _ = try bp.uuid("id");
    try std.testing.expectError(error.InvalidSqlIdentifier, bp.toCreateSql());
}

test "csrfProtect allows safe methods and valid origins, blocks mismatched origins" {
    const H = struct {
        fn ok(ctx: *korent.Context) !void {
            try ctx.ok(.{ .ok = true });
        }
    };

    const csrf_mw = korent.csrfProtect(&.{ "http://localhost:5173", "https://app.example.com" });
    const post_route = korent.Post("/submit", H.ok);
    const io = std.testing.io;

    // 1. POST with allowed Origin passes
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        ht.req.method = .POST;
        ht.header("origin", "http://localhost:5173");
        var h = @import("korent").TestClient.init(std.testing.allocator, .{
            .io = io,
            .middleware = &.{csrf_mw},
        });
        try h.handler.dispatch(post_route.path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 200), ht.res.status);
    }

    // 2. POST with evil Origin returns 403 Forbidden
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        ht.req.method = .POST;
        ht.header("origin", "https://evil.attacker.com");
        var h = @import("korent").TestClient.init(std.testing.allocator, .{
            .io = io,
            .middleware = &.{csrf_mw},
        });
        try h.handler.dispatch(post_route.path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 403), ht.res.status);
    }

    // 3. POST with Cookie but no Origin/Referer returns 403 Forbidden
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        ht.req.method = .POST;
        ht.header("cookie", "korent_session=abc");
        var h = @import("korent").TestClient.init(std.testing.allocator, .{
            .io = io,
            .middleware = &.{csrf_mw},
        });
        try h.handler.dispatch(post_route.path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 403), ht.res.status);
    }
}

test "multipart.parse extracts form fields, uploaded files, and enforces file size limits" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    const ct = "multipart/form-data; boundary=----KorentBoundary";
    const body =
        "------KorentBoundary\r\n" ++
        "Content-Disposition: form-data; name=\"title\"\r\n\r\n" ++
        "Profile Avatar\r\n" ++
        "------KorentBoundary\r\n" ++
        "Content-Disposition: form-data; name=\"avatar\"; filename=\"me.png\"\r\n" ++
        "Content-Type: image/png\r\n\r\n" ++
        "\x89PNG\r\nDATA\r\n" ++
        "------KorentBoundary--\r\n";

    const form = try korent.multipart.parse(alloc, ct, body, 1024);
    try std.testing.expectEqualStrings("Profile Avatar", form.field("title").?);

    const f = form.file("avatar").?;
    try std.testing.expectEqualStrings("me.png", f.filename);
    try std.testing.expectEqualStrings("image/png", f.content_type);
    try std.testing.expectEqualStrings("\x89PNG\r\nDATA", f.data);

    // Enforces max_file_bytes
    try std.testing.expectError(error.FileTooLarge, korent.multipart.parse(alloc, ct, body, 4));
}

test "runtime CsrfConfig supports runtime origins, CORS fallback, same-host, and exempt_prefixes" {
    const H = struct {
        fn ok(ctx: *korent.Context) !void {
            try ctx.ok(.{ .ok = true });
        }
    };
    const route = korent.Post("/api/v1/items", H.ok);
    const io = std.testing.io;

    // 1. Runtime origin from CORS allow_origins fallback passes
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        ht.req.method = .POST;
        ht.header("origin", "https://app.example.com");
        var client = korent.TestClient.init(std.testing.allocator, .{
            .io = io,
            .cors = korent.Cors(.{ .allow_origins = &.{"https://app.example.com"} }),
            .csrf = korent.Csrf(.{}),
        });
        try client.handler.dispatch(route.path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 200), ht.res.status);
    }

    // 2. Same-host request (e.g. Scalar /docs Try It) passes when allow_same_host = true
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        ht.req.method = .POST;
        ht.header("host", "api.example.com:8080");
        ht.header("origin", "https://api.example.com:8080");
        var client = korent.TestClient.init(std.testing.allocator, .{
            .io = io,
            .csrf = korent.Csrf(.{ .allowed_origins = &.{"https://app.example.com"} }),
        });
        try client.handler.dispatch(route.path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 200), ht.res.status);
    }

    // 3. Evil origin is blocked with 403
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        ht.req.method = .POST;
        ht.header("host", "api.example.com");
        ht.header("origin", "https://evil.attacker.com");
        var client = korent.TestClient.init(std.testing.allocator, .{
            .io = io,
            .csrf = korent.Csrf(.{ .allowed_origins = &.{"https://app.example.com"} }),
        });
        try client.handler.dispatch(route.path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 403), ht.res.status);
    }

    // 4. Exempt prefix (webhooks) bypasses CSRF even with foreign origin
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        ht.req.method = .POST;
        ht.url("/api/v1/billing/webhooks/paystack");
        ht.header("origin", "https://api.paystack.co");
        var client = korent.TestClient.init(std.testing.allocator, .{
            .io = io,
            .csrf = korent.Csrf(.{
                .allowed_origins = &.{"https://app.example.com"},
                .exempt_prefixes = &.{"/api/v1/billing/webhooks/"},
            }),
        });
        try client.handler.dispatch(route.path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 200), ht.res.status);
    }
}

test "securityHeaders and baseline middleware emit HSTS only when !debug" {
    const H = struct {
        fn ok(ctx: *korent.Context) !void {
            try ctx.ok(.{ .ok = true });
        }
    };
    const route = korent.Get("/ping", H.ok);
    const sec_mw = korent.securityHeaders(.{
        .content_security_policy = "default-src 'self'",
    });

    // Production (debug = false): HSTS + CSP present
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        var client = korent.TestClient.init(std.testing.allocator, .{
            .io = std.testing.io,
            .debug = false,
            .middleware = &.{sec_mw},
        });
        try client.handler.dispatch(route.path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 200), ht.res.status);
        try std.testing.expectEqualStrings("nosniff", ht.res.headers.get("X-Content-Type-Options").?);
        try std.testing.expectEqualStrings("DENY", ht.res.headers.get("X-Frame-Options").?);
        try std.testing.expectEqualStrings("strict-origin-when-cross-origin", ht.res.headers.get("Referrer-Policy").?);
        try std.testing.expect(ht.res.headers.get("Strict-Transport-Security") != null);
        try std.testing.expectEqualStrings("default-src 'self'", ht.res.headers.get("Content-Security-Policy").?);
    }

    // Development (debug = true): HSTS omitted
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        var client = korent.TestClient.init(std.testing.allocator, .{
            .io = std.testing.io,
            .debug = true,
            .middleware = &.{sec_mw},
        });
        try client.handler.dispatch(route.path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 200), ht.res.status);
        try std.testing.expect(ht.res.headers.get("Strict-Transport-Security") == null);
    }
}

test "LocalStorage rejects path traversal, leading slashes, and control characters" {
    const alloc = std.testing.allocator;
    const backend = korent.LocalBackend{ .io = std.testing.io, .dir = ".zig-cache/korent_local_sec" };
    try std.testing.expectError(error.InvalidStorageKey, backend.put(alloc, "../escape.txt", "x"));
    try std.testing.expectError(error.InvalidStorageKey, backend.put(alloc, "/etc/passwd", "x"));
    try std.testing.expectError(error.InvalidStorageKey, backend.put(alloc, "a\\b.txt", "x"));
    try std.testing.expectError(error.InvalidStorageKey, backend.put(alloc, "bad\x00key.txt", "x"));
    try std.testing.expectError(error.InvalidStorageKey, backend.put(alloc, "bad\nkey.txt", "x"));
}

test "Context.clearCookieOpts and Context.setAuthCookies emit expected Set-Cookie headers" {
    const H = struct {
        fn login(ctx: *korent.Context) !void {
            const tokens = try ctx.setAuthCookies("user-1", "admin");
            try ctx.ok(.{ .access = tokens.access_token, .refresh = tokens.refresh_token });
        }
        fn logout(ctx: *korent.Context) !void {
            try ctx.clearCookieOpts("oauth_state", .{ .path = "/api/v1/auth", .same_site = .lax, .secure = false });
            ctx.noContent();
        }
    };
    const auth_cfg = korent.Auth(.{
        .jwt_secret = "0123456789abcdef0123456789abcdef",
        .cookie_secure = false,
    });

    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        var client = korent.TestClient.init(std.testing.allocator, .{
            .io = std.testing.io,
            .auth = auth_cfg,
        });
        try client.handler.dispatch(korent.Post("/login", H.login).path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 200), ht.res.status);
        try std.testing.expect(ht.res.headers.get("Set-Cookie") != null);
    }
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        var client = korent.TestClient.init(std.testing.allocator, .{
            .io = std.testing.io,
            .auth = auth_cfg,
        });
        try client.handler.dispatch(korent.Post("/logout", H.logout).path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 204), ht.res.status);
        const cookie_hdr = ht.res.headers.get("Set-Cookie").?;
        try std.testing.expect(std.mem.indexOf(u8, cookie_hdr, "oauth_state=;") != null);
        try std.testing.expect(std.mem.indexOf(u8, cookie_hdr, "Path=/api/v1/auth") != null);
        try std.testing.expect(std.mem.indexOf(u8, cookie_hdr, "Max-Age=0") != null);
    }
}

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
    try std.testing.expect(!korent.middleware.isSafeRequestId("a" ** 129));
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
    try (korent.Auth(.{ .jwt_secret = "a" ** 32 })).validate();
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
        .{ .max_requests = 10, .window_seconds = 60 },
        null,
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

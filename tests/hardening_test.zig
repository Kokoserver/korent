const std = @import("std");
const httpz = @import("httpz");
const korent = @import("korent");
const b64url = std.base64.url_safe_no_pad;

// ============================================================================
// 1. Auth, JWT, Password Hashing & OAuth2 Hardening
// ============================================================================

fn buildCustomJwt(alloc: std.mem.Allocator, header_json: []const u8, payload_json: []const u8, secret: []const u8) ![]u8 {
    const h_b64 = try alloc.alloc(u8, b64url.Encoder.calcSize(header_json.len));
    defer alloc.free(h_b64);
    _ = b64url.Encoder.encode(h_b64, header_json);

    const p_b64 = try alloc.alloc(u8, b64url.Encoder.calcSize(payload_json.len));
    defer alloc.free(p_b64);
    _ = b64url.Encoder.encode(p_b64, payload_json);

    const signing_input = try std.fmt.allocPrint(alloc, "{s}.{s}", .{ h_b64, p_b64 });
    defer alloc.free(signing_input);

    var mac: [std.crypto.auth.hmac.sha2.HmacSha256.mac_length]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&mac, signing_input, secret);
    var s_b64: [b64url.Encoder.calcSize(mac.len)]u8 = undefined;
    _ = b64url.Encoder.encode(&s_b64, &mac);

    return std.fmt.allocPrint(alloc, "{s}.{s}", .{ signing_input, s_b64 });
}

test "hardening: jwt rejects algorithm confusion, malformed tokens, tampering, and exact expiry boundary" {
    const alloc = std.testing.allocator;
    const secret = "0123456789abcdef0123456789abcdef";

    // Algorithm confusion (`alg: "none"` and `alg: "HS512"`) even when validly HMAC-SHA256 signed
    const claims_json = "{\"sub\":\"u1\",\"role\":\"admin\",\"token_type\":\"access\",\"iat\":1700000000,\"exp\":1700000100}";
    const alg_none_tok = try buildCustomJwt(alloc, "{\"alg\":\"none\",\"typ\":\"JWT\"}", claims_json, secret);
    defer alloc.free(alg_none_tok);
    try std.testing.expectError(error.InvalidHeader, korent.jwt.verifyAt(alloc, secret, alg_none_tok, 1_700_000_010));

    const alg_512_tok = try buildCustomJwt(alloc, "{\"alg\":\"HS512\",\"typ\":\"JWT\"}", claims_json, secret);
    defer alloc.free(alg_512_tok);
    try std.testing.expectError(error.InvalidHeader, korent.jwt.verifyAt(alloc, secret, alg_512_tok, 1_700_000_010));

    // Malformed token structures
    try std.testing.expectError(error.InvalidFormat, korent.jwt.verifyAt(alloc, secret, "", 1_700_000_000));
    try std.testing.expectError(error.InvalidFormat, korent.jwt.verifyAt(alloc, secret, "a.b", 1_700_000_000));
    try std.testing.expectError(error.InvalidFormat, korent.jwt.verifyAt(alloc, secret, "a.b.c.d", 1_700_000_000));
    try std.testing.expectError(error.InvalidSignature, korent.jwt.verifyAt(alloc, secret, "..", 1_700_000_000));

    // Exact expiry boundary (`exp == now` must expire; `exp - 1` must succeed)
    const tok = try korent.jwt.sign(alloc, secret, .{
        .sub = "u-edge",
        .role = "member",
        .permissions = &.{ "read:a", "write:b" },
        .jti = "jti-99",
        .iat = 1_700_000_000,
        .exp = 1_700_000_100,
    });
    defer alloc.free(tok);

    try std.testing.expectError(error.Expired, korent.jwt.verifyAt(alloc, secret, tok, 1_700_000_100));

    const valid_claims = try korent.jwt.verifyAt(alloc, secret, tok, 1_700_000_099);
    defer korent.jwt.freeClaims(alloc, valid_claims);
    try std.testing.expectEqualStrings("u-edge", valid_claims.sub);
    try std.testing.expectEqualStrings("jti-99", valid_claims.jti.?);

    // Arena-backed `verifyAtLeaky` parity with full claim decoding
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const leaky_claims = try korent.jwt.verifyAtLeaky(arena_state.allocator(), secret, tok, 1_700_000_099);
    try std.testing.expectEqualStrings("u-edge", leaky_claims.sub);
    try std.testing.expectEqual(@as(usize, 2), leaky_claims.permissions.?.len);
    try std.testing.expectEqualStrings("write:b", leaky_claims.permissions.?[1]);

    // Tampered payload fails signature check
    const tampered = try alloc.dupe(u8, tok);
    defer alloc.free(tampered);
    const dot1 = std.mem.indexOfScalar(u8, tampered, '.').?;
    tampered[dot1 + 2] = if (tampered[dot1 + 2] == 'A') 'B' else 'A';
    try std.testing.expectError(error.InvalidSignature, korent.jwt.verifyAt(alloc, secret, tampered, 1_700_000_050));

    // Extreme TTL saturates without i64 overflow panic
    const auth_cfg = korent.Auth(.{ .jwt_secret = secret });
    const saturated_tok = try korent.jwt.signRefreshToken(alloc, std.testing.io, auth_cfg, "u-sat", "user", std.math.maxInt(u64));
    defer alloc.free(saturated_tok);
    const sat_claims = try korent.jwt.verify(alloc, std.testing.io, secret, saturated_tok);
    defer korent.jwt.freeClaims(alloc, sat_claims);
    try std.testing.expectEqual(@as(i64, std.math.maxInt(i64)), sat_claims.exp);
}

test "hardening: route auth rejects refresh tokens on access routes, access tokens on refresh, and bad auth headers" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    const auth_cfg = korent.Auth(.{ .jwt_secret = "route-auth-hardening-secret-32b!" });

    const H = struct {
        fn protected(ctx: *korent.Context, user: korent.AuthUser) !void {
            try ctx.ok(.{ .sub = user.sub });
        }
        fn refreshOnly(ctx: *korent.Context) !void {
            const c = ctx.verifyRefreshCookie() catch return ctx.unauthorized("Invalid refresh");
            try ctx.ok(.{ .sub = c.sub });
        }
    };

    var client = korent.TestClient.init(alloc, .{ .io = io, .auth = auth_cfg });
    const protected_route = korent.Get("/me", H.protected);
    const refresh_route = korent.Post("/refresh", H.refreshOnly);

    const access_tok = try korent.jwt.signForUser(alloc, io, auth_cfg, "u-1", "admin");
    defer alloc.free(access_tok);
    const refresh_tok = try korent.jwt.signRefreshToken(alloc, io, auth_cfg, "u-1", "admin", 3600);
    defer alloc.free(refresh_tok);

    // Refresh token cannot authenticate an AuthUser access route
    const r_refresh_on_me = try client.call(protected_route, .{ .auth_bearer = refresh_tok });
    defer alloc.free(r_refresh_on_me.body);
    try std.testing.expectEqual(@as(u16, 401), r_refresh_on_me.status);

    // Access token cannot pass verifyRefreshCookie
    const access_cookie = try std.fmt.allocPrint(alloc, "{s}={s}", .{ auth_cfg.refresh_cookie_name, access_tok });
    defer alloc.free(access_cookie);
    const r_access_on_refresh = try client.call(refresh_route, .{ .cookie = access_cookie });
    defer alloc.free(r_access_on_refresh.body);
    try std.testing.expectEqual(@as(u16, 401), r_access_on_refresh.status);

    // Malformed Authorization headers must return 401
    for ([_][]const u8{ "Basic abc", "Bearer", "bearer token" }) |bad_hdr| {
        const res = try client.call(protected_route, .{ .headers = &.{.{ "authorization", bad_hdr }} });
        defer alloc.free(res.body);
        try std.testing.expectEqual(@as(u16, 401), res.status);
    }
}

test "hardening: password.verify rejects malformed or corrupted PHC hashes safely" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    try std.testing.expect(!korent.password.verify(alloc, io, "", "pw"));
    try std.testing.expect(!korent.password.verify(alloc, io, "$argon2id$v=19$m=16,t=2,p=1$short", "pw"));
    try std.testing.expect(!korent.password.verify(alloc, io, "$bcrypt$v=19$m=16,t=2,p=1$aaaa$bbbb", "pw"));
    try std.testing.expect(!korent.password.verify(alloc, io, "$argon2id$v=19$m=16,t=2,p=1$!bad!$!bad!", "pw"));
}

test "hardening: oauth2.exchangeCode owns response strings and handles 4xx/invalid JSON via loopback server" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var srv = try addr.listen(io, .{ .reuse_address = true });
    defer srv.deinit(io);
    const port = srv.socket.address.getPort();

    const MockOAuth = struct {
        srv: *std.Io.net.Server,
        io: std.Io,

        fn serve(m: *@This()) void {
            const responses = [_]struct { status: []const u8, body: []const u8 }{
                .{ .status = "200 OK", .body = "{\"access_token\":\"tok_live_123\",\"token_type\":\"Bearer\",\"expires_in\":3600,\"refresh_token\":\"ref_456\"}" },
                .{ .status = "401 Unauthorized", .body = "{\"error\":\"invalid_grant\"}" },
                .{ .status = "200 OK", .body = "{not-valid-json" },
            };
            for (responses) |spec| {
                var stream = m.srv.accept(m.io) catch return;
                defer stream.close(m.io);

                var r_buf: [2048]u8 = undefined;
                var reader = stream.reader(m.io, &r_buf);
                var clen: usize = 0;
                while (true) {
                    const line = reader.interface.takeDelimiter('\n') catch break orelse break;
                    const trimmed = std.mem.trimEnd(u8, line, "\r");
                    if (trimmed.len == 0) break;
                    if (std.ascii.startsWithIgnoreCase(trimmed, "content-length:")) {
                        const val = std.mem.trim(u8, trimmed["content-length:".len..], " \t");
                        clen = std.fmt.parseInt(usize, val, 10) catch 0;
                    }
                }
                if (clen > 0) reader.interface.discardAll(clen) catch {};

                var w_buf: [1024]u8 = undefined;
                var writer = stream.writer(m.io, &w_buf);
                writer.interface.print(
                    "HTTP/1.1 {s}\r\nContent-Type: application/json\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
                    .{ spec.status, spec.body.len, spec.body },
                ) catch {};
                writer.interface.flush() catch {};
            }
        }
    };

    var mock = MockOAuth{ .srv = &srv, .io = io };
    var future = try io.concurrent(MockOAuth.serve, .{&mock});
    defer future.await(io);

    const token_url = try std.fmt.allocPrint(alloc, "http://127.0.0.1:{d}/token", .{port});
    defer alloc.free(token_url);
    const provider = korent.oauth2.Provider{
        .auth_url = "https://idp.example.com/auth",
        .token_url = token_url,
    };
    const opts = korent.oauth2.ExchangeOptions{
        .client_id = "cid",
        .client_secret = "csec",
        .redirect_uri = "https://app.example.com/cb",
        .code = "code_1",
        .code_verifier = "ver_1",
    };

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const tok = try korent.oauth2.exchangeCode(arena_state.allocator(), io, provider, opts);
    try std.testing.expectEqualStrings("tok_live_123", tok.access_token);
    try std.testing.expectEqualStrings("Bearer", tok.token_type.?);
    try std.testing.expectEqualStrings("ref_456", tok.refresh_token.?);
    try std.testing.expectEqual(@as(i64, 3600), tok.expires_in.?);

    try std.testing.expectError(error.OAuthTokenExchangeFailed, korent.oauth2.exchangeCode(arena_state.allocator(), io, provider, opts));
    try std.testing.expectError(error.InvalidOAuthResponse, korent.oauth2.exchangeCode(arena_state.allocator(), io, provider, opts));
}

// ============================================================================
// 2. HTTP Security, Middleware, Multipart, Flash, Redirects, Forms & UUID
// ============================================================================

test "hardening: CSRF blocks subdomain suffix spoofing and scheme downgrade; CORS preflight refuses disallowed origins" {
    const H = struct {
        fn ok(ctx: *korent.Context) !void {
            try ctx.ok(.{ .ok = true });
        }
    };
    const io = std.testing.io;
    const route = korent.Post("/mutate", H.ok);
    const csrf_cfg = korent.Csrf(.{
        .allowed_origins = &.{"https://app.example.com"},
        .allow_same_host = false,
    });
    const cors_cfg = korent.Cors(.{
        .allow_origins = &.{"https://app.example.com"},
        .allow_credentials = true,
    });

    // 1. Subdomain suffix spoofing (`https://app.example.com.evil.com`) in Origin or Referer
    for ([_][]const u8{
        "https://app.example.com.evil.com",
        "http://app.example.com",
    }) |bad_origin| {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        ht.req.method = .POST;
        ht.header("origin", bad_origin);
        var tc = korent.TestClient.init(std.testing.allocator, .{ .io = io, .csrf = csrf_cfg });
        try tc.handler.dispatch(route.path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 403), ht.res.status);
    }
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        ht.req.method = .POST;
        ht.header("referer", "https://app.example.com.evil.com/settings");
        var tc = korent.TestClient.init(std.testing.allocator, .{ .io = io, .csrf = csrf_cfg });
        try tc.handler.dispatch(route.path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 403), ht.res.status);
    }

    // 2. CORS preflight echoes allowed origin with credentials, omits header for evil origin
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        ht.req.method = .OPTIONS;
        ht.header("origin", "https://app.example.com");
        var tc = korent.TestClient.init(std.testing.allocator, .{ .io = io, .cors = cors_cfg });
        try tc.handler.dispatch(route.path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 204), ht.res.status);
        try std.testing.expectEqualStrings("https://app.example.com", ht.res.headers.get("Access-Control-Allow-Origin").?);
        try std.testing.expectEqualStrings("true", ht.res.headers.get("Access-Control-Allow-Credentials").?);
    }
    {
        var ht = httpz.testing.init(.{});
        defer ht.deinit();
        ht.req.method = .OPTIONS;
        ht.header("origin", "https://evil.example");
        var tc = korent.TestClient.init(std.testing.allocator, .{ .io = io, .cors = cors_cfg });
        try tc.handler.dispatch(route.path.action, ht.req, ht.res);
        try std.testing.expectEqual(@as(u16, 204), ht.res.status);
        try std.testing.expect(ht.res.headers.get("Access-Control-Allow-Origin") == null);
        try std.testing.expect(ht.res.headers.get("Access-Control-Allow-Credentials") == null);
    }
}

test "hardening: MemoryRateLimiter window rollover and max_keys eviction stay leak-free" {
    const alloc = std.testing.allocator;
    var limiter = korent.MemoryRateLimiter.init(std.testing.io, alloc, 2);
    defer limiter.deinit();

    try std.testing.expectEqual(@as(u64, 1), try limiter.hitAt("ip1", 10, 100));
    try std.testing.expectEqual(@as(u64, 2), try limiter.hitAt("ip1", 10, 105));
    // Window rollover at t = 110 resets counter to 1
    try std.testing.expectEqual(@as(u64, 1), try limiter.hitAt("ip1", 10, 110));

    // Saturate max_keys = 2 and force eviction
    _ = try limiter.hitAt("ip2", 10, 112);
    _ = try limiter.hitAt("ip3", 10, 113);
    try std.testing.expectEqual(@as(usize, 2), limiter.buckets.count());
}

test "hardening: multipart handles quoted and >128-byte boundaries, LF endings, double extensions, and malformed errors" {
    const alloc = std.testing.allocator;

    try std.testing.expectError(error.InvalidContentType, korent.multipart.parse(alloc, "application/json", "{}", 1024));
    try std.testing.expectError(error.MissingBoundary, korent.multipart.parse(alloc, "multipart/form-data", "--a--", 1024));
    try std.testing.expectError(error.MalformedMultipart, korent.multipart.parse(alloc, "multipart/form-data; boundary=abc", "--abc\r\nContent-Disposition: form-data; name=\"x\"\r\n\r\nval", 1024));

    // Quoted boundary with LF line endings and MIME parameter stripping
    const lf_body =
        "--quoted_b\n" ++
        "Content-Disposition: form-data; name=\"avatar\"; filename=\"shell.php.JPG\"\n" ++
        "Content-Type: image/jpeg; charset=binary\n\n" ++
        "JPEGDATA\n" ++
        "--quoted_b--\n";
    const parsed_lf = try korent.multipart.parse(alloc, "multipart/form-data; boundary=\"quoted_b\"", lf_body, 1024);
    defer alloc.free(parsed_lf.fields);
    defer alloc.free(parsed_lf.files);

    try std.testing.expect(try parsed_lf.fileChecked("avatar", .{
        .allowed_types = &.{"IMAGE/JPEG"},
        .allowed_extensions = &.{".jpg"},
    }) != null);
    try std.testing.expectError(error.UnsupportedFileType, parsed_lf.fileChecked("avatar", .{
        .allowed_extensions = &.{".png"},
    }));

    // 140-byte boundary exceeds 128-byte cap cleanly; 128-byte boundary parses
    const too_long_boundary: [140]u8 = @splat('b');
    try std.testing.expectError(
        error.MissingBoundary,
        korent.multipart.parse(alloc, "multipart/form-data; boundary=" ++ &too_long_boundary, "--a--", 1024),
    );
    const max_boundary: [128]u8 = @splat('b');
    const max_ct = "multipart/form-data; boundary=" ++ &max_boundary;
    const max_body = "--" ++ &max_boundary ++ "\r\nContent-Disposition: form-data; name=\"k\"\r\n\r\nv\r\n--" ++ &max_boundary ++ "--\r\n";
    const parsed_max = try korent.multipart.parse(alloc, max_ct, max_body, 1024);
    defer alloc.free(parsed_max.fields);
    defer alloc.free(parsed_max.files);
    try std.testing.expectEqualStrings("v", parsed_max.field("k").?);
}

test "hardening: FlashBag rejects oversized/tampered cookies and isSafeRedirectUrl blocks open redirects" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Oversized (>4096B) flash cookie returns empty bag
    const huge: [4097]u8 = @splat('A');
    try std.testing.expect(korent.flash.decode(arena, &huge, "sec").isEmpty());
    try std.testing.expect(korent.flash.decode(arena, "nodot", "sec").isEmpty());
    try std.testing.expect(korent.flash.decode(arena, "!!!.!!!", "sec").isEmpty());

    const encoded = try korent.flash.encode(arena, .{ .messages = &.{.{ .key = "ok", .value = "hi" }} }, "sec");
    const tampered = try arena.dupe(u8, encoded);
    tampered[tampered.len - 1] = if (tampered[tampered.len - 1] == 'A') 'B' else 'A';
    try std.testing.expect(korent.flash.decode(arena, tampered, "sec").isEmpty());

    // Open-redirect matrix
    try std.testing.expect(korent.utils.isSafeRedirectUrl("/dashboard?tab=1#top"));
    for ([_][]const u8{
        "",
        "https://evil.com",
        "//evil.com",
        "/\\evil.com",
        "/path\\back",
        "/ok\r\nSet-Cookie: a=1",
        "/ok\x00",
        "javascript:alert(1)",
    }) |bad_url| {
        try std.testing.expect(!korent.utils.isSafeRedirectUrl(bad_url));
    }
}

test "hardening: Form, Body, QueryParams, Static traversal, and Uuid parsing reject invalid inputs cleanly" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const Dto = struct {
        email: korent.validation.EmailField,
        count: i64,
    };
    const QDto = struct {
        page: i64,
    };
    const H = struct {
        fn formEp(ctx: *korent.Context, form: korent.Form(Dto)) !void {
            try ctx.ok(form.data);
        }
        fn bodyEp(ctx: *korent.Context, body: korent.Body(Dto)) !void {
            try ctx.ok(body.data);
        }
        fn queryEp(ctx: *korent.Context, q: korent.QueryParams(QDto)) !void {
            try ctx.ok(q.data);
        }
    };

    var client = korent.TestClient.init(alloc, .{ .io = io });

    // Form(T) error codes & malformed percent escapes decoded literally
    const f_route = korent.Post("/form", H.formEp);
    const r_missing = try client.call(f_route, .{ .body = "email=a%40b.com" });
    defer alloc.free(r_missing.body);
    try std.testing.expectEqual(@as(u16, 400), r_missing.status);

    const r_bad_int = try client.call(f_route, .{ .body = "email=a%40b.com&count=abc" });
    defer alloc.free(r_bad_int.body);
    try std.testing.expectEqual(@as(u16, 400), r_bad_int.status);

    const r_bad_pct_val = try client.call(f_route, .{ .body = "email=bad%ZZvalue&count=1%" });
    defer alloc.free(r_bad_pct_val.body);
    try std.testing.expectEqual(@as(u16, 400), r_bad_pct_val.status); // bad int "1%" -> 400

    const r_val_err = try client.call(f_route, .{ .body = "email=bad%ZZvalue&count=5" });
    defer alloc.free(r_val_err.body);
    try std.testing.expectEqual(@as(u16, 422), r_val_err.status);

    // Body(T) error codes
    const b_route = korent.Post("/json", H.bodyEp);
    const b_missing = try client.call(b_route, .{});
    defer alloc.free(b_missing.body);
    try std.testing.expectEqual(@as(u16, 400), b_missing.status);

    const b_bad = try client.call(b_route, .{ .body = "{broken" });
    defer alloc.free(b_bad.body);
    try std.testing.expectEqual(@as(u16, 400), b_bad.status);

    const b_val = try client.call(b_route, .{ .body = "{\"email\":\"nope\",\"count\":1}" });
    defer alloc.free(b_val.body);
    try std.testing.expectEqual(@as(u16, 422), b_val.status);

    // QueryParams(T) error codes
    const q_route = korent.Get("/q", H.queryEp);
    const q_missing = try client.call(q_route, .{});
    defer alloc.free(q_missing.body);
    try std.testing.expectEqual(@as(u16, 400), q_missing.status);

    const q_invalid = try client.call(q_route, .{ .query = &.{.{ "page", "xyz" }} });
    defer alloc.free(q_invalid.body);
    try std.testing.expectEqual(@as(u16, 400), q_invalid.status);

    // Static traversal matrix -> 403
    const static_route = korent.Static("/assets", ".zig-cache/korent_static_none");
    for ([_][]const u8{ "../secret", "sub/../../secret", "a\\b.txt", "C:file.txt", "a\x00b.txt", "/etc/passwd" }) |bad_rel| {
        const sres = try client.call(static_route, .{ .param_name = "filepath", .param_value = bad_rel });
        defer alloc.free(sres.body);
        try std.testing.expectEqual(@as(u16, 403), sres.status);
    }

    // Uuid parsing negative cases and uppercase normalization
    try std.testing.expectError(error.InvalidUuid, korent.Uuid.parse("short"));
    try std.testing.expectError(error.InvalidUuid, korent.Uuid.parse("550e8400x41d4-e29b-a716-446655440000"));
    try std.testing.expectError(error.InvalidUuid, korent.Uuid.parse("550e8400-e29b-41d4-a716-44665544000Z"));
    const upper_uuid = try korent.Uuid.parse("550E8400-E29B-41D4-A716-446655440000");
    var ubuf: [36]u8 = undefined;
    try std.testing.expectEqualStrings("550e8400-e29b-41d4-a716-446655440000", upper_uuid.toString(&ubuf));
}

// ============================================================================
// 3. Database / ORM / SQL Injection & Edge Cases
// ============================================================================

test "hardening: SQL dialect rewriting preserves quoted $N literals, paginate handles empty/zero inputs, and Blueprint blocks SQLi" {
    const alloc = std.testing.allocator;

    const State = struct {
        allocator: std.mem.Allocator,
        executed_sql: std.ArrayList([]const u8) = .empty,
        query_all_calls: usize = 0,
        next_count: ?i64 = 0,

        fn exec(_: *anyopaque, _: []const u8, _: []const korent.DbValue) anyerror!usize {
            return 0;
        }
        fn queryOne(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, _: []const korent.DbValue) anyerror!?korent.DbRow {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            try self.executed_sql.append(self.allocator, try self.allocator.dupe(u8, sql));
            if (self.next_count) |c| {
                const vals = try allocator.alloc(korent.DbValue, 1);
                vals[0] = .{ .int = c };
                return .{ .values = vals };
            }
            return null;
        }
        fn queryAll(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, _: []const korent.DbValue) anyerror![]korent.DbRow {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.query_all_calls += 1;
            try self.executed_sql.append(self.allocator, try self.allocator.dupe(u8, sql));
            return try allocator.alloc(korent.DbRow, 0);
        }
        fn begin(_: *anyopaque) anyerror!korent.Db {
            unreachable;
        }
        fn noopErr(_: *anyopaque) anyerror!void {}
        fn noopVoid(_: *anyopaque) void {}
        const vt = korent.Db.VTable{
            .exec = exec,
            .queryOne = queryOne,
            .queryAll = queryAll,
            .begin = begin,
            .commit = noopErr,
            .rollback = noopErr,
            .release = noopVoid,
            .deinit = noopVoid,
        };
    };

    const Item = struct {
        pub const table_name = "items";
        id: i64,
        price: i64,
        note: []const u8,
    };

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var st = State{ .allocator = arena };
    const sqlite_db = korent.Db{ .ptr = &st, .vtable = &State.vt, .dialect = .sqlite };

    // Single-quoted `$1` inside SQL string literal must stay `$1` when rewriting to `?`
    _ = try korent.Query(Item).init(sqlite_db, arena).fetch("note = 'cost is $1' AND price = $1", .{@as(i64, 5)});
    try std.testing.expectEqualStrings(
        "SELECT id, price, note FROM items WHERE note = 'cost is $1' AND price = ?",
        st.executed_sql.items[st.executed_sql.items.len - 1],
    );

    // Query.paginate with total == 0 short-circuits without calling queryAll, and page=0/per_page=0 default safely
    st.query_all_calls = 0;
    st.next_count = 0;
    const empty_page = try korent.Query(Item).init(sqlite_db, arena).paginate(null, .{}, 0, 0);
    try std.testing.expectEqual(@as(usize, 0), st.query_all_calls);
    try std.testing.expectEqual(@as(usize, 1), empty_page.page);
    try std.testing.expectEqual(@as(usize, 20), empty_page.per_page);
    try std.testing.expectEqual(@as(usize, 0), empty_page.total_pages);

    // Multi-operator filtered SQL builds expected Postgres placeholders
    const filtered_sql = try korent.Query(Item).init(sqlite_db, arena)
        .whereEq(.id, @as(i64, 1))
        .whereNe(.price, @as(i64, 0))
        .whereGt(.price, @as(i64, 2))
        .whereGte(.price, @as(i64, 3))
        .whereLt(.price, @as(i64, 9))
        .whereLte(.price, @as(i64, 8))
        .whereLike(.note, "%sale%")
        .buildFilteredSql();
    try std.testing.expectEqualStrings(
        "SELECT id, price, note FROM items WHERE id = $1 AND price != $2 AND price > $3 AND price >= $4 AND price < $5 AND price <= $6 AND note LIKE $7",
        filtered_sql,
    );

    // Blueprint rejects invalid SQL identifiers
    for ([_][]const u8{ "", "users--x", "users;drop", "bad name", "bad\"quote", "1table" }) |bad_ident| {
        var bp = korent.Blueprint.init(arena, bad_ident);
        _ = try bp.uuid("id");
        try std.testing.expectError(error.InvalidSqlIdentifier, bp.toCreateSql());
    }
}

// ============================================================================
// 4. Cache Concurrency, Redis Wire Protocol / Reconnect & JobQueue Validation
// ============================================================================

test "hardening: MemoryCacheStore exact TTL boundary, shrink-grow reuse, and concurrent RwLock stress" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    var cache = korent.MemoryCacheStore.init(io, alloc, 16);
    defer cache.deinit();

    // TTL boundary: now == exp is expired, now == exp - 1 is hit
    try cache.setAt("ttl", "ok", 10, 100);
    const ttl_hit = (try cache.getAt(alloc, "ttl", 109)).?;
    defer alloc.free(ttl_hit);
    try std.testing.expectEqualStrings("ok", ttl_hit);
    try std.testing.expect((try cache.getAt(alloc, "ttl", 110)) == null);

    // Shrink then grow overwrites without losing capacity tracking or leaking
    try cache.setAt("k", "very-long-initial-value", 60, 200);
    try cache.setAt("k", "tiny", 60, 201);
    try cache.setAt("k", "grown-larger-than-before-payload-1234567890", 60, 202);
    const grown = (try cache.getAt(alloc, "k", 202)).?;
    defer alloc.free(grown);
    try std.testing.expectEqualStrings("grown-larger-than-before-payload-1234567890", grown);

    // Concurrent RwLock writers + readers
    const Worker = struct {
        c: *korent.MemoryCacheStore,
        a: std.mem.Allocator,
        id: usize,
        fn run(w: @This()) void {
            var kbuf: [16]u8 = undefined;
            for (0..40) |i| {
                const key = std.fmt.bufPrint(&kbuf, "k_{d}_{d}", .{ w.id, i % 4 }) catch return;
                w.c.setAt(key, "payload", 10, @intCast(i)) catch return;
                if (w.c.getAt(w.a, key, @intCast(i)) catch null) |val| {
                    w.a.free(val);
                }
            }
        }
    };
    var f0 = try io.concurrent(Worker.run, .{Worker{ .c = &cache, .a = alloc, .id = 0 }});
    var f1 = try io.concurrent(Worker.run, .{Worker{ .c = &cache, .a = alloc, .id = 1 }});
    var f2 = try io.concurrent(Worker.run, .{Worker{ .c = &cache, .a = alloc, .id = 2 }});
    var f3 = try io.concurrent(Worker.run, .{Worker{ .c = &cache, .a = alloc, .id = 3 }});
    f0.await(io);
    f1.await(io);
    f2.await(io);
    f3.await(io);
}

test "hardening: redis.readReply protocol errors, binary bulk strings, and loopback reconnect recovery" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    // Protocol edge cases
    var r_empty = std.Io.Reader.fixed("\r\n");
    try std.testing.expectError(error.InvalidRedisReply, korent.redis.readReply(alloc, &r_empty));

    var r_unknown = std.Io.Reader.fixed("!weird\r\n");
    try std.testing.expectError(error.UnsupportedRedisReply, korent.redis.readReply(alloc, &r_unknown));

    var r_err = std.Io.Reader.fixed("-ERR wrongpass\r\n");
    try std.testing.expectError(error.RedisError, korent.redis.readReply(alloc, &r_err));

    var r_huge = std.Io.Reader.fixed("$999999999\r\n");
    try std.testing.expectError(error.RedisReplyTooLarge, korent.redis.readReply(alloc, &r_huge));

    var r_bin = std.Io.Reader.fixed("$6\r\na\r\nb\x00c\r\n");
    const bin_val = (try korent.redis.readReply(alloc, &r_bin)).?;
    defer alloc.free(bin_val);
    try std.testing.expectEqualSlices(u8, "a\r\nb\x00c", bin_val);

    // Loopback Redis mock server exercising connect/ping/drop/reconnect + zero-alloc & brpop commands
    const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var srv = try addr.listen(io, .{ .reuse_address = true });
    defer srv.deinit(io);
    const port = srv.socket.address.getPort();

    const MockRedis = struct {
        srv: *std.Io.net.Server,
        io: std.Io,

        fn readRespCmd(reader: *std.Io.Reader) !usize {
            const count_line = try reader.takeDelimiterExclusive('\n');
            reader.toss(1);
            const trimmed = std.mem.trimEnd(u8, count_line, "\r");
            const argc = try std.fmt.parseInt(usize, trimmed[1..], 10);
            for (0..argc) |_| {
                const len_line = try reader.takeDelimiterExclusive('\n');
                reader.toss(1);
                const len_trim = std.mem.trimEnd(u8, len_line, "\r");
                const blen = try std.fmt.parseInt(usize, len_trim[1..], 10);
                try reader.discardAll(blen + 2);
            }
            return argc;
        }

        fn serve(m: *@This()) void {
            // Session 1: PING -> reply PONG -> read SET then close cleanly with FIN so client sees EndOfStream and reconnects
            {
                var s1 = m.srv.accept(m.io) catch return;
                defer s1.close(m.io);
                var rb: [1024]u8 = undefined;
                var wb: [1024]u8 = undefined;
                var r = s1.reader(m.io, &rb);
                var w = s1.writer(m.io, &wb);
                _ = readRespCmd(&r.interface) catch return; // PING
                w.interface.writeAll("+PONG\r\n") catch return;
                w.interface.flush() catch return;
                _ = readRespCmd(&r.interface) catch return; // consume incoming SET before graceful FIN
            }
            // Session 2: client reconnects after seeing EOF -> serve SET, GET, SETEX, INCR, EXPIRE, DEL, LPUSH, BRPOP
            {
                var s2 = m.srv.accept(m.io) catch return;
                defer s2.close(m.io);
                var rb: [1024]u8 = undefined;
                var wb: [1024]u8 = undefined;
                var r = s2.reader(m.io, &rb);
                var w = s2.writer(m.io, &wb);
                const replies = [_][]const u8{
                    "+OK\r\n", // SET
                    "$1\r\nv\r\n", // GET
                    "+OK\r\n", // SETEX
                    ":1\r\n", // INCR
                    ":1\r\n", // EXPIRE
                    ":1\r\n", // DEL
                    ":1\r\n", // LPUSH
                    "*2\r\n$4\r\njobs\r\n$7\r\n{\"n\":1}\r\n", // BRPOP
                };
                for (replies) |rep| {
                    _ = readRespCmd(&r.interface) catch return;
                    w.interface.writeAll(rep) catch return;
                    w.interface.flush() catch return;
                }
            }
        }
    };

    var mock = MockRedis{ .srv = &srv, .io = io };
    var future = try io.concurrent(MockRedis.serve, .{&mock});
    defer future.await(io);

    var rc = try korent.RedisClient.connect(io, korent.Redis(.{ .host = "127.0.0.1", .port = port }));
    defer rc.deinit();

    try std.testing.expect(try rc.ping(alloc));
    try rc.set(alloc, "k", "v"); // triggers EOF -> reconnectLocked -> succeeds on session 2
    const got = (try rc.get(alloc, "k")).?;
    defer alloc.free(got);
    try std.testing.expectEqualStrings("v", got);

    try rc.setEx(alloc, "k2", 30, "v2");
    try std.testing.expectEqual(@as(u64, 1), try rc.incrWithExpiry(alloc, "cnt", 60));
    try rc.del(alloc, "k2");
    try rc.lpush(alloc, "jobs", "{\"n\":1}");
    const job = try rc.brpop(alloc, "jobs");
    defer alloc.free(job);
    try std.testing.expectEqualStrings("{\"n\":1}", job);
}

test "hardening: JobQueue.runWorkers rejects empty, empty-queue, and duplicate-queue worker configs" {
    const alloc = std.testing.allocator;
    const Dummy = struct {
        fn work(_: std.mem.Allocator, _: []const u8, _: []const u8) !void {}
    };
    var fake_rc = korent.RedisClient{ .io = std.testing.io, .cfg = .{}, .stream = null };
    const jq = korent.JobQueue{ .client = &fake_rc };

    try std.testing.expectError(error.NoWorkersConfigured, jq.runWorkers(alloc, &.{}));
    try std.testing.expectError(error.EmptyWorkerQueue, jq.runWorkers(alloc, &.{korent.Worker("", Dummy.work)}));
    try std.testing.expectError(error.DuplicateWorkerQueue, jq.runWorkers(alloc, &.{
        korent.Worker("emails", Dummy.work),
        korent.Worker("emails", Dummy.work),
    }));
}

// ============================================================================
// 5. Storage, S3 & Realtime (SSE, LiveKit, WsHub) Hardening
// ============================================================================

test "hardening: S3Backend URI-encodes keys, preserves non-default port in Host, guards bad endpoints; LocalBackend limits read size" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const bad_s3 = korent.S3Backend.init(io, .{
        .bucket = "b",
        .endpoint = "http://",
        .access_key = "ak",
        .secret_key = "sk",
    });
    try std.testing.expectError(error.InvalidS3Endpoint, bad_s3.get(alloc, "a.txt"));

    // Presign expiry bounds: 1 and 604_800 valid
    const cfg_valid = korent.S3(.{
        .bucket = "b",
        .endpoint = "https://s3.example.com",
        .access_key = "ak",
        .secret_key = "sk",
    }).s3;
    const min_url = try korent.S3Backend.presignUrlAt(alloc, cfg_valid, .GET, "k.txt", 1, 1_700_000_000);
    defer alloc.free(min_url);
    const max_url = try korent.S3Backend.presignUrlAt(alloc, cfg_valid, .GET, "k.txt", 604_800, 1_700_000_000);
    defer alloc.free(max_url);

    // Loopback S3 server verifies encoded path + Host:127.0.0.1:<port> + AWS4-HMAC-SHA256
    const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var srv = try addr.listen(io, .{ .reuse_address = true });
    defer srv.deinit(io);
    const port = srv.socket.address.getPort();

    const MockS3 = struct {
        srv: *std.Io.net.Server,
        io: std.Io,
        saw_encoded_path: bool = false,
        saw_host_port: bool = false,
        saw_sigv4: bool = false,

        fn serve(m: *@This(), expected_port: u16) void {
            var expected_host_buf: [32]u8 = undefined;
            const expected_host = std.fmt.bufPrint(&expected_host_buf, "127.0.0.1:{d}", .{expected_port}) catch return;
            for (0..3) |_| {
                var stream = m.srv.accept(m.io) catch return;
                defer stream.close(m.io);
                var rb: [2048]u8 = undefined;
                var reader = stream.reader(m.io, &rb);
                const req_line = reader.interface.takeDelimiter('\n') catch break orelse break;
                if (std.mem.indexOf(u8, req_line, "/b/avatars/my%20file.txt") != null) m.saw_encoded_path = true;

                var clen: usize = 0;
                while (true) {
                    const line = reader.interface.takeDelimiter('\n') catch break orelse break;
                    const trimmed = std.mem.trimEnd(u8, line, "\r");
                    if (trimmed.len == 0) break;
                    if (std.ascii.startsWithIgnoreCase(trimmed, "host:") and std.mem.indexOf(u8, trimmed, expected_host) != null) {
                        m.saw_host_port = true;
                    }
                    if (std.ascii.startsWithIgnoreCase(trimmed, "authorization:") and std.mem.indexOf(u8, trimmed, "AWS4-HMAC-SHA256") != null) {
                        m.saw_sigv4 = true;
                    }
                    if (std.ascii.startsWithIgnoreCase(trimmed, "content-length:")) {
                        const val = std.mem.trim(u8, trimmed["content-length:".len..], " \t");
                        clen = std.fmt.parseInt(usize, val, 10) catch 0;
                    }
                }
                if (clen > 0) reader.interface.discardAll(clen) catch {};

                const body = "ok-s3";
                var wb: [512]u8 = undefined;
                var writer = stream.writer(m.io, &wb);
                writer.interface.print("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ body.len, body }) catch {};
                writer.interface.flush() catch {};
            }
        }
    };

    var mock_s3 = MockS3{ .srv = &srv, .io = io };
    var future = try io.concurrent(MockS3.serve, .{ &mock_s3, port });

    const endpoint = try std.fmt.allocPrint(alloc, "http://127.0.0.1:{d}", .{port});
    defer alloc.free(endpoint);
    const s3 = korent.S3Backend.init(io, .{
        .bucket = "b",
        .region = "us-east-1",
        .endpoint = endpoint,
        .access_key = "MINIO",
        .secret_key = "MINIOSECRET",
    });

    try s3.put(alloc, "avatars/my file.txt", "hello", "text/plain");
    const got = try s3.get(alloc, "avatars/my file.txt");
    defer alloc.free(got);
    try std.testing.expectEqualStrings("ok-s3", got);
    try s3.delete(alloc, "avatars/my file.txt");

    future.await(io);
    try std.testing.expect(mock_s3.saw_encoded_path);
    try std.testing.expect(mock_s3.saw_host_port);
    try std.testing.expect(mock_s3.saw_sigv4);

    // LocalBackend max_bytes cap and key length / control char limits
    const local_dir = ".zig-cache/korent_hardening_uploads";
    defer std.Io.Dir.cwd().deleteTree(io, local_dir) catch {};
    const local = try korent.LocalBackend.init(io, .{ .dir = local_dir });

    try local.put(alloc, "cap.txt", "0123456789");
    try std.testing.expectError(error.StreamTooLong, local.get(alloc, "cap.txt", 4));

    const valid_nested = "dir/" ++ &@as([100]u8, @splat('a'));
    try local.put(alloc, valid_nested, "ok");
    try local.delete(alloc, valid_nested);
    try std.testing.expectError(error.InvalidStorageKey, local.put(alloc, &@as([1025]u8, @splat('a')), "x"));
    for ([_][]const u8{ "bad\x00k", "bad\rk", "bad\nk", "bad\tk" }) |ctrl_key| {
        try std.testing.expectError(error.InvalidStorageKey, local.put(alloc, ctrl_key, "x"));
    }
}

test "hardening: SSE rejects header injection, LiveKit rejects alg confusion, and WsHub handles missing rooms" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    // SSE frame-splitting prevention
    var sse_stream = korent.sse.Stream.init(alloc);
    try std.testing.expectError(error.InvalidSseField, sse_stream.send(.{ .id = "1\nevent: fake", .data = "hi" }));
    try std.testing.expectError(error.InvalidSseField, sse_stream.send(.{ .event = "tok\rdata: fake", .data = "hi" }));
    try sse_stream.send(.{ .event = "msg", .retry_ms = 500, .data = "a\r\nb\r\n" });
    try std.testing.expectEqualStrings("event: msg\nretry: 500\ndata: a\ndata: b\ndata: \n\n", sse_stream.bytes());

    // LiveKit verification security + TTL saturation
    const lk_cfg = korent.LiveKit(.{ .url = "wss://lk.example", .api_key = "lk_key", .api_secret = "lk_secret_key_32_bytes_minimum!!" });
    const sat_tok = try korent.livekit.createTokenAt(alloc, lk_cfg, .{ .identity = "u1", .ttl_seconds = std.math.maxInt(u64) }, 1_700_000_000);
    try std.testing.expect(sat_tok.len > 20);

    try std.testing.expectError(error.InvalidSignature, korent.livekit.verifyWebhookAt(alloc, .{ .url = "wss://x", .api_key = "k", .api_secret = "" }, "a.b.c", "{}", 10));
    try std.testing.expectError(error.InvalidFormat, korent.livekit.verifyWebhookAt(alloc, lk_cfg, "badtoken", "{}", 10));

    const bad_alg_tok = try buildCustomJwt(alloc, "{\"alg\":\"none\"}", "{\"iss\":\"lk_key\",\"sha256\":\"aa\",\"exp\":1800000000}", lk_cfg.api_secret);
    try std.testing.expectError(error.InvalidHeader, korent.livekit.verifyWebhookAt(alloc, lk_cfg, bad_alg_tok, "{}", 10));

    const wrong_iss_tok = try buildCustomJwt(alloc, "{\"alg\":\"HS256\"}", "{\"iss\":\"other_key\",\"sha256\":\"aa\",\"exp\":1800000000}", lk_cfg.api_secret);
    try std.testing.expectError(error.InvalidIssuer, korent.livekit.verifyWebhookAt(alloc, lk_cfg, wrong_iss_tok, "{}", 10));

    // WsHub leaving unknown room or unknown conn is safe and reclaims empty rooms cleanly
    var hub = korent.WsHub.init(std.testing.io, std.testing.allocator);
    defer hub.deinit();
    var c1: korent.WsConn = undefined;
    var c2: korent.WsConn = undefined;
    hub.leave("nonexistent", &c1);
    try hub.join("r1", &c1);
    hub.leave("r1", &c2);
    try std.testing.expectEqual(@as(usize, 1), hub.roomCount("r1"));
    hub.leave("r1", &c1);
    try std.testing.expectEqual(@as(usize, 0), hub.roomCount("r1"));
}

// ============================================================================
// 6. Kora Template & Validation Edge Cases
// ============================================================================

test "hardening: Kora HTML escapes XSS payloads, catches math errors, blocks traversal, and caps component recursion" {
    const alloc = std.testing.allocator;

    // XSS escaping
    const xss = try korent.template.render(alloc, "<p>{msg}</p>", .{ .msg = "<script>alert(\"x\" & 'y')</script>" });
    defer alloc.free(xss);
    try std.testing.expectEqualStrings("<p>&lt;script&gt;alert(&#34;x&#34; &amp; &#39;y&#39;)&lt;/script&gt;</p>", xss);

    // Arithmetic safety: division/modulo by zero and i64 overflow/minInt abs
    try std.testing.expectError(error.InvalidExpression, korent.template.render(alloc, "{a / b}", .{ .a = @as(i64, 5), .b = @as(i64, 0) }));
    try std.testing.expectError(error.InvalidExpression, korent.template.render(alloc, "{a % b}", .{ .a = @as(i64, 5), .b = @as(i64, 0) }));
    try std.testing.expectError(error.InvalidExpression, korent.template.render(alloc, "{a + 1}", .{ .a = std.math.maxInt(i64) }));
    try std.testing.expectError(error.InvalidExpression, korent.template.render(alloc, "{a | abs}", .{ .a = std.math.minInt(i64) }));

    // Minified multi-tag HTML + template name traversal + component depth cap
    const minified = try korent.template.render(alloc, "<div>@if(ok){<span>hi</span>}</div>", .{ .ok = true });
    defer alloc.free(minified);
    try std.testing.expectEqualStrings("<div><span>hi</span></div>", minified);

    var engine = korent.Kora.init(alloc);
    defer engine.deinit();
    for ([_][]const u8{ "../secret.html", "/etc/passwd", "a\\b.html", "a\x00b.html" }) |bad_name| {
        try std.testing.expectError(error.InvalidTemplateName, engine.render(bad_name, .{}));
    }

    try engine.addTemplate("components/SelfLoop.kora", "<SelfLoop />");
    try engine.addTemplate("loop.html", "<SelfLoop />");
    try std.testing.expectError(error.MaxTemplateDepthExceeded, engine.render("loop.html", .{}));
}

test "hardening: DateField, SlugField, FloatField, EmailField, and UrlField reject adversarial inputs" {
    const v = korent.validation;
    var errs: std.ArrayList(v.FieldError) = .empty;

    const Adv = struct {
        date: v.DateField,
        slug_opt: v.SlugField(.{ .min_len = 0, .max_len = 20 }),
        score: v.FloatField(.{ .min = 0.0, .max = 100.0 }),
        email: v.EmailField,
        url: v.UrlField,
    };

    // Valid leap day + empty optional min_len=0 slug must succeed with 0 heap allocations
    try v.validateStruct(std.testing.failing_allocator, Adv{
        .date = .{ .value = "2024-02-29" },
        .slug_opt = .{ .value = "" },
        .score = .{ .value = 50.0 },
        .email = .{ .value = "ada@example.com" },
        .url = .{ .value = "https://korent.dev" },
    }, "", &errs);
    try std.testing.expectEqual(@as(usize, 0), errs.items.len);

    // Invalid calendar dates, non-ASCII/separator digits, NaN/Inf, and control chars
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    for ([_][]const u8{ "2023-02-29", "2024-04-31", "20_4-01-01", "+024-01-01" }) |bad_date| {
        var d_errs: std.ArrayList(v.FieldError) = .empty;
        try v.validateStruct(alloc, Adv{
            .date = .{ .value = bad_date },
            .slug_opt = .{ .value = "ok" },
            .score = .{ .value = std.math.nan(f64) },
            .email = .{ .value = "ada\x00@example.com" },
            .url = .{ .value = "https://korent.dev/\x07bad" },
        }, "", &d_errs);
        try std.testing.expectEqual(@as(usize, 4), d_errs.items.len);
        try std.testing.expectEqualStrings("date", d_errs.items[0].field);
        try std.testing.expectEqualStrings("score", d_errs.items[1].field);
        try std.testing.expectEqualStrings("email", d_errs.items[2].field);
        try std.testing.expectEqualStrings("url", d_errs.items[3].field);
    }

    var inf_errs: std.ArrayList(v.FieldError) = .empty;
    try v.validateStruct(alloc, .{
        .inf = v.FloatField(.{}){ .value = std.math.inf(f64) },
    }, "", &inf_errs);
    try std.testing.expectEqual(@as(usize, 1), inf_errs.items.len);
}

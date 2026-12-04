const std = @import("std");
const korent = @import("korent");

test "jwt sign, verify, tamper, and expiry" {
    const allocator = std.testing.allocator;
    const secret = "super-secret-korent-key";

    const token = try korent.jwt.sign(allocator, secret, .{
        .sub = "user-123",
        .iat = 1_700_000_000,
        .exp = 1_700_003_600,
        .role = "admin",
    });
    defer allocator.free(token);

    const claims = try korent.jwt.verifyAt(allocator, secret, token, 1_700_000_100);
    defer korent.jwt.freeClaims(allocator, claims);
    try std.testing.expectEqualStrings("user-123", claims.sub);
    try std.testing.expectEqualStrings("admin", claims.role);
    try std.testing.expectEqualStrings("access", claims.token_type);

    try std.testing.expectError(error.InvalidSignature, korent.jwt.verifyAt(allocator, "wrong-secret", token, 1_700_000_100));
    try std.testing.expectError(error.Expired, korent.jwt.verifyAt(allocator, secret, token, 1_700_004_000));
}

test "signRefreshToken mints refresh token with unique jti" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const cfg = korent.Auth(.{ .jwt_secret = "refresh-secret", .token_ttl_seconds = 60 });

    const tok = try korent.jwt.signRefreshToken(allocator, io, cfg, "u-9", "member", 86400);
    defer allocator.free(tok);

    const claims = try korent.jwt.verify(allocator, io, cfg.jwt_secret, tok);
    defer korent.jwt.freeClaims(allocator, claims);
    try std.testing.expectEqualStrings("refresh", claims.token_type);
    try std.testing.expect(claims.jti != null and claims.jti.?.len == 36);
}

test "JWT permissions survive signing and verification" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const cfg = korent.Auth(.{ .jwt_secret = "permissions-secret" });
    const permissions = [_][]const u8{ "posts:read", "posts:write", "comments:moderate" };

    const token = try korent.jwt.signForUserWithPermissions(
        allocator,
        io,
        cfg,
        "u-10",
        "member",
        &permissions,
    );
    defer allocator.free(token);

    const claims = try korent.jwt.verify(allocator, io, cfg.jwt_secret, token);
    defer korent.jwt.freeClaims(allocator, claims);
    try std.testing.expect(claims.permissions != null);
    try std.testing.expectEqual(@as(usize, 3), claims.permissions.?.len);
    try std.testing.expectEqualStrings("posts:read", claims.permissions.?[0]);
    try std.testing.expectEqualStrings("posts:write", claims.permissions.?[1]);
    try std.testing.expectEqualStrings("comments:moderate", claims.permissions.?[2]);
}

test "password hash and verify" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const hashed = try korent.password.hash(allocator, io, "s3cr3t-pass!");
    defer allocator.free(hashed);

    try std.testing.expect(std.mem.startsWith(u8, hashed, "$argon2id$"));
    try std.testing.expect(korent.password.verify(allocator, io, hashed, "s3cr3t-pass!"));
    try std.testing.expect(!korent.password.verify(allocator, io, hashed, "wrong-password"));
}

test "HttpOnly cookie auth works end-to-end with AuthUser, RequireRole, refresh, and logout" {
    const H = struct {
        fn login(ctx: *korent.Context) !void {
            _ = try ctx.setAuthCookie("user-42", "admin");
            _ = try ctx.setRefreshCookie("user-42", "admin");
            try ctx.ok(.{ .logged_in = true });
        }

        fn profile(ctx: *korent.Context, user: korent.AuthUser) !void {
            try ctx.ok(.{ .sub = user.sub, .role = user.role });
        }

        fn adminOnly(ctx: *korent.Context, admin: korent.RequireRole("admin")) !void {
            try ctx.ok(.{ .admin_sub = admin.sub });
        }

        fn refresh(ctx: *korent.Context) !void {
            const claims = ctx.verifyRefreshCookie() catch return ctx.unauthorized("Invalid refresh cookie");
            _ = try ctx.setAuthCookieWithPermissions(claims.sub, claims.role, claims.permissions orelse &.{});
            try ctx.ok(.{ .refreshed = claims.sub });
        }

        fn logout(ctx: *korent.Context) !void {
            try ctx.clearAuthCookies();
            try ctx.ok(.{ .logged_out = true });
        }
    };

    const auth_cfg = korent.Auth(.{ .jwt_secret = "cookie-auth-test-secret" });
    const login_route = korent.Post("/login", H.login);
    const me_route = korent.Get("/me", H.profile);
    const admin_route = korent.Get("/admin", H.adminOnly);
    const refresh_route = korent.Post("/refresh", H.refresh);
    const logout_route = korent.Post("/logout", H.logout);

    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var client = korent.TestClient.init(allocator, .{ .io = io, .auth = auth_cfg });

    // 1. Login sets HttpOnly session + refresh cookies
    const login_res = try client.call(login_route, .{});
    defer allocator.free(login_res.body);
    try std.testing.expectEqual(@as(u16, 200), login_res.status);

    // Mint tokens for Cookie header verification
    const session_tok = try korent.jwt.signForUser(allocator, io, auth_cfg, "user-42", "admin");
    defer allocator.free(session_tok);
    const refresh_tok = try korent.jwt.signRefreshToken(allocator, io, auth_cfg, "user-42", "admin", 3600);
    defer allocator.free(refresh_tok);

    const cookie_hdr = try std.fmt.allocPrint(allocator, "korent_session={s}; korent_refresh={s}", .{ session_tok, refresh_tok });
    defer allocator.free(cookie_hdr);

    // 2. Protected AuthUser route authenticates automatically from korent_session cookie
    const me_res = try client.call(me_route, .{ .cookie = cookie_hdr });
    defer allocator.free(me_res.body);
    try std.testing.expectEqual(@as(u16, 200), me_res.status);
    try std.testing.expect(std.mem.indexOf(u8, me_res.body, "\"user-42\"") != null);

    // 3. RequireRole("admin") route also authenticates automatically from cookie
    const admin_res = try client.call(admin_route, .{ .cookie = cookie_hdr });
    defer allocator.free(admin_res.body);
    try std.testing.expectEqual(@as(u16, 200), admin_res.status);
    try std.testing.expect(std.mem.indexOf(u8, admin_res.body, "\"admin_sub\":\"user-42\"") != null);

    const refresh_as_access_cookie = try std.fmt.allocPrint(allocator, "korent_session={s}", .{refresh_tok});
    defer allocator.free(refresh_as_access_cookie);
    const refresh_as_access = try client.call(admin_route, .{ .cookie = refresh_as_access_cookie });
    defer allocator.free(refresh_as_access.body);
    try std.testing.expectEqual(@as(u16, 401), refresh_as_access.status);

    const access_as_refresh_cookie = try std.fmt.allocPrint(allocator, "korent_refresh={s}", .{session_tok});
    defer allocator.free(access_as_refresh_cookie);
    const access_as_refresh = try client.call(refresh_route, .{ .cookie = access_as_refresh_cookie });
    defer allocator.free(access_as_refresh.body);
    try std.testing.expectEqual(@as(u16, 401), access_as_refresh.status);

    // 4. Refresh route verifies korent_refresh cookie
    const refresh_res = try client.call(refresh_route, .{ .cookie = cookie_hdr });
    defer allocator.free(refresh_res.body);
    try std.testing.expectEqual(@as(u16, 200), refresh_res.status);
    try std.testing.expect(std.mem.indexOf(u8, refresh_res.body, "\"refreshed\":\"user-42\"") != null);

    // 5. Missing cookie + missing Authorization header returns 401
    const unauth_res = try client.call(me_route, .{});
    defer allocator.free(unauth_res.body);
    try std.testing.expectEqual(@as(u16, 401), unauth_res.status);

    // 6. Logout clears cookies cleanly
    const logout_res = try client.call(logout_route, .{});
    defer allocator.free(logout_res.body);
    try std.testing.expectEqual(@as(u16, 200), logout_res.status);
}

test "loadUser(User) populates ctx.user(User) and CurrentUser(User) reuses it without duplicate DB queries" {
    const Account = struct {
        pub const table_name = "accounts";
        id: i64,
        email: []const u8,
        name: []const u8,
    };

    const MockDb = struct {
        query_count: usize = 0,
        row_vals: []const korent.DbValue,

        fn exec(_: *anyopaque, _: []const u8, _: []const korent.DbValue) anyerror!usize {
            return 0;
        }
        fn queryOne(ptr: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror!?korent.DbRow {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.query_count += 1;
            return .{ .values = self.row_vals };
        }
        fn queryAll(_: *anyopaque, allocator: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror![]korent.DbRow {
            return try allocator.alloc(korent.DbRow, 0);
        }
        fn begin(ptr: *anyopaque) anyerror!korent.Db {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            return self.database();
        }
        fn noopErr(_: *anyopaque) anyerror!void {}
        fn noopVoid(_: *anyopaque) void {}

        const vtable = korent.Db.VTable{
            .exec = exec,
            .queryOne = queryOne,
            .queryAll = queryAll,
            .begin = begin,
            .commit = noopErr,
            .rollback = noopErr,
            .release = noopVoid,
            .deinit = noopVoid,
        };

        fn database(self: *@This()) korent.Db {
            return .{ .ptr = @ptrCast(self), .vtable = &vtable, .dialect = .postgres };
        }
    };

    const H = struct {
        fn fromContext(ctx: *korent.Context) !void {
            const u = ctx.user(Account) orelse return ctx.ok(.{ .guest = true });
            try ctx.ok(.{ .id = u.id, .email = u.email, .name = u.name });
        }

        fn fromExtractor(ctx: *korent.Context, current: korent.CurrentUser(Account)) !void {
            // Both `current.data` and `ctx.user(Account)` are populated
            const from_ctx = ctx.user(Account).?;
            try std.testing.expectEqual(current.data.id, from_ctx.id);
            try ctx.ok(.{ .email = current.data.email, .role = current.role });
        }
    };

    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const auth_cfg = korent.Auth(.{ .jwt_secret = "user-loader-secret" });

    const vals = [_]korent.DbValue{
        .{ .int = 7 },
        .{ .text = "ada@korent.dev" },
        .{ .text = "Ada Lovelace" },
    };
    var mock = MockDb{ .row_vals = &vals };

    const tok = try korent.jwt.signForUser(allocator, io, auth_cfg, "7", "member");
    defer allocator.free(tok);
    const cookie_hdr = try std.fmt.allocPrint(allocator, "korent_session={s}", .{tok});
    defer allocator.free(cookie_hdr);

    const ctx_route = korent.Get("/ctx-user", H.fromContext);
    const ext_route = korent.Get("/ext-user", H.fromExtractor);

    // 1. With loadUser(Account) middleware: handler just reads ctx.user(Account)
    var client = korent.TestClient.init(allocator, .{
        .io = io,
        .auth = auth_cfg,
        .db = mock.database(),
        .middleware = &.{korent.loadUser(Account)},
    });

    const res1 = try client.call(ctx_route, .{ .cookie = cookie_hdr });
    defer allocator.free(res1.body);
    try std.testing.expectEqual(@as(u16, 200), res1.status);
    try std.testing.expect(std.mem.indexOf(u8, res1.body, "\"ada@korent.dev\"") != null);
    try std.testing.expectEqual(@as(usize, 1), mock.query_count);

    // 2. Public request without cookie/header -> ctx.user(Account) is null
    const guest_res = try client.call(ctx_route, .{});
    defer allocator.free(guest_res.body);
    try std.testing.expectEqual(@as(u16, 200), guest_res.status);
    try std.testing.expect(std.mem.indexOf(u8, guest_res.body, "\"guest\":true") != null);
    try std.testing.expectEqual(@as(usize, 1), mock.query_count);

    // 3. Combining loadUser(Account) + CurrentUser(Account) reuses ctx.user(Account) (only 1 DB query)
    mock.query_count = 0;
    const res2 = try client.call(ext_route, .{ .cookie = cookie_hdr });
    defer allocator.free(res2.body);
    try std.testing.expectEqual(@as(u16, 200), res2.status);
    try std.testing.expect(std.mem.indexOf(u8, res2.body, "\"ada@korent.dev\"") != null);
    try std.testing.expectEqual(@as(usize, 1), mock.query_count);
}

test "oauth2.generatePkce, generateState, and authorizationUrl build valid S256 redirect URL" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const pkce = korent.oauth2.generatePkce(io);
    const state = korent.oauth2.generateState(io);
    try std.testing.expectEqual(@as(usize, 43), pkce.verifier.len);
    try std.testing.expectEqual(@as(usize, 43), pkce.challenge.len);
    try std.testing.expect(!std.mem.eql(u8, &pkce.verifier, &pkce.challenge));

    const url = try korent.oauth2.authorizationUrl(allocator, korent.oauth2.google, .{
        .client_id = "cid-123",
        .redirect_uri = "https://app.example.com/auth/google/callback",
        .state = &state,
        .code_challenge = &pkce.challenge,
    });
    defer allocator.free(url);

    try std.testing.expect(std.mem.startsWith(u8, url, "https://accounts.google.com/o/oauth2/v2/auth?response_type=code&client_id=cid-123"));
    try std.testing.expect(std.mem.indexOf(u8, url, "code_challenge_method=S256") != null);
    try std.testing.expect(std.mem.indexOf(u8, url, "redirect_uri=https%3A%2F%2Fapp.example.com%2Fauth%2Fgoogle%2Fcallback") != null);
}

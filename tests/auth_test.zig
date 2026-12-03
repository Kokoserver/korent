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
    defer {
        allocator.free(claims.sub);
        allocator.free(claims.role);
        if (claims.jti) |j| allocator.free(j);
        allocator.free(claims.token_type);
    }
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
    defer {
        allocator.free(claims.sub);
        allocator.free(claims.role);
        if (claims.jti) |j| allocator.free(j);
        allocator.free(claims.token_type);
    }
    try std.testing.expectEqualStrings("refresh", claims.token_type);
    try std.testing.expect(claims.jti != null and claims.jti.?.len == 36);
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
            _ = try ctx.setAuthCookie(claims.sub, claims.role);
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

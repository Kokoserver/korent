# Authentication & Security

Start with the [authentication configuration](https://kokoserver.github.io/korent/docs/auth#auth-config). That guide also covers [OAuth and Google sign in](https://kokoserver.github.io/korent/docs/auth#oauth2-pkce).

## Password Hashing (Argon2id)

```zig
const hash = try korent.password.hash(ctx.arena, ctx.io, plaintext);
const valid = korent.password.verify(ctx.arena, ctx.io, hash, plaintext);
```

## Access & Refresh Tokens (HS256 JWT)

```zig
const access = try ctx.signToken(user_id_str, "member");
const refresh = try ctx.signRefreshToken(user_id_str, "member", 7 * 86400);
```

For users with multiple permissions, include them in the access token:

```zig
const permissions = &.{ "posts:read", "posts:write", "comments:moderate" };
const access = try ctx.signTokenWithPermissions(user_id_str, "member", permissions);
```

Protect a route with one of those permissions:

```zig
fn createPost(ctx: *korent.Context, access: korent.RequirePermission("posts:write")) !void {
    try ctx.created(.{ .user_id = access.sub });
}
```

`RequirePermission` returns `403` if the token lacks the exact permission. Permissions are claims in the signed JWT, so changes apply when the user receives a newly issued token or the current one expires.

## Protecting Routes & Revocation

- Add `user: korent.AuthUser` for any authenticated user (`401` on missing/invalid/expired/revoked token).
- Add `admin: korent.RequireRole("admin")` to enforce role membership (`403` on mismatch).
- Add `access: korent.RequirePermission("posts:write")` to enforce a specific JWT permission (`403` if absent).
- When Redis is configured, use `ctx.revokeToken(jti, ttl_seconds)` to revoke an access token that has a `jti` claim. Check the optional claim before calling, and keep the revocation entry for at least the token's remaining lifetime. For browser logout, clear the auth cookies with `ctx.clearAuthCookies()`.

Access token revocation and clearing browser cookies are separate from the refresh policy. If your app must end a session across devices or apply changed permissions on refresh, check the current account and refresh session before issuing new credentials. See [browser login and refresh](frontend-guide.md#handle-login-refresh-and-logout).

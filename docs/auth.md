# Authentication & Security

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

## Protecting Routes & Revocation

- Add `user: korent.AuthUser` for any authenticated user (`401` on missing/invalid/expired/revoked token).
- Add `admin: korent.RequireRole("admin")` to enforce role membership (`403` on mismatch).
- On logout, call `try ctx.revokeToken(user.jti.?, 3600)` when Redis is configured; subsequent requests with that token are automatically rejected with `401`.

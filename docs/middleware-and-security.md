# Middleware, Security & Compression (`src/core/middleware.zig`)

## Built-in Request Pipeline

The request pipeline runs these stages. CORS, CSRF, rate limiting, and compression run when configured.

1. Request ID (`X-Request-ID`) & baseline OWASP headers.
2. CORS preflight & header reflection (`Config.cors = korent.Cors(.{ ... })`).
3. Origin/Referer CSRF enforcement (`Config.csrf = korent.Csrf(.{ ... })`).
4. Fixed-window rate limiting (`Config.rate_limit = korent.RateLimit(.{ ... })`, using Redis when configured or `MemoryRateLimiter` fallback).
5. User global middleware (`Config.middleware`), returning `true` to continue or `false` to short-circuit.
6. Route handler (plus any `korent.Guard(mw, ...)` group middleware).
7. Response compression (`Config.compression = korent.Compression(.{ ... })`).

## Security Headers & CSRF

```zig
.cors = korent.Cors(.{
    .allow_origins = &.{"https://app.example.com"},
    .allow_credentials = true,
}),
.csrf = korent.Csrf(.{
    .allow_same_host = true,
    .exempt_prefixes = &.{"/api/v1/webhooks/"},
}),
.middleware = &.{
    korent.securityHeaders(.{
        .content_security_policy = "default-src 'self'",
    }),
},
```

## Response Compression (`zstd`, `gzip`, `deflate`, optional `br`)

```zig
.compression = korent.Compression(.{
    .min_bytes = 1024,
    .level = .fastest, // .fastest | .default | .best
    .zstd = true,      // Pure-Zig RFC 8878 Zstandard
    .gzip = true,
    .deflate = true,
    // Optional: plug in a custom Brotli encoder (e.g. libbrotli)
    // .brotli_encoder = myBrotliCompress,
}),
```

Automatically parses RFC 9110 `Accept-Encoding` quality values (`q`), selects the best enabled encoding (`br` > `zstd` > `gzip` > `deflate` on equal quality), compresses eligible text/JSON/HTML/SVG responses, sets `Vary: Accept-Encoding`, and skips compression if the compressed output is not smaller.

## Writing Custom Middleware

```zig
fn requireApiUser(ctx: *korent.Context) anyerror!bool {
    if (ctx.user(User) == null) {
        try ctx.unauthorized("Sign in first");
        return false;
    }
    return true;
}
```

Replace `User` with your model and register `korent.loadUser(User)` before this middleware. For proxy IP handling and Redis failure behavior, see [routing and middleware](routing.md#middleware).

# Routing, Extractors & Middleware

## Route Constructors

- `korent.Get(pattern, handler)`
- `korent.Post(pattern, handler)`
- `korent.Put(pattern, handler)`
- `korent.Patch(pattern, handler)`
- `korent.Delete(pattern, handler)`
- `korent.Include(prefix, &.{ ... })`
- `korent.Ws("/ws/:room", onMessage)`
- `korent.Static("/static", "./public")`

## Comptime Extractors

Declare extractors directly as handler parameters—Korent parses, validates, and documents them in OpenAPI automatically:

- `*korent.Context` — request/response helpers (`ok`, `created`, `noContent`, `err`, `notFound`, `cookie`, `setCookie`, `sendSse`).
- Path parameters (`u64`, `i64`, `bool`, `[]const u8`, `korent.Uuid`) matched positionally against `:param` segments (`400` on invalid format).
- `korent.Body(T)` — JSON request body parsed + validated (`400` on bad JSON, `422` on validation errors with dotted/indexed paths).
- `korent.QueryParams(T)` — typed URL query string with defaults and `?T` optionals.
- `korent.AuthUser`, `korent.RequireRole("admin")` & `korent.RequirePermission("posts:write")` — JWT authentication and role/permission checks (`401`/`403`) with optional Redis revocation checks.

## Middleware

- **Global**: `.middleware = &.{ myMiddleware }` in `Korent(.{ ... })`.
- **Per-route**: `korent.Guard(myMiddleware, korent.Get("/secret", handler))`.
- Return `true` to continue, or `false` after writing a response.

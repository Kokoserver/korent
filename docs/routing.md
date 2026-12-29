# Routing, Extractors & Middleware

## Route Constructors

- `korent.Get(pattern, handler)`
- `korent.Post(pattern, handler)`
- `korent.Put(pattern, handler)`
- `korent.Patch(pattern, handler)`
- `korent.Delete(pattern, handler)`
- `korent.Include(prefix, &.{ ... })`
- `korent.Routes(.{ ... })`: creates a reusable route slice for export from a route module
- `korent.Ws("/ws/:room", onMessage)`
- `korent.Static("/static", "./public")`

For example, export `pub const routes = korent.Routes(.{ korent.Get("", listPosts) });` from `routes/posts.zig`, then mount it with `korent.Include("/posts", @import("routes/posts.zig").routes)`.

## Request extractors

Declare extractors as handler parameters. Korent derives route metadata at compile time, then parses and validates incoming values when a request arrives.

- `*korent.Context`: request/response helpers (`ok`, `created`, `noContent`, `err`, `notFound`, `cookie`, `setCookie`, `sendSse`).
- Path parameters (`u64`, `i64`, `bool`, `[]const u8`, `korent.Uuid`) matched positionally against `:param` segments (`400` on invalid format).
- `korent.Body(T)`: JSON request body parsed + validated (`400` on bad JSON, `422` on validation errors with dotted/indexed paths).
- `korent.Form(T)` parses validated URL-encoded form data from an HTML form or an API client.
- `korent.XmlBody(T)` parses and validates an XML request body.
- `korent.QueryParams(T)`: typed URL query string with defaults and `?T` optionals.
- `korent.AuthUser`, `korent.RequireRole("admin")` & `korent.RequirePermission("posts:write")`: JWT authentication and role/permission checks (`401`/`403`) with optional Redis revocation checks.

`Body(T)`, `Form(T)`, `XmlBody(T)`, and `QueryParams(T)` unwrap validated fields automatically onto `.data` (such as `body.data.email`), with `.raw` holding the original wrapped struct. See [Unwrapped validated input](validation.md#unwrap-validated-input).

## Middleware

- **Global**: `.middleware = &.{ myMiddleware }` in `Korent(.{ ... })`.
- **Per-route**: `korent.Guard(myMiddleware, korent.Get("/secret", handler))`.
- Return `true` to continue, or `false` after writing a response.
- For cookie-authenticated requests that change application state, configure CSRF protection for the application or attach the appropriate middleware to the routes.
- JWT secrets must contain at least 32 bytes; generate a random secret and set `JWT_SECRET` rather than using a source-code fallback.
- Configured Redis rate limiting returns `503` when Redis is unavailable. By default it uses the socket peer IP, so clients behind one proxy share that proxy's bucket. Enable `.trust_proxy = true` only when the app receives traffic exclusively from a trusted proxy that strips or overwrites incoming forwarding headers.

See [named and inherited parameters](https://kokoserver.github.io/korent/docs/path-parameters#named-and-inherited) for route prefixes and [deployment](deployment.md) for reverse proxy setup.

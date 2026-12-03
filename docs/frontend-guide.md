# Frontend Integration Guide (SvelteKit, Next.js, Vite SPAs)

Korent is designed to pair cleanly with modern TypeScript frontends with zero extra tooling.

## 1. Live Dev Loop (`korent dev --ts`)

Watch `src/` for `.zig` changes, auto-regenerate your TypeScript API client, and restart the backend on save:

```bash
korent dev --ts frontend/src/lib/api.ts
```

Or generate the TypeScript client once:

```bash
zig build run -- gen:ts frontend/src/lib/api.ts
```

## 2. Same-Origin Dev Proxy (Zero CORS Headaches)

Proxy `/api` to Korent in local dev so `HttpOnly` cookies stay same-origin:

### Vite / SvelteKit (`vite.config.ts`)

```ts
export default defineConfig({
  server: {
    proxy: {
      '/api': 'http://127.0.0.1:8080',
    },
  },
});
```

### Next.js (`next.config.ts`)

```ts
const nextConfig = {
  async rewrites() {
    return [{ source: '/api/:path*', destination: 'http://127.0.0.1:8080/api/:path*' }];
  },
};
export default nextConfig;
```

## 3. Cookie Auth + CSRF + Multi-Origin CORS (Cross-Origin Production)

```zig
const app = korent.Korent(.{
    .debug = is_dev, // auto-sets cookie_secure = !debug
    .auth = korent.Auth(.{ .jwt_secret = secret }),
    .cors = korent.Cors(.{
        .allow_origins = &.{ "http://localhost:5173", "https://app.example.com" },
        .allow_credentials = true,
    }),
    .middleware = &.{
        korent.csrfProtect(&.{ "http://localhost:5173", "https://app.example.com" }),
        korent.loadUser(User),
    },
    .routes = korent.Routes(.{
        korent.Include("/api", korent.Routes(.{
            korent.Post("/login", login),
            korent.Get("/me", me).returns(User),
        })),
        // Single-binary SPA hosting (optional): serves Vite `dist/` with index.html fallback
        korent.StaticSpa("./frontend/dist"),
    }),
});
```

## 5. Auth Lifecycle: Login, Silent Refresh, Logout

Backend (`/api/auth/*`):

```zig
fn login(ctx: *korent.Context, body: korent.Body(LoginReq)) !void {
    const user = try verifyCredentials(ctx, body.data);
    _ = try ctx.setAuthCookie(user.id_str, user.role);    // korent_session (1h)
    _ = try ctx.setRefreshCookie(user.id_str, user.role); // korent_refresh (7d)
    try ctx.ok(user);
}

fn refresh(ctx: *korent.Context) !void {
    const claims = ctx.verifyRefreshCookie() catch return ctx.unauthorized("Session expired");
    _ = try ctx.setAuthCookie(claims.sub, claims.role);
    try ctx.ok(.{ .ok = true });
}

fn logout(ctx: *korent.Context, user: korent.AuthUser) !void {
    if (user.jti) |jti| ctx.revokeToken(jti, 3600) catch {};
    try ctx.clearAuthCookies();
    ctx.noContent();
}
```

Frontend (opt-in silent refresh with single-flight deduplication):

```ts
const api = createApiClient({
  baseUrl: '/api',
  refreshPath: '/auth/refresh',
  onAuthFailure: () => { window.location.href = '/login'; },
});
```

- On a `401`, the client calls `POST /api/auth/refresh` once (shared across concurrent requests) and retries the original request a single time.
- If refresh fails, `onAuthFailure` runs and the original `KorentError(401)` is thrown.
- Requests to `refreshPath` itself never trigger a refresh (no infinite loops).

### Server-side calls (SvelteKit Remote Functions / Next.js Server Actions)

Forward the browser's cookies to Korent:

```ts
import { getRequestEvent } from '$app/server';

const { request } = getRequestEvent();
const api = createApiClient({
  baseUrl: 'http://127.0.0.1:8080',
  headers: { cookie: request.headers.get('cookie') ?? '' },
});
```

Call `/login`, `/refresh`, and `/logout` from the browser so `Set-Cookie` lands directly in the user's cookie jar.

## 6. Using the Generated TypeScript Client & SvelteKit Remote Functions (Valibot)

Generate Valibot v1 schemas directly from your Zig validation fields (or keep both in sync automatically with `korent dev`):

```bash
korent dev --ts frontend/src/lib/api.ts --valibot frontend/src/lib/schemas.ts
```

Use the generated Valibot schema directly in SvelteKit Remote Functions (`src/routes/users/data.remote.ts`):

```ts
import { form } from '$app/server';
import { PostUsersBodySchema } from '$lib/schemas';
import { createApiClient } from '$lib/api';

const api = createApiClient({ baseUrl: 'http://127.0.0.1:8080' });

export const createUser = form(PostUsersBodySchema, async (data) => {
  return await api.postUsers(data);
});
```

Or call the generated client directly in any SPA / SSR loader:

```ts
import { createApiClient, toFieldErrors } from '$lib/api';

// Works in SvelteKit SSR `load({ fetch })`, Next.js, React, Vue, and Svelte
const api = createApiClient({ baseUrl: '/api', fetch });

try {
  const user = await api.getMe();
} catch (err) {
  const fieldErrors = toFieldErrors(err); // maps 422 errors -> { email: "..." }
}
```

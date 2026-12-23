# Frontend Integration Guide (SvelteKit, Next.js, Vite SPAs)

Generate a TypeScript client and Valibot schemas from your Zig routes. This guide shows how to connect the generated code to a separate frontend.

## Generate the API client during development

Run the watcher from the backend project directory. Create `frontend/src/lib/` first, or adjust the output path to match your project.

```bash
korent dev --ts frontend/src/lib/api.ts
```

Or generate the TypeScript client once:

```bash
zig build run -- gen:ts frontend/src/lib/api.ts
```

## Use a same-origin development proxy

Proxy `/api` to Korent so the browser can make API requests through the frontend origin.

### Vite / SvelteKit (`vite.config.ts`)

```ts
import { defineConfig } from 'vite';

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

## Configure cross-origin requests with cookies

```zig
const app = korent.Korent(.{
    .debug = is_dev, // auto-sets cookie_secure = !debug
    .auth = korent.Auth(.{ .jwt_secret = secret }),
    .cors = korent.Cors(.{
        .allow_origins = &.{ "http://localhost:5173", "https://app.example.com" },
        .allow_credentials = true,
    }),
    .middleware = &.{
        korent.loadUser(User),
    },
    .csrf = korent.Csrf(.{}),
    .routes = korent.Routes(.{
        korent.Include("/api", korent.Routes(.{
            korent.Include("/auth", korent.Routes(.{
                korent.Post("/login", login),
                korent.Post("/refresh", refresh),
                korent.Post("/logout", logout),
            })),
            korent.Get("/me", me).returns(User),
        })),
        // Single-binary SPA hosting (optional): serves Vite `dist/` with index.html fallback
        korent.StaticSpa("./frontend/dist"),
    }),
});
```

## Handle login, refresh, and logout

The examples use `/api/auth/login`, `/api/auth/refresh`, and `/api/auth/logout`. The handlers assume `verifyCredentials` is your credential check and `LoginReq` is your validated login payload. If you use permission claims, reload them when refreshing or use the permission aware cookie helpers with a consistent policy.

For a same origin deployment, use a relative API URL. For different origins on the same site, use explicit CORS origins and `credentials: 'include'`. Different sites usually require HTTPS with `.cookie_same_site = .none` and `.cookie_secure = true` in the auth configuration. Browser restrictions on third party cookies can still affect that setup.

```zig
fn login(ctx: *korent.Context, body: korent.Body(LoginReq)) !void {
    const user = try verifyCredentials(ctx, body.unwrap());
    _ = try ctx.setAuthCookie(user.id_str, user.role);    // korent_session (1h)
    _ = try ctx.setRefreshCookie(user.id_str, user.role); // korent_refresh (7d)
    try ctx.ok(.{ .id = user.id_str, .role = user.role });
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
  baseUrl: window.location.origin, // Use the API origin when it is served separately.
  credentials: 'include',
  refreshPath: '/api/auth/refresh',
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

## Use generated schemas with SvelteKit remote functions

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

// Use the fetch supplied by the current SvelteKit load function.
const api = createApiClient({ baseUrl: '', fetch });

try {
  const user = await api.getMe();
} catch (err) {
  const fieldErrors = toFieldErrors(err); // maps validation errors to field messages
}
```

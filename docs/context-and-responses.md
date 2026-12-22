# Context, Responses, Errors & Flash (`src/core/context.zig`, `errors.zig`, `flash.zig`, `status.zig`)

Every handler accepting `ctx: *korent.Context` receives request-scoped access to the arena (`ctx.arena`), `ctx.io`, `ctx.db`, `ctx.storage`, `ctx.redis`, `ctx.cache`, `ctx.jobs`, `ctx.hub`, `ctx.templates`, `ctx.app`, and `ctx.events`.

## Response Helpers

- **JSON and errors** — use `ctx.ok(val)` (`200`), `ctx.created(val)` (`201`), `ctx.noContent()` (`204`), `ctx.badRequest(msg)`, `ctx.unauthorized(msg)`, `ctx.forbidden(msg)`, `ctx.notFound(msg)`, `ctx.conflict(msg)`, or `ctx.serverError(msg)`.
- **XML & Content Negotiation**: `ctx.xml("user", val)` (`200`), `ctx.xmlStatus(201, "user", val)`, `ctx.xmlRaw(body)`, `ctx.xmlRawStatus(code, body)`, `ctx.parseXml(T)`, and `ctx.negotiate("user", val)` (returns XML when `Accept` prefers `application/xml` or `text/xml`, otherwise JSON). For incoming XML requests, use `korent.XmlBody(T)` or `korent.Body(T)` (which automatically parses XML when `Content-Type` is `application/xml` or `text/xml`), with full comptime validation (`400`/`422`).
- **HTML** — use `ctx.html(body)`, `ctx.render("page.html", .{ ... })`, or `ctx.renderToString(...)`.
- **Redirects**: `ctx.redirect("/login")` (`302`), `ctx.redirectStatus(303, "/dashboard")`, `ctx.redirectBack("/fallback")`.
- **Files** — use `ctx.sendFile(path)` for a buffered response or `ctx.streamFile(path)` for a chunked response. Both infer the content type from the path.
- **Named route URLs**: `ctx.urlFor("users.show", .{ .id = user_id })`.
- **Public visibility**: `korent.wrapPublic(val)` automatically strips `pub const hidden` fields from JSON output.

## Cookies & Auth Cookies

```zig
try ctx.setCookie("theme", "dark", .{ .http_only = false, .max_age = 86400 * 30 });
const theme = ctx.cookie("theme");
try ctx.clearCookie("theme");
try ctx.clearCookieOpts("session", .{ .path = "/admin" });
```

## Error Negotiation (`korent.errors`) & Custom Handlers

Korent automatically negotiates JSON (`{"detail": "..."}`) vs HTML error pages based on the `Accept` header (and renders stack/debug info when `Config.debug == true`). Override globally via `Config.not_found_handler` and `Config.error_handler`.

## Signed Flash Messages (`korent.flash` / `FlashBag`)

Pass one-time messages, form validation errors, and old input across POST-Redirect-GET flows using an `HttpOnly` cookie. Korent signs the cookie when application authentication is configured.

```zig
try ctx.flash("success", "Profile updated!");
ctx.redirectSeeOther("/settings");

// In the validation failure branch:
try ctx.redirectBackWithErrors("/settings", errs, old_fields);

// On the redirected GET page:
const bag = ctx.takeFlash();
```

# Server-Side Sessions & CSRF (`src/core/session.zig`)

Set `Config.cache` before using `ctx.session()`. Use `korent.MemoryCache` for sessions local to one process or `korent.RedisCache` to share sessions across application instances.

## Usage in Handlers

```zig
// Call after authenticating the user.
fn startSession(ctx: *korent.Context, user_id: []const u8) !void {
    var sess = try ctx.session();
    try sess.regenerate(); // prevent session fixation on login
    sess.setUserId(user_id);
    try sess.save();
    ctx.redirectSeeOther("/dashboard");
}

fn dashboard(ctx: *korent.Context) !void {
    const sess = try ctx.session();
    const uid = sess.user_id orelse return ctx.redirect("/login");
    try ctx.render("dashboard.html", .{ .user_id = uid });
}

fn logout(ctx: *korent.Context) !void {
    var sess = try ctx.session();
    try sess.destroy();
    ctx.redirectSeeOther("/login");
}
```

## Form CSRF Protection with Kora Templates

Calling `ctx.session()` populates `ctx.csrf_token`. Render a hidden input with `{! csrf_field() !}` or read the token from `{csrf_token}`. In the POST handler, pass the submitted token to `verifyCsrf`.

```html
<form method="POST" action="/settings">
  {! csrf_field() !}
  <button type="submit">Save</button>
</form>
```

```zig
const sess = try ctx.session();
if (!sess.verifyCsrf(submitted_token)) return ctx.forbidden("Invalid CSRF token");
```

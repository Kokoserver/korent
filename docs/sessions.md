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
  <label>Display name <input name="display_name" required></label>
  <button type="submit">Save</button>
</form>
```

```zig
const SettingsForm = struct {
    _csrf: []const u8,
    display_name: []const u8,
};

fn saveSettings(ctx: *korent.Context, form: korent.Form(SettingsForm)) !void {
    const sess = try ctx.session();
    const user_id = sess.user_id orelse return ctx.unauthorized("Sign in first");
    const input = form.unwrap();
    if (!sess.verifyCsrf(input._csrf)) return ctx.forbidden("Invalid CSRF token");
    try updateDisplayName(ctx, user_id, input.display_name);
    ctx.redirectSeeOther("/settings");
}
```

Implement `updateDisplayName` in your account service. See [middleware and security](middleware-and-security.md#security-headers--csrf) for the separate Origin and Referer checks.

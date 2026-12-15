# Server-Side Sessions & CSRF (`src/core/session.zig`)

Korent provides cache-backed server-side sessions (`korent.Session`) backed by either `korent.MemoryCache` (single node / dev) or `korent.RedisCache` (multi-instance production).

## Usage in Handlers

```zig
fn login(ctx: *korent.Context) !void {
    var sess = try ctx.session();
    try sess.regenerate(); // prevent session fixation on login
    try sess.set("user_id", "usr_123");
    try sess.save();
    try ctx.redirect("/dashboard");
}

fn dashboard(ctx: *korent.Context) !void {
    var sess = try ctx.session();
    const uid = sess.get("user_id") orelse return ctx.redirect("/login");
    try ctx.render("dashboard.html", .{ .user_id = uid });
}

fn logout(ctx: *korent.Context) !void {
    var sess = try ctx.session();
    try sess.destroy();
    try ctx.redirect("/login");
}
```

## Form CSRF Protection with Kora Templates

Calling `ctx.session()` automatically populates `ctx.csrf_token`. Inside any Kora HTML form, emit the hidden input with `{! csrf_field() !}` (or read `{csrf_token()}`), and verify on `POST`:

```html
<form method="POST" action="/settings">
  {! csrf_field() !}
  <button type="submit">Save</button>
</form>
```

```zig
var sess = try ctx.session();
if (!sess.verifyCsrf(submitted_token)) return ctx.forbidden("Invalid CSRF token");
```

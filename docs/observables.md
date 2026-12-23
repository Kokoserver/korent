# Observables & Reactive Events (`src/core/observables.zig`)

Observables decouple event producers (route handlers, services, lifecycle hooks) from independent consumers (welcome emails, audit logs, role assignment, analytics, webhooks, cache invalidation).

Listeners run in the application process. Treat the event payload as scoped to the listener and copy any values you retain. Use a [queued job](jobs.md) when work needs its own retry policy or must survive an application restart.

## Route Emitters & Listeners

Attach `.emit("event_name")` (alias `.send("event_name")`) or `.emitMany(&.{ ... })` to any route to automatically broadcast events whenever the route succeeds (`res.status < 400`), passing the response body as `event.payload`.

```zig
const std = @import("std");
const korent = @import("korent");

const RegisterRes = struct { registered: bool, email: []const u8 };
const RegisterInput = struct { email: korent.validation.EmailField };

fn register(ctx: *korent.Context, body: korent.Body(RegisterInput)) !void {
    try ctx.created(RegisterRes{ .registered = true, .email = body.data.email.value });
}

fn sendWelcomeEmail(event: korent.Event) anyerror!void {
    const data = try event.json(RegisterRes);
    _ = data;
    std.log.info("Welcome email event received", .{});
}

fn auditUserEvent(event: korent.Event) anyerror!void {
    std.log.info("Observed {s}", .{event.name});
}

pub fn main(init: std.process.Init) !void {
    var app = korent.Korent(.{
        .routes = korent.Routes(.{
            korent.Post("/register", register).emit("user.registered"),
        }),
        .listeners = korent.Listeners(.{
            korent.Listen("user.registered", sendWelcomeEmail), // async background thread
            korent.ListenSync("user.*", auditUserEvent),        // inline sync + wildcard
        }),
    });
    defer app.deinit();
    try app.run(init);
}
```

## Manual Emits & Wildcards

- `try ctx.emit("order.paid", raw_payload)` or `try ctx.emitJson("order.paid", .{ .id = id })` inside handlers.
- `try app.emit("cron.done", "")` or `try app.emitJson("cron.done", .{ .count = 5 })` inside lifecycle hooks or background services.
- **Wildcard patterns**: `"*"` matches every event; `"prefix.*"` matches `"prefix.created"`, `"prefix.deleted"`, etc.
- **Error isolation**: A failing listener logs its error without crashing the HTTP request or blocking sibling listeners.
- **Testing**: Call `bus.waitAll()` to wait deterministically for all async listeners to complete.

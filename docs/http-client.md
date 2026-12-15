# Outbound HTTP Client (`src/core/http_client.zig`)

Make outbound HTTP/HTTPS calls to third-party APIs (Stripe, GitHub, Resend, Slack) using `ctx.http()` inside handlers (arena-backed) or standalone `korent.http.Client`.

## Inside Route Handlers (`ctx.http()`)

```zig
const ApiRes = struct { id: []const u8, status: []const u8 };

fn createCharge(ctx: *korent.Context) !ApiRes {
    var client = ctx.http()
        .withBaseUrl("https://api.example.com/v1")
        .withBearer("sk_live_...");

    const res = try client.postJson("/charges", .{ .amount = 2000, .currency = "usd" });
    if (!res.isOk()) return error.UpstreamFailed;
    return try res.json(ApiRes, ctx.arena);
}
```

## Standalone Usage & Options

```zig
var client = korent.http.Client.init(io, allocator);
defer client.deinit();

const res = try client.get("https://httpbin.org/get", .{
    .query = &.{ .{ "page", "1" } },
    .headers = &.{ .{ "X-Custom", "value" } },
});
defer res.deinit();
```

Supports `.withBaseUrl(...)`, `.withBearer(...)`, `.withHeaders(...)`, `.query`, `.form`, `.basic_auth`, `postJson`, `putJson`, `patchJson`, `delete`, `res.isOk()`, `res.json(T, arena)`, and `res.jsonManaged(T, allocator)`.

# Outbound HTTP Client (`src/core/http_client.zig`)

Make outbound HTTP/HTTPS calls to third-party APIs (Stripe, GitHub, Resend, Slack) using `ctx.http()` inside handlers (arena-backed) or standalone `korent.http.Client`.

## Inside Route Handlers (`ctx.http()`)

```zig
const ApiRes = struct { id: []const u8, status: []const u8 };

fn createCharge(ctx: *korent.Context, api_token: []const u8) !ApiRes {
    const client = ctx.http()
        .withBaseUrl("https://api.example.com/v1")
        .withBearer(api_token);

    const res = try client.postJson("/charges", .{ .amount = 2000, .currency = "usd" }, .{});
    if (!res.isOk()) return error.UpstreamFailed;
    return try res.json(ApiRes, ctx.arena);
}
```

## Standalone Usage & Options

```zig
const client = korent.http.Client.init(io, allocator);
var res = try client.get("https://httpbin.org/get", .{
    .query = &.{.{ .name = "page", .value = "1" }},
    .headers = &.{.{ .name = "X-Custom", .value = "value" }},
});
defer res.deinit();
```

Use `res.json(T, ctx.arena)` for request-scoped JSON parsing. With a general-purpose allocator, use `res.jsonManaged(T, allocator)` and release the parsed value before releasing the response. To reuse connections outside a request handler, initialize a `korent.http.Pool`, pass it to `Client.initPooled(&pool, allocator)`, and deinitialize the pool after its users finish.

# Testing (`src/testing/client.zig`)

Test routes, middleware, validation, JWT auth, SQLite models, and Observables in-memory with zero network sockets using `korent.TestClient`.

## Testing Routes & Middleware

```zig
const std = @import("std");
const korent = @import("korent");

test "POST /register emits observable and returns 201" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    var bus = korent.EventBus.init(io, alloc, listeners);
    defer bus.deinit();

    var client = korent.TestClient.init(alloc, .{
        .io = io,
        .events = &bus,
    });

    const res = try client.request(routes, .POST, "/register", .{
        .body = "{\"email\":\"ada@korent.dev\"}",
        .headers = &.{.{ "content-type", "application/json" }},
    });
    defer res.deinit(alloc);

    bus.waitAll(); // wait for async observable listeners
    try std.testing.expectEqual(@as(u16, 201), res.status);
}
```

## Testing Database Code with In-Memory SQLite

```zig
const db = try korent.db.connect(std.testing.io, std.testing.allocator, korent.Sqlite(":memory:"));
defer db.deinit();
```

Run all tests with `zig build test`.

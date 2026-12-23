# Testing

Use `korent.TestClient` to exercise HTTP routes in memory. Call `request` to match through a route tree or `call` to invoke a single route directly.

## Test a route group

```zig
const std = @import("std");
const korent = @import("korent");

fn getItem(ctx: *korent.Context, id: u64) !void {
    try ctx.ok(.{ .id = id });
}

test "GET /api/items/42 returns the item ID" {
    const allocator = std.testing.allocator;
    const routes = korent.Routes(.{
        korent.Include("/api", korent.Routes(.{
            korent.Get("/items/:id", getItem),
        })),
    });

    var client = korent.TestClient.init(allocator, .{ .io = std.testing.io });
    const res = try client.request(routes, .GET, "/api/items/42", .{});
    defer res.deinit(allocator);

    try std.testing.expectEqual(@as(u16, 200), res.status);
    const parsed = try std.json.parseFromSlice(struct { id: u64 }, allocator, res.body, .{});
    defer parsed.deinit();
    try std.testing.expectEqual(@as(u64, 42), parsed.value.id);

    const invalid = try client.request(routes, .GET, "/api/items/nope", .{});
    defer invalid.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 400), invalid.status);
}
```

`request` returns an owned response. Release it with `res.deinit(allocator)`. For `call`, free the returned `res.body` with the same allocator.

## Test database code with in-memory SQLite

```zig
const db = try korent.db.connect(std.testing.io, std.testing.allocator, korent.Sqlite(":memory:"));
defer db.deinit();
```

Run `zig build test` in projects that define a `test` step, including the Korent framework repository.

Use a running server to check real connections, proxy headers, and dependencies such as PostgreSQL and Redis. See the [live integration jobs](../.github/workflows/ci.yml).

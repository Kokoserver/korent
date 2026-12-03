const std = @import("std");
const korent = @import("korent");

test "MemoryCacheStore supports set, get, overwrite, del, TTL expiry, and max_entries eviction" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var store = korent.MemoryCacheStore.init(io, allocator, 2);
    defer store.deinit();

    // 1. Basic set/get & overwrite
    try store.setAt("k1", "v1", 60, 1000);
    const got1 = (try store.getAt(allocator, "k1", 1010)).?;
    defer allocator.free(got1);
    try std.testing.expectEqualStrings("v1", got1);

    try store.setAt("k1", "v1-updated", 60, 1010);
    const got2 = (try store.getAt(allocator, "k1", 1020)).?;
    defer allocator.free(got2);
    try std.testing.expectEqualStrings("v1-updated", got2);

    // 2. TTL expiry evicts lazily
    try std.testing.expect((try store.getAt(allocator, "k1", 1070)) == null);
    try std.testing.expectEqual(@as(usize, 0), store.len());

    // 3. max_entries bound (2) never exceeds capacity
    try store.setAt("a", "1", 60, 2000);
    try store.setAt("b", "2", 60, 2000);
    try store.setAt("c", "3", 60, 2000);
    try std.testing.expectEqual(@as(usize, 2), store.len());

    // 4. del removes key
    store.del("c");
    try std.testing.expect((try store.getAt(allocator, "c", 2001)) == null);
}

test "Cache.getOrSet loads once on miss and serves typed JSON from cache on hit" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    var store = korent.MemoryCacheStore.init(std.testing.io, std.testing.allocator, 64);
    defer store.deinit();
    const cache = korent.Cache{ .memory = &store };

    const Stats = struct {
        users: u32,
        label: []const u8,
    };

    const LoaderCtx = struct {
        calls: usize = 0,
        fn load(self: *@This()) !Stats {
            self.calls += 1;
            return .{ .users = 42, .label = "active" };
        }
    };

    var lctx = LoaderCtx{};

    // First call: cache miss -> runs loader
    const s1 = try cache.getOrSet(Stats, alloc, "dashboard:stats", 30, &lctx, LoaderCtx.load);
    try std.testing.expectEqual(@as(u32, 42), s1.users);
    try std.testing.expectEqualStrings("active", s1.label);
    try std.testing.expectEqual(@as(usize, 1), lctx.calls);

    // Second call: cache hit -> loader is NOT called again
    const s2 = try cache.getOrSet(Stats, alloc, "dashboard:stats", 30, &lctx, LoaderCtx.load);
    try std.testing.expectEqual(@as(u32, 42), s2.users);
    try std.testing.expectEqualStrings("active", s2.label);
    try std.testing.expectEqual(@as(usize, 1), lctx.calls);

    // Delete invalidates cache -> loader runs again
    try cache.del(alloc, "dashboard:stats");
    _ = try cache.getOrSet(Stats, alloc, "dashboard:stats", 30, &lctx, LoaderCtx.load);
    try std.testing.expectEqual(@as(usize, 2), lctx.calls);
}

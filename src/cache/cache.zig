//! Unified caching layer (`Cache`) supporting both a thread-safe bounded
//! in-memory TTL cache (`MemoryCache`) and Redis (`redis.Client`) behind one API.
//! Includes typed JSON helpers (`getJson`, `setJson`, `getOrSet`).
//!
//! Contributor notes:
//! - **Concurrency**: `MemoryCache` guards its hash map with `std.Io.Mutex`. All values
//!   returned by `get` are duplicated into `out_allocator` (typically `ctx.arena`) so
//!   callers never hold references into cache-owned memory after the lock is released.
//! - **Expiration & Bounding**: Expiry is checked lazily on `get` using monotonic clock
//!   seconds (`std.Io.Clock.awake`). When `entries.count() >= max_entries`, `setAt` first
//!   sweeps up to 32 expired entries before evicting a single live entry, keeping memory
//!   strictly bounded without O(N) full-table scans on every write.
//! - **In-place updates**: Overwriting an existing key with a value of the same byte length
//!   copies directly into the existing buffer with zero heap allocations.

const std = @import("std");
const redis = @import("../jobs/redis.zig");

/// Thread-safe, bounded in-memory key-value cache with per-entry TTL expiration.
pub const MemoryCache = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    max_entries: usize,
    mutex: std.Io.Mutex = .init,
    entries: std.StringHashMapUnmanaged(Entry) = .empty,

    const Entry = struct {
        value: []u8,
        expires_at: i64, // monotonic seconds; 0 = no expiry
    };

    pub fn init(io: std.Io, allocator: std.mem.Allocator, max_entries: usize) MemoryCache {
        return .{
            .io = io,
            .allocator = allocator,
            .max_entries = if (max_entries == 0) 1024 else max_entries,
        };
    }

    pub fn deinit(self: *MemoryCache) void {
        self.clear();
        self.entries.deinit(self.allocator);
    }

    pub fn clear(self: *MemoryCache) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        var it = self.entries.iterator();
        while (it.next()) |kv| {
            self.allocator.free(kv.key_ptr.*);
            self.allocator.free(kv.value_ptr.value);
        }
        self.entries.clearRetainingCapacity();
    }

    pub fn len(self: *MemoryCache) usize {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.entries.count();
    }

    pub fn get(self: *MemoryCache, out_allocator: std.mem.Allocator, key: []const u8) !?[]u8 {
        const now = std.Io.Clock.awake.now(self.io).toSeconds();
        return self.getAt(out_allocator, key, now);
    }

    /// Reads `key` using an explicit monotonic timestamp `now_sec` (useful for deterministic tests).
    /// Lazily removes expired entries and duplicates hits into `out_allocator`.
    pub fn getAt(self: *MemoryCache, out_allocator: std.mem.Allocator, key: []const u8, now_sec: i64) !?[]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const entry = self.entries.getPtr(key) orelse return null;
        if (entry.expires_at > 0 and entry.expires_at <= now_sec) {
            if (self.entries.fetchRemove(key)) |removed| {
                self.allocator.free(removed.key);
                self.allocator.free(removed.value.value);
            }
            return null;
        }
        return try out_allocator.dupe(u8, entry.value);
    }

    pub fn set(self: *MemoryCache, key: []const u8, value: []const u8, ttl_seconds: u64) !void {
        const now = std.Io.Clock.awake.now(self.io).toSeconds();
        return self.setAt(key, value, ttl_seconds, now);
    }

    /// Inserts or updates `key` with `value` and TTL in seconds (`0` = no expiry).
    pub fn setAt(self: *MemoryCache, key: []const u8, value: []const u8, ttl_seconds: u64, now_sec: i64) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const expires_at: i64 = if (ttl_seconds == 0) 0 else now_sec + @as(i64, @intCast(ttl_seconds));

        if (self.entries.getPtr(key)) |existing| {
            // Fast path: reuse existing allocation in-place when lengths match.
            if (existing.value.len == value.len) {
                @memcpy(existing.value, value);
                existing.expires_at = expires_at;
                return;
            }
            const new_val = try self.allocator.dupe(u8, value);
            self.allocator.free(existing.value);
            existing.* = .{ .value = new_val, .expires_at = expires_at };
            return;
        }

        // Enforce max_entries bound: first sweep expired entries, then evict one if still full.
        if (self.entries.count() >= self.max_entries) {
            self.sweepExpiredLocked(now_sec);
            if (self.entries.count() >= self.max_entries) {
                var it = self.entries.iterator();
                if (it.next()) |victim| {
                    const vkey = victim.key_ptr.*;
                    if (self.entries.fetchRemove(vkey)) |removed| {
                        self.allocator.free(removed.key);
                        self.allocator.free(removed.value.value);
                    }
                }
            }
        }

        const key_copy = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(key_copy);
        const val_copy = try self.allocator.dupe(u8, value);
        errdefer self.allocator.free(val_copy);

        try self.entries.put(self.allocator, key_copy, .{
            .value = val_copy,
            .expires_at = expires_at,
        });
    }

    pub fn del(self: *MemoryCache, key: []const u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        if (self.entries.fetchRemove(key)) |removed| {
            self.allocator.free(removed.key);
            self.allocator.free(removed.value.value);
        }
    }

    fn sweepExpiredLocked(self: *MemoryCache, now_sec: i64) void {
        var to_remove: [32][]const u8 = undefined;
        var count: usize = 0;

        var it = self.entries.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.expires_at > 0 and kv.value_ptr.expires_at <= now_sec) {
                to_remove[count] = kv.key_ptr.*;
                count += 1;
                if (count == to_remove.len) break;
            }
        }
        for (to_remove[0..count]) |k| {
            if (self.entries.fetchRemove(k)) |removed| {
                self.allocator.free(removed.key);
                self.allocator.free(removed.value.value);
            }
        }
    }
};

/// Unified `Cache` handle backed by either in-memory TTL storage or Redis.
pub const Cache = union(enum) {
    memory: *MemoryCache,
    redis: *redis.Client,

    /// Reads a raw cached string value into `allocator`. Returns `null` on miss or expiry.
    pub fn get(self: Cache, allocator: std.mem.Allocator, key: []const u8) !?[]u8 {
        return switch (self) {
            .memory => |m| m.get(allocator, key),
            .redis => |r| r.get(allocator, key),
        };
    }

    /// Stores a raw string value with a TTL in seconds (`0` = no expiry on memory, 1s minimum on Redis).
    pub fn set(self: Cache, allocator: std.mem.Allocator, key: []const u8, value: []const u8, ttl_seconds: u64) !void {
        switch (self) {
            .memory => |m| try m.set(key, value, ttl_seconds),
            .redis => |r| {
                if (ttl_seconds == 0) {
                    try r.set(allocator, key, value);
                } else {
                    try r.setEx(allocator, key, ttl_seconds, value);
                }
            },
        }
    }

    /// Removes a key from the cache.
    pub fn del(self: Cache, allocator: std.mem.Allocator, key: []const u8) !void {
        switch (self) {
            .memory => |m| m.del(key),
            .redis => |r| try r.del(allocator, key),
        }
    }

    /// Reads and JSON-deserializes a cached value of type `T` (ideal with `ctx.arena`).
    pub fn getJson(self: Cache, comptime T: type, allocator: std.mem.Allocator, key: []const u8) !?T {
        const raw = (try self.get(allocator, key)) orelse return null;
        return std.json.parseFromSliceLeaky(T, allocator, raw, .{
            .ignore_unknown_fields = true,
        }) catch return null;
    }

    /// JSON-serializes `value` and stores it with `ttl_seconds`.
    pub fn setJson(self: Cache, allocator: std.mem.Allocator, key: []const u8, value: anytype, ttl_seconds: u64) !void {
        const json = try std.json.Stringify.valueAlloc(allocator, value, .{});
        defer allocator.free(json);
        try self.set(allocator, key, json, ttl_seconds);
    }

    /// Cache-aside helper: returns cached `T` on hit, or calls `loader(loader_ctx)`, caches it, and returns it.
    pub fn getOrSet(
        self: Cache,
        comptime T: type,
        allocator: std.mem.Allocator,
        key: []const u8,
        ttl_seconds: u64,
        loader_ctx: anytype,
        comptime loader: anytype,
    ) !T {
        if (try self.getJson(T, allocator, key)) |cached| {
            return cached;
        }
        const fresh: T = try loader(loader_ctx);
        try self.setJson(allocator, key, fresh, ttl_seconds);
        return fresh;
    }
};

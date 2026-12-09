//! Unified caching layer (`Cache`) supporting both a thread-safe bounded
//! in-memory TTL cache (`MemoryCache`) and Redis (`redis.Client`) behind one API.
//! Includes typed JSON helpers (`getJson`, `setJson`, `getOrSet`).
//!
//! Zig 0.16.0 learning references:
//! - Reader/writer locks (`std.Io.RwLock`): concurrent shared readers, exclusive writers
//! - Tagged unions (`union(enum)`): https://ziglang.org/documentation/0.16.0/#Tagged-union
//! - Monotonic clock (`std.Io.Clock.awake`): immune to NTP wall-clock jumps
//! - `errdefer` cleanup: https://ziglang.org/documentation/0.16.0/#errdefer
//!
//! Assumptions & invariants:
//! - **Concurrency**: `MemoryCache` guards its hash map with `std.Io.RwLock` so concurrent
//!   cache reads (`get` / `getAt`) run in parallel without blocking each other. Values are
//!   duplicated into `out_allocator` (typically `ctx.arena`) before releasing the lock so
//!   callers never hold pointers into cache-owned memory.
//! - **Lock-upgrade TOCTOU safety**: When `getAt` sees an expired entry under a shared lock,
//!   it releases the shared lock, acquires the exclusive lock, and re-checks both key presence
//!   and expiration before deleting (in case a concurrent writer refreshed the key).
//! - **Expiration & Bounding**: Expiry uses monotonic seconds (`std.Io.Clock.awake`). When
//!   `entries.count() >= max_entries`, `setAt` sweeps up to 32 expired entries before evicting
//!   one entry, keeping memory strictly bounded without O(N) full scans on every write.
//! - **In-place buffer reuse**: Overwriting an existing key with `value.len <= existing.buf.len`
//!   reuses the existing backing buffer in place with zero heap allocations.

const std = @import("std");
const redis = @import("../jobs/redis.zig");

/// Thread-safe, bounded in-memory key-value cache with per-entry TTL expiration.
pub const MemoryCache = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    max_entries: usize,
    rwlock: std.Io.RwLock = .init,
    entries: std.StringHashMapUnmanaged(Entry) = .empty,

    const Entry = struct {
        buf: []u8,
        len: usize,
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
        self.rwlock.lockUncancelable(self.io);
        defer self.rwlock.unlock(self.io);

        var it = self.entries.iterator();
        while (it.next()) |kv| {
            self.allocator.free(kv.key_ptr.*);
            self.allocator.free(kv.value_ptr.buf);
        }
        self.entries.clearRetainingCapacity();
    }

    pub fn len(self: *MemoryCache) usize {
        self.rwlock.lockSharedUncancelable(self.io);
        defer self.rwlock.unlockShared(self.io);
        return self.entries.count();
    }

    pub fn get(self: *MemoryCache, out_allocator: std.mem.Allocator, key: []const u8) !?[]u8 {
        const now = std.Io.Clock.awake.now(self.io).toSeconds();
        return self.getAt(out_allocator, key, now);
    }

    /// Reads `key` using an explicit monotonic timestamp `now_sec` (useful for deterministic tests).
    /// Uses a shared read lock on hits and upgrades safely to an exclusive lock only to evict expired entries.
    pub fn getAt(self: *MemoryCache, out_allocator: std.mem.Allocator, key: []const u8, now_sec: i64) !?[]u8 {
        self.rwlock.lockSharedUncancelable(self.io);
        var shared_locked = true;
        defer if (shared_locked) self.rwlock.unlockShared(self.io);

        const entry = self.entries.getPtr(key) orelse return null;
        if (entry.expires_at > 0 and entry.expires_at <= now_sec) {
            // Upgrade from shared read lock to exclusive write lock, then re-check to prevent TOCTOU races.
            shared_locked = false;
            self.rwlock.unlockShared(self.io);

            self.rwlock.lockUncancelable(self.io);
            defer self.rwlock.unlock(self.io);

            const recheck = self.entries.getPtr(key) orelse return null;
            if (recheck.expires_at > 0 and recheck.expires_at <= now_sec) {
                if (self.entries.fetchRemove(key)) |removed| {
                    self.allocator.free(removed.key);
                    self.allocator.free(removed.value.buf);
                }
                return null;
            }
            return try out_allocator.dupe(u8, recheck.buf[0..recheck.len]);
        }
        return try out_allocator.dupe(u8, entry.buf[0..entry.len]);
    }

    pub fn set(self: *MemoryCache, key: []const u8, value: []const u8, ttl_seconds: u64) !void {
        const now = std.Io.Clock.awake.now(self.io).toSeconds();
        return self.setAt(key, value, ttl_seconds, now);
    }

    /// Inserts or updates `key` with `value` and TTL in seconds (`0` = no expiry).
    pub fn setAt(self: *MemoryCache, key: []const u8, value: []const u8, ttl_seconds: u64, now_sec: i64) !void {
        self.rwlock.lockUncancelable(self.io);
        defer self.rwlock.unlock(self.io);

        const clamped_ttl: i64 = @intCast(@min(ttl_seconds, @as(u64, std.math.maxInt(i64))));
        const expires_at: i64 = if (ttl_seconds == 0) 0 else now_sec +| clamped_ttl;

        if (self.entries.getPtr(key)) |existing| {
            // Fast path: reuse existing capacity in-place whenever the new value fits.
            if (value.len <= existing.buf.len) {
                @memcpy(existing.buf[0..value.len], value);
                existing.len = value.len;
                existing.expires_at = expires_at;
                return;
            }
            const new_buf = try self.allocator.dupe(u8, value);
            self.allocator.free(existing.buf);
            existing.* = .{ .buf = new_buf, .len = value.len, .expires_at = expires_at };
            return;
        }

        // Enforce max_entries bound: first sweep expired entries, then evict one if still full.
        if (self.entries.count() >= self.max_entries) {
            self.sweepExpiredLocked(now_sec);
            if (self.entries.count() >= self.max_entries) {
                var it = self.entries.iterator();
                if (it.next()) |victim| {
                    const vkey = victim.key_ptr.*;
                    const vbuf = victim.value_ptr.buf;
                    self.entries.removeByPtr(victim.key_ptr);
                    self.allocator.free(vkey);
                    self.allocator.free(vbuf);
                }
            }
        }

        const key_copy = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(key_copy);
        const val_copy = try self.allocator.dupe(u8, value);
        errdefer self.allocator.free(val_copy);

        try self.entries.put(self.allocator, key_copy, .{
            .buf = val_copy,
            .len = value.len,
            .expires_at = expires_at,
        });
    }

    pub fn del(self: *MemoryCache, key: []const u8) void {
        self.rwlock.lockUncancelable(self.io);
        defer self.rwlock.unlock(self.io);

        if (self.entries.fetchRemove(key)) |removed| {
            self.allocator.free(removed.key);
            self.allocator.free(removed.value.buf);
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
                self.allocator.free(removed.value.buf);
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

    /// Stores a raw string value with a TTL in seconds (`0` = no expiry on memory, no EX on Redis).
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
    /// Assumption: `allocator` should be an arena because `parseFromSliceLeaky` is used.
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

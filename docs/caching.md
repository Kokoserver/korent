# Caching (`src/cache/cache.zig`)

Korent provides a unified `korent.Cache` interface backed by either an in-process bounded TTL `MemoryCache` or Redis (`RedisCache` / `RedisCacheWith`).

## Configuration

```zig
// In-memory bounded TTL cache (zero external dependencies)
.cache = korent.MemoryCache(.{ .max_entries = 4096 }),

// Or reuse Config.redis
.cache = korent.RedisCache(),

// Or open a dedicated Redis instance / logical DB for cache
.cache = korent.RedisCacheWith(.{ .url = "redis://127.0.0.1:6379/1" }),
```

## Usage (`get`, `set`, `delete`, `getOrSet`)

```zig
const cache = ctx.cache orelse return error.CacheNotConfigured;

try cache.set("homepage:stats", "{\"users\":42}", 60); // 60s TTL
if (try cache.get(ctx.arena, "homepage:stats")) |cached| {
    return ctx.ok(cached);
}
try cache.delete("homepage:stats");

// Typed read-through helper:
const stats = try cache.getOrSet(Stats, ctx.arena, "stats:v1", 120, ctx, fetchStats);
```

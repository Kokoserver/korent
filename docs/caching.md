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

## Read, write, and evict cache entries

```zig
const cache = ctx.cache orelse return error.CacheNotConfigured;

try cache.set(ctx.arena, "homepage:status", "online", 60);
const cached = try cache.get(ctx.arena, "homepage:status");
try cache.del(ctx.arena, "homepage:status");

// Typed read-through helper:
const stats = try cache.getOrSet(Stats, ctx.arena, "stats:v1", 120, ctx, fetchStats);
```

`get` returns `null` on a cache miss. For structured data, use `setJson` and `getJson`, or pass a loader to `getOrSet`. The loader runs only on a cache miss.

# Utilities, Dates, Strings, Logger & Metrics

## Dates (`korent.date` / `korent.DateTime`, `src/core/date.zig`)
- `DateTime.now(io)`, `DateTime.parseIso8601("2026-12-15T10:30:00Z")`, `DateTime.parseDate("2026-12-15")`.
- Arithmetic: `.addSeconds(n)`, `.addMinutes(n)`, `.addHours(n)`, `.addDays(n)`, `.diffSeconds(other)`, `.isBefore(other)`, `.isAfter(other)`.
- Formatting: `.formatIso8601Buf(&buf)`, `korent.date.diffForHumans(alloc, ts, now)`, and native JSON serialization.

## Strings & Helpers (`korent.str`, `korent.utils`, `src/core/str.zig`, `utils.zig`)
- `korent.str`: `eql`, `eqlIgnoreCase`, `isEmpty`, `isBlank`, `startsWith`, `endsWith`, `contains`, `containsIgnoreCase`, `trim`, `stripPrefix`, `stripSuffix`, `before`, `after`, `lower`, `upper`, `capitalize`, `replace`, `join`, `split`, `repeat`.
- `korent.utils`: `slugify`, `truncate`, `maskEmail`, `randomHex(io, alloc, n)`, `randomToken(io, alloc, n)`, `isSafeRedirectUrl(target)`.

## Types (`korent.Uuid`, `korent.Dict`, `src/types/`)
- `korent.Uuid`: RFC 4122 v4 (`Uuid.v4(io)`), zero-alloc `Uuid.parse(str)`, `toString(&buf)`, native JSON + OpenAPI `format: uuid`.
- `korent.Dict`: Dynamic JSON object builder (`var d = ctx.dict(); try d.set("ok", true);`).

## Structured JSON Logging (`korent.logger`, `src/core/logger.zig`)
Wire `pub const std_options: std.Options = .{ .logFn = korent.jsonLogFn };` in `main.zig` for production JSON logs (`{"ts":...,"level":"info","scope":"default","msg":"..."}`).

## Prometheus Metrics (`korent.Metrics`, `src/core/metrics.zig`)
Enable lock-free Prometheus exposition at `/metrics`:

```zig
.metrics_path = "/metrics",
```

Tracks total requests, in-flight requests, response counts by status class, and cumulative request duration in milliseconds.

See [example Prometheus output](https://kokoserver.github.io/korent/docs/deployment#observability). Date parsing returns an error for invalid input. Helpers such as `truncate(alloc, input, len)` return an allocated string, so use the request arena or free the result with the allocator you passed.

# Background Jobs, Retries & Cron Schedules (`src/jobs/`)

Korent includes a Redis-backed job queue (`JobQueue`), multi-queue `Workers`, exponential-backoff retries with Dead-Letter Queues (DLQ), delayed jobs, and pure-Zig 5-field UTC cron schedules (`korent.Schedule` & `korent.CronExpr`).

---

## Configuring Workers & Enqueuing Jobs

```zig
fn sendEmail(allocator: std.mem.Allocator, queue: []const u8, payload: []const u8) !void {
    _ = allocator;
    std.log.info("[{s}] payload={s}", .{ queue, payload });
}

var app = korent.Korent(.{
    .redis = korent.Redis(.{ .url = env.get("REDIS_URL", "redis://127.0.0.1:6379/0") }),
    .workers = korent.Workers(.{
        korent.Worker("emails", sendEmail).withRetry(.{
            .max_retries = 5,
            .base_delay_secs = 10,
            .max_delay_secs = 600,
            .dead_letter_suffix = ":dead",
        }),
    }),
});
```

Run the worker process alongside your API binary:

```bash
zig build run -- worker
```

### Enqueuing, Delayed Jobs & DLQ Replay

```zig
const jobs = ctx.jobs orelse return error.JobsNotConfigured;

// Immediate enqueue (serializes struct as JSON)
try jobs.enqueue(ctx.arena, "emails", .{ .to = "ada@example.com" });

// Delayed enqueue (seconds from now, or explicit Unix timestamp)
try jobs.enqueueIn(ctx.arena, "emails", .{ .to = "ada@example.com" }, 300);
try jobs.enqueueAt(ctx.arena, "emails", .{ .to = "ada@example.com" }, run_at_unix_secs);

// Dead-Letter Queue inspection & replay
const failed_count = try jobs.deadLetterCount(ctx.arena, "emails");
const replayed = try jobs.replayDeadLetters(ctx.arena, "emails", 50);
```

---

## Cron Schedules (`korent.Schedule` & `korent.Schedules`)

Declare recurring jobs directly on `Config.schedules`. Each handler receives a fresh per-run `std.mem.Allocator` arena that resets automatically after every tick.

```zig
fn cleanupSessions(allocator: std.mem.Allocator) !void {
    _ = allocator;
    std.log.info("Cleaning up expired sessions...", .{});
}

fn sendDailyDigest(allocator: std.mem.Allocator) !void {
    _ = allocator;
    std.log.info("Sending 08:00 UTC daily digest...", .{});
}

var app = korent.Korent(.{
    // Optional: schedules work WITH Redis workers or STANDALONE without Redis!
    .schedules = korent.Schedules(.{
        korent.Schedule("cleanup_sessions", "*/15 * * * *", cleanupSessions),
        korent.Schedule("daily_digest", "0 8 * * *", sendDailyDigest),
        korent.Schedule("weekday_report", "0 9 * * 1-5", sendDailyDigest),
    }),
});
```

Start the scheduler using the same `worker` subcommand:

```bash
zig build run -- worker
```

### How the Scheduler Runs

- **With or without Redis**: When `.workers` are configured, schedules run inside the same `worker` loop alongside queue polling (`runWorkersWithSchedules`). When `.workers` is empty, Korent automatically runs `runSchedulesOnly` with **no Redis required**.
- **Fail-fast validation**: Every cron expression is parsed at worker startup via `CronExpr.parse`. Invalid expressions immediately return an error (`InvalidCronFieldCount`, `InvalidCronField`, `InvalidCronRange`, or `InvalidCronStep`).
- **Once-per-minute UTC deduplication**: Schedules are evaluated against UTC time (`DateTime.fromTimestamp`) and fire at most once per matching UTC minute.
- **Fault isolation & memory hygiene**: Each tick runs in a reusable `ArenaAllocator` (retaining up to 64 KiB). If a handler returns an error, Korent logs it and keeps running all other schedules.

### 5-Field UTC Cron Syntax

A cron expression has five fields and runs in UTC. When you restrict both day fields, Korent requires both to match. For example, `0 9 1 * 1` runs at 09:00 when the first of the month is also a Monday.

```text
┌───────────── minute (0 - 59)
│ ┌─────────── hour (0 - 23, UTC)
│ │ ┌───────── day of month (1 - 31)
│ │ │ ┌─────── month (1 - 12)
│ │ │ │ ┌───── day of week (0 - 7; both 0 and 7 = Sunday)
│ │ │ │ │
* * * * *
```

Supported field operators:

| Syntax | Meaning | Example |
| :--- | :--- | :--- |
| `*` | Every value in range | `* * * * *` (every minute) |
| `*/N` | Every `N` units | `*/15 * * * *` (every 15 minutes) |
| `V` | Exact value | `0 3 * * *` (daily at 03:00 UTC) |
| `A-B` | Inclusive range | `0 9 * * 1-5` (09:00 UTC Mon to Fri) |
| `A-B/N` | Stepped range | `0-30/5 * * * *` (minutes 0, 5, 10, 15, 20, 25, 30) |
| `A,B,C` | Comma-separated list | `0,15,30,45 8-18 * * 1-5` |

Common schedule recipes:

| Expression | Schedule (UTC) |
| :--- | :--- |
| `*/5 * * * *` | Every 5 minutes |
| `*/15 * * * *` | Every 15 minutes |
| `0 * * * *` | Top of every hour |
| `0 3 * * *` | Every day at 03:00 UTC |
| `0 9 * * 1-5` | Weekdays (Mon to Fri) at 09:00 UTC |
| `30 9 * * 1` | Every Monday at 09:30 UTC |
| `0 0 1 * *` | 1st of every month at 00:00 UTC |

### Programmatic `korent.CronExpr` API & Testing

Use `korent.CronExpr` directly to validate user-supplied schedules, check whether a timestamp matches, or compute the next run time (searches up to 4 years ahead, including leap years):

```zig
const cron = try korent.CronExpr.parse("30 9 * * 1");

const now = korent.DateTime.now(io);
if (cron.matches(now)) {
    // Current UTC minute matches
}

if (cron.nextRunAfter(now.toTimestamp())) |next_unix| {
    const next_dt = korent.DateTime.fromTimestamp(next_unix);
    std.log.info("Next run: {d}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2} UTC", .{
        next_dt.year, next_dt.month, next_dt.day, next_dt.hour, next_dt.minute,
    });
}
```

In unit tests, you can invoke `korent.jobs.tickSchedules(...)` with an explicit Unix timestamp to test scheduled handlers deterministically without sleeping.

### Production Scaling Tip

Run schedules in one dedicated worker process. Each process tracks the UTC minute it last ran in memory. A restart resets that tracking, and Korent does not replay missed minutes. Make scheduled handlers safe to run again.

Redis removes a job from the queue when a worker takes it. Handler errors can trigger retries. A worker crash before it records a retry can lose the job.

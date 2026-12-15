# Background Jobs, Retries & Cron Schedules (`src/jobs/`)

Korent includes a Redis-backed job queue (`JobQueue`), multi-queue `Workers`, exponential-backoff retries with Dead-Letter Queues (DLQ), delayed jobs, and 5-field UTC cron schedules.

## Configuring Workers & Schedules

```zig
.redis = korent.Redis(.{ .url = env.get("REDIS_URL", "redis://127.0.0.1:6379/0") }),
.workers = korent.Workers(.{
    korent.Worker("emails", sendEmail).withRetry(.{
        .max_retries = 5,
        .base_delay_secs = 10,
        .max_delay_secs = 600,
    }),
}),
.schedules = korent.Schedules(.{
    korent.Schedule("cleanup_sessions", "0 3 * * *", cleanupSessions),
}),
```

Run the worker process alongside your API binary:

```bash
zig build run -- worker
```

## Enqueuing, Delayed Jobs & DLQ Replay

```zig
const jobs = ctx.jobs orelse return error.JobsNotConfigured;

// Immediate enqueue
try jobs.enqueue("emails", "{\"to\":\"ada@example.com\"}");

// Delayed enqueue (seconds from now, or explicit Unix timestamp)
try jobs.enqueueIn("emails", payload, 300);
try jobs.enqueueAt("emails", payload, run_at_unix_secs);

// Dead-Letter Queue inspection & replay
const failed_count = try jobs.deadLetterCount("emails");
const replayed = try jobs.replayDeadLetters(ctx.arena, "emails", 50);
```

//! Redis-backed background job queue (`JobQueue`) with exponential-backoff retries,
//! dead-letter queues (DLQ), delayed jobs (`enqueueIn`/`enqueueAt`), and 5-field UTC
//! cron scheduled jobs (`CronExpr` / `ScheduledJob`).
//!
//! Zig 0.17.0 learning references:
//! - `std.heap.ArenaAllocator.reset` (`.retain_with_limit`):
//!   https://ziglang.org/documentation/0.17.0/std/#std.heap.ArenaAllocator
//! - `std.Io.Clock.real`: https://ziglang.org/documentation/0.17.0/std/#std.Io.Clock
//!
//! Assumptions & invariants:
//! - `runWorker` / `runWorkers` / `runWorkersWithSchedules` reset `job_arena` between
//!   iterations while retaining up to 64 KiB across jobs; handlers must never persist
//!   pointers to `alloc`.
//! - Delayed/retried jobs live in the Redis sorted set `<queue>:delayed` scored by Unix
//!   epoch seconds and are promoted atomically via `ZREM` before `LPUSH` so multiple
//!   concurrent workers never duplicate a promoted job.
//! - Exhausted jobs are pushed to `<queue><dead_letter_suffix>` (default `<queue>:dead`)
//!   with failure metadata (`attempt`, `max_retries`, `last_error`, `failed_at`) and can
//!   be inspected or replayed via `deadLetterCount` / `deadLetterItems` / `replayDeadLetters`.
//! - Plain JSON payloads enqueued by older/external producers are processed seamlessly
//!   with `attempt = 0`.

const std = @import("std");
const redis = @import("redis.zig");
const config = @import("../core/config.zig");
const date = @import("../core/date.zig");
const WorkerFn = config.WorkerFn;
const WorkerConfig = config.WorkerConfig;
const RetryPolicy = config.RetryPolicy;
const ScheduledJob = config.ScheduledJob;

/// Computes exponential backoff delay in seconds for 1-based retry `attempt`
/// (`base_delay_secs * 2^(attempt - 1)`), safely clamped to `max_delay_secs`.
pub fn computeBackoffSecs(policy: RetryPolicy, attempt: u32) u64 {
    if (policy.base_delay_secs == 0 or policy.max_delay_secs == 0) return 0;
    const shift: u6 = @intCast(@min(if (attempt > 0) attempt - 1 else 0, 62));
    const factor: u64 = @as(u64, 1) << shift;
    const raw = std.math.mul(u64, policy.base_delay_secs, factor) catch policy.max_delay_secs;
    return @min(raw, policy.max_delay_secs);
}

/// Wire envelope used for delayed, retried, and dead-lettered jobs.
pub const JobEnvelope = struct {
    __korent_job: u8 = 1,
    payload: []const u8,
    attempt: u32 = 0,
    max_retries: u32 = 0,
    last_error: ?[]const u8 = null,
    failed_at: ?i64 = null,
};

/// Result of unwrapping a raw Redis queue entry (either a `JobEnvelope` or a plain JSON payload).
pub const DecodedJob = struct {
    payload: []const u8,
    attempt: u32,
    max_retries: u32,
    last_error: ?[]const u8,
};

/// Serializes a `JobEnvelope` into a JSON string owned by `allocator`.
pub fn encodeEnvelope(allocator: std.mem.Allocator, env: JobEnvelope) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, env, .{});
}

/// Unwraps a raw queue entry. If it is a Korent `JobEnvelope` (`"__korent_job":1`),
/// returns its inner `payload` and retry metadata; otherwise returns the raw payload with `attempt = 0`.
pub fn decodeEnvelope(allocator: std.mem.Allocator, raw: []const u8) DecodedJob {
    if (std.mem.indexOf(u8, raw, "\"__korent_job\"") == null) {
        return .{ .payload = raw, .attempt = 0, .max_retries = 0, .last_error = null };
    }
    const parsed = std.json.parseFromSliceLeaky(JobEnvelope, allocator, raw, .{
        .ignore_unknown_fields = true,
    }) catch {
        return .{ .payload = raw, .attempt = 0, .max_retries = 0, .last_error = null };
    };
    if (parsed.__korent_job != 1) {
        return .{ .payload = raw, .attempt = 0, .max_retries = 0, .last_error = null };
    }
    return .{
        .payload = parsed.payload,
        .attempt = parsed.attempt,
        .max_retries = parsed.max_retries,
        .last_error = parsed.last_error,
    };
}

/// Outcome returned by `JobQueue.handleFailure` describing what happened to a failed job.
pub const FailureDisposition = union(enum) {
    /// Scheduled for retry at Unix timestamp `retry_at` (`attempt` is the next 1-based attempt number).
    retried: struct { attempt: u32, retry_at: i64, delay_secs: u64 },
    /// Moved to the dead-letter queue after exhausting `max_retries`.
    dead_lettered: struct { attempts: u32 },
    /// Dropped because `max_retries` was exhausted and `dead_letter_suffix == null`.
    dropped: struct { attempts: u32 },
};

/// Compact 5-field UTC cron expression (`minute hour day-of-month month day-of-week`).
///
/// Supports `*`, `*/step`, exact numbers (`5`), ranges (`1-5`), stepped ranges (`0-30/5`),
/// and comma-separated lists (`0,15,30,45`). Day-of-week accepts `0..6` (`0` = Sunday) and `7` (= Sunday).
///
/// Example:
/// ```zig
/// const cron = try korent.CronExpr.parse("*/15 * * * *");
/// if (cron.matches(korent.DateTime.now(io))) { ... }
/// ```
pub const CronExpr = struct {
    minutes: u64, // bits 0..59
    hours: u32, // bits 0..23
    days_of_month: u32, // bits 1..31
    months: u16, // bits 1..12
    days_of_week: u8, // bits 0..6 (0 = Sunday)

    pub const ParseError = error{
        InvalidCronFieldCount,
        InvalidCronField,
        InvalidCronRange,
        InvalidCronStep,
    };

    /// Parses a 5-field cron expression (`min hour dom month dow`).
    pub fn parse(expr: []const u8) ParseError!CronExpr {
        var it = std.mem.tokenizeAny(u8, expr, " \t");
        const f_min = it.next() orelse return error.InvalidCronFieldCount;
        const f_hour = it.next() orelse return error.InvalidCronFieldCount;
        const f_dom = it.next() orelse return error.InvalidCronFieldCount;
        const f_month = it.next() orelse return error.InvalidCronFieldCount;
        const f_dow = it.next() orelse return error.InvalidCronFieldCount;
        if (it.next() != null) return error.InvalidCronFieldCount;

        const min_mask = try parseField(u64, f_min, 0, 59, false);
        const hour_mask = try parseField(u32, f_hour, 0, 23, false);
        const dom_mask = try parseField(u32, f_dom, 1, 31, false);
        const month_mask = try parseField(u16, f_month, 1, 12, false);
        const dow_mask = try parseField(u8, f_dow, 0, 7, true);

        return .{
            .minutes = min_mask,
            .hours = hour_mask,
            .days_of_month = dom_mask,
            .months = month_mask,
            .days_of_week = dow_mask,
        };
    }

    /// Returns `true` when `dt` (UTC) satisfies all 5 fields of this cron expression.
    pub fn matches(self: CronExpr, dt: date.DateTime) bool {
        const min_bit = (@as(u64, 1) << @as(u6, @intCast(dt.minute)));
        if ((self.minutes & min_bit) == 0) return false;

        const hour_bit = (@as(u32, 1) << @as(u5, @intCast(dt.hour)));
        if ((self.hours & hour_bit) == 0) return false;

        const dom_bit = (@as(u32, 1) << @as(u5, @intCast(dt.day)));
        if ((self.days_of_month & dom_bit) == 0) return false;

        const month_bit = (@as(u16, 1) << @as(u4, @intCast(dt.month)));
        if ((self.months & month_bit) == 0) return false;

        const dow: u3 = @backingInt(dt.weekday());
        const dow_bit = (@as(u8, 1) << dow);
        if ((self.days_of_week & dow_bit) == 0) return false;

        return true;
    }

    /// Finds the next UTC Unix timestamp strictly after `after_unix_secs` (aligned to `:00` seconds)
    /// matching this cron expression, searching up to 4 years ahead (covers leap years).
    pub fn nextRunAfter(self: CronExpr, after_unix_secs: i64) ?i64 {
        const start_min = @divFloor(after_unix_secs, 60) + 1;
        const max_minutes: i64 = 4 * 366 * 24 * 60;
        var m: i64 = 0;
        while (m < max_minutes) : (m += 1) {
            const ts = (start_min + m) * 60;
            if (self.matches(date.DateTime.fromTimestamp(ts))) return ts;
        }
        return null;
    }

    fn parseField(
        comptime MaskT: type,
        field: []const u8,
        comptime min_val: u8,
        comptime max_val: u8,
        comptime normalize_dow_7: bool,
    ) ParseError!MaskT {
        if (field.len == 0) return error.InvalidCronField;
        var mask: MaskT = 0;
        var parts = std.mem.splitScalar(u8, field, ',');
        while (parts.next()) |part| {
            if (part.len == 0) return error.InvalidCronField;

            const slash = std.mem.indexOfScalar(u8, part, '/');
            const range_str = if (slash) |idx| part[0..idx] else part;
            const step: u8 = if (slash) |idx| blk: {
                const s_str = part[idx + 1 ..];
                const parsed = std.fmt.parseInt(u8, s_str, 10) catch return error.InvalidCronStep;
                if (parsed == 0) return error.InvalidCronStep;
                break :blk parsed;
            } else 1;

            var start: u8 = min_val;
            var end: u8 = if (normalize_dow_7) 6 else max_val;

            if (std.mem.eql(u8, range_str, "*")) {
                // full range
            } else if (std.mem.indexOfScalar(u8, range_str, '-')) |dash| {
                start = std.fmt.parseInt(u8, range_str[0..dash], 10) catch return error.InvalidCronRange;
                end = std.fmt.parseInt(u8, range_str[dash + 1 ..], 10) catch return error.InvalidCronRange;
                if (start < min_val or end > max_val or start > end) return error.InvalidCronRange;
            } else {
                const exact = std.fmt.parseInt(u8, range_str, 10) catch return error.InvalidCronField;
                if (exact < min_val or exact > max_val) return error.InvalidCronField;
                start = exact;
                end = if (slash != null) (if (normalize_dow_7) 6 else max_val) else exact;
            }

            var v: u16 = start;
            while (v <= end) : (v += step) {
                const bit_idx: u8 = if (normalize_dow_7 and v == 7) 0 else @intCast(v);
                mask |= (@as(MaskT, 1) << @intCast(bit_idx));
            }
        }
        return mask;
    }
};

fn formatDelayedKey(buf: []u8, queue: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{s}:delayed", .{queue});
}

fn formatDeadLetterKey(buf: []u8, queue: []const u8, suffix: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{s}{s}", .{ queue, suffix });
}

fn nowUnixSecs(io: std.Io) i64 {
    return @intCast(@divFloor(std.Io.Clock.real.now(io).nanoseconds, std.time.ns_per_s));
}

/// Redis-backed background job queue with retries, exponential backoff, delayed jobs,
/// dead-letter queues, and scheduled/cron job execution.
pub const JobQueue = struct {
    client: *redis.Client,

    /// Serializes `payload` as JSON and pushes it immediately onto `queue`.
    pub fn enqueue(self: JobQueue, allocator: std.mem.Allocator, queue: []const u8, payload: anytype) !void {
        const json = try std.json.Stringify.valueAlloc(allocator, payload, .{});
        defer allocator.free(json);
        try self.client.lpush(allocator, queue, json);
    }

    /// Serializes `payload` as JSON and schedules it to run after `delay_secs` seconds.
    pub fn enqueueIn(self: JobQueue, allocator: std.mem.Allocator, queue: []const u8, payload: anytype, delay_secs: u64) !void {
        const run_at = nowUnixSecs(self.client.io) + @as(i64, @intCast(delay_secs));
        try self.enqueueAt(allocator, queue, payload, run_at);
    }

    /// Serializes `payload` as JSON and schedules it to run at Unix timestamp `run_at_unix_secs`.
    pub fn enqueueAt(self: JobQueue, allocator: std.mem.Allocator, queue: []const u8, payload: anytype, run_at_unix_secs: i64) !void {
        const json = try std.json.Stringify.valueAlloc(allocator, payload, .{});
        defer allocator.free(json);
        const env = try encodeEnvelope(allocator, .{ .payload = json, .attempt = 0 });
        defer allocator.free(env);

        var key_buf: [256]u8 = undefined;
        const delayed_key = try formatDelayedKey(&key_buf, queue);
        try self.client.zadd(allocator, delayed_key, run_at_unix_secs, env);
    }

    /// Moves up to 64 due jobs from `<queue>:delayed` (score <= `now_secs`) onto `queue`.
    /// Uses `ZREM` as an atomic claim so concurrent workers never double-promote a job.
    pub fn promoteDueJobs(self: JobQueue, allocator: std.mem.Allocator, queue: []const u8, now_secs: i64) !usize {
        var key_buf: [256]u8 = undefined;
        const delayed_key = try formatDelayedKey(&key_buf, queue);

        const due = try self.client.zrangeByScore(allocator, delayed_key, 0, now_secs, 64);
        defer {
            for (due) |item| allocator.free(item);
            allocator.free(due);
        }

        var promoted: usize = 0;
        for (due) |item| {
            const removed = try self.client.zrem(allocator, delayed_key, item);
            if (removed > 0) {
                try self.client.lpush(allocator, queue, item);
                promoted += 1;
            }
        }
        return promoted;
    }

    /// Applies `policy` to a failed job: either schedules a retry in `<queue>:delayed` with
    /// exponential backoff, or moves it to `<queue><dead_letter_suffix>` once retries are exhausted.
    pub fn handleFailure(
        self: JobQueue,
        allocator: std.mem.Allocator,
        queue: []const u8,
        raw_payload: []const u8,
        err_name: []const u8,
        policy: RetryPolicy,
        now_secs: i64,
    ) !FailureDisposition {
        var scratch_buf: [1024]u8 = undefined;
        var scratch_sfa = std.heap.BufferFirstAllocator.init(&scratch_buf, allocator);
        var scratch_arena = std.heap.ArenaAllocator.init(scratch_sfa.allocator());
        defer scratch_arena.deinit();
        const scratch = scratch_arena.allocator();

        const decoded = decodeEnvelope(scratch, raw_payload);
        const next_attempt = decoded.attempt + 1;

        if (decoded.attempt < policy.max_retries) {
            const delay = computeBackoffSecs(policy, next_attempt);
            const retry_at = now_secs + @as(i64, @intCast(delay));
            const env = try encodeEnvelope(scratch, .{
                .payload = decoded.payload,
                .attempt = next_attempt,
                .max_retries = policy.max_retries,
                .last_error = err_name,
                .failed_at = now_secs,
            });

            var key_buf: [256]u8 = undefined;
            const delayed_key = try formatDelayedKey(&key_buf, queue);
            try self.client.zadd(scratch, delayed_key, retry_at, env);
            return .{ .retried = .{ .attempt = next_attempt, .retry_at = retry_at, .delay_secs = delay } };
        }

        if (policy.dead_letter_suffix) |suffix| {
            const env = try encodeEnvelope(scratch, .{
                .payload = decoded.payload,
                .attempt = next_attempt,
                .max_retries = policy.max_retries,
                .last_error = err_name,
                .failed_at = now_secs,
            });

            var key_buf: [256]u8 = undefined;
            const dlq_key = try formatDeadLetterKey(&key_buf, queue, suffix);
            try self.client.lpush(scratch, dlq_key, env);
            return .{ .dead_lettered = .{ .attempts = next_attempt } };
        }

        return .{ .dropped = .{ .attempts = next_attempt } };
    }

    /// Returns the number of jobs currently in the dead-letter queue for `queue`.
    pub fn deadLetterCount(self: JobQueue, allocator: std.mem.Allocator, queue: []const u8) !i64 {
        return self.deadLetterCountWithSuffix(allocator, queue, ":dead");
    }

    /// Returns the number of jobs in `<queue><suffix>`.
    pub fn deadLetterCountWithSuffix(self: JobQueue, allocator: std.mem.Allocator, queue: []const u8, suffix: []const u8) !i64 {
        var key_buf: [256]u8 = undefined;
        const dlq_key = try formatDeadLetterKey(&key_buf, queue, suffix);
        return self.client.llen(allocator, dlq_key);
    }

    /// Reads raw dead-letter entries in `[start, stop]` from `<queue>:dead`.
    pub fn deadLetterItems(self: JobQueue, allocator: std.mem.Allocator, queue: []const u8, start: i64, stop: i64) ![][]u8 {
        var key_buf: [256]u8 = undefined;
        const dlq_key = try formatDeadLetterKey(&key_buf, queue, ":dead");
        return self.client.lrange(allocator, dlq_key, start, stop);
    }

    /// Replays up to `max_count` jobs from `<queue>:dead` back onto `queue` with `attempt` reset to `0`.
    pub fn replayDeadLetters(self: JobQueue, allocator: std.mem.Allocator, queue: []const u8, max_count: usize) !usize {
        var key_buf: [256]u8 = undefined;
        const dlq_key = try formatDeadLetterKey(&key_buf, queue, ":dead");

        var replayed: usize = 0;
        while (replayed < max_count) {
            const raw = (try self.client.rpop(allocator, dlq_key)) orelse break;
            defer allocator.free(raw);
            var arena = std.heap.ArenaAllocator.init(allocator);
            defer arena.deinit();
            const decoded = decodeEnvelope(arena.allocator(), raw);
            try self.client.lpush(allocator, queue, decoded.payload);
            replayed += 1;
        }
        return replayed;
    }

    /// Runs a single-queue worker with default `RetryPolicy` (3 retries + `:dead` DLQ).
    pub fn runWorker(self: JobQueue, gpa: std.mem.Allocator, queue: []const u8, handler: WorkerFn) !void {
        const single = [_]WorkerConfig{.{ .queue = queue, .handler = handler }};
        try self.runWorkersWithSchedules(gpa, &single, &.{});
    }

    /// Runs multiple queue workers with per-worker retry/DLQ policies and delayed-job promotion.
    pub fn runWorkers(self: JobQueue, gpa: std.mem.Allocator, workers: []const WorkerConfig) !void {
        try self.runWorkersWithSchedules(gpa, workers, &.{});
    }

    /// Runs queue workers alongside recurring cron `schedules` in a single worker process.
    pub fn runWorkersWithSchedules(
        self: JobQueue,
        gpa: std.mem.Allocator,
        workers: []const WorkerConfig,
        schedules: []const ScheduledJob,
    ) !void {
        if (workers.len == 0) return error.NoWorkersConfigured;
        for (workers, 0..) |worker, i| {
            if (worker.queue.len == 0) return error.EmptyWorkerQueue;
            for (workers[0..i]) |earlier| {
                if (std.mem.eql(u8, earlier.queue, worker.queue)) return error.DuplicateWorkerQueue;
            }
        }

        const parsed_crons = try gpa.alloc(CronExpr, schedules.len);
        defer gpa.free(parsed_crons);
        const last_fired_min = try gpa.alloc(i64, schedules.len);
        defer gpa.free(last_fired_min);
        for (schedules, 0..) |sched, i| {
            parsed_crons[i] = try CronExpr.parse(sched.cron);
            last_fired_min[i] = -1;
            std.debug.print("Korent schedule '{s}' registered ({s})\n", .{ sched.name, sched.cron });
        }

        var stack_queues: [16][]const u8 = undefined;
        const heap_queues = if (workers.len > stack_queues.len) try gpa.alloc([]const u8, workers.len) else null;
        defer if (heap_queues) |q| gpa.free(q);
        const queues = if (heap_queues) |q| q else stack_queues[0..workers.len];

        for (workers) |worker| {
            std.debug.print("Korent worker listening on queue '{s}' (max_retries={d})...\n", .{
                worker.queue,
                worker.retry.max_retries,
            });
        }

        var job_arena = std.heap.ArenaAllocator.init(gpa);
        defer job_arena.deinit();

        var queue_offset: usize = 0;
        while (true) {
            defer _ = job_arena.reset(.{ .retain_with_limit = 64 * 1024 });
            const alloc = job_arena.allocator();
            const now_secs = nowUnixSecs(self.client.io);

            // 1. Promote any due delayed / retried jobs across all worker queues.
            for (workers) |worker| {
                _ = self.promoteDueJobs(alloc, worker.queue, now_secs) catch |err| {
                    std.log.err("Delayed job promotion error on '{s}': {}", .{ worker.queue, err });
                };
            }

            // 2. Fire any due recurring cron schedules (at most once per UTC minute).
            tickSchedules(alloc, schedules, parsed_crons, last_fired_min, now_secs);

            // 3. Round-robin queue order and block up to 1s so delayed/scheduled jobs stay timely.
            for (0..workers.len) |i| {
                queues[i] = workers[(queue_offset + i) % workers.len].queue;
            }
            queue_offset = (queue_offset + 1) % workers.len;

            const popped = (self.client.brpopQueuesTimeout(alloc, queues, 1) catch |err| {
                std.log.err("Worker Redis error: {}", .{err});
                self.client.io.sleep(.fromSeconds(2), .awake) catch {};
                continue;
            }) orelse continue;

            const worker = for (workers) |w| {
                if (std.mem.eql(u8, w.queue, popped.queue)) break w;
            } else return error.WorkerQueueNotConfigured;

            const decoded = decodeEnvelope(alloc, popped.payload);
            worker.handler(alloc, popped.queue, decoded.payload) catch |err| {
                const err_name = @errorName(err);
                const disp = self.handleFailure(
                    alloc,
                    popped.queue,
                    popped.payload,
                    err_name,
                    worker.retry,
                    nowUnixSecs(self.client.io),
                ) catch |retry_err| {
                    std.log.err("Job failed on '{s}' ({s}); failed to record retry/DLQ: {}", .{
                        popped.queue,
                        err_name,
                        retry_err,
                    });
                    continue;
                };
                switch (disp) {
                    .retried => |r| std.log.warn("Job failed on '{s}' ({s}); retry {d}/{d} scheduled in {d}s", .{
                        popped.queue,
                        err_name,
                        r.attempt,
                        worker.retry.max_retries,
                        r.delay_secs,
                    }),
                    .dead_lettered => |d| std.log.err("Job exhausted retries on '{s}' after {d} attempts ({s}); moved to DLQ", .{
                        popped.queue,
                        d.attempts,
                        err_name,
                    }),
                    .dropped => |d| std.log.err("Job exhausted retries on '{s}' after {d} attempts ({s}); dropped", .{
                        popped.queue,
                        d.attempts,
                        err_name,
                    }),
                }
            };
        }
    }
};

/// Runs recurring `schedules` without requiring Redis when no queue workers are configured.
pub fn runSchedulesOnly(io: std.Io, gpa: std.mem.Allocator, schedules: []const ScheduledJob) !void {
    if (schedules.len == 0) return error.NoSchedulesConfigured;

    const parsed_crons = try gpa.alloc(CronExpr, schedules.len);
    defer gpa.free(parsed_crons);
    const last_fired_min = try gpa.alloc(i64, schedules.len);
    defer gpa.free(last_fired_min);
    for (schedules, 0..) |sched, i| {
        parsed_crons[i] = try CronExpr.parse(sched.cron);
        last_fired_min[i] = -1;
        std.debug.print("Korent schedule '{s}' registered ({s})\n", .{ sched.name, sched.cron });
    }

    var job_arena = std.heap.ArenaAllocator.init(gpa);
    defer job_arena.deinit();

    while (true) {
        defer _ = job_arena.reset(.{ .retain_with_limit = 64 * 1024 });
        tickSchedules(job_arena.allocator(), schedules, parsed_crons, last_fired_min, nowUnixSecs(io));
        io.sleep(.fromSeconds(1), .awake) catch {};
    }
}

/// Evaluates `schedules` at `now_secs` and executes any matching schedule not yet fired this UTC minute.
pub fn tickSchedules(
    alloc: std.mem.Allocator,
    schedules: []const ScheduledJob,
    parsed_crons: []const CronExpr,
    last_fired_min: []i64,
    now_secs: i64,
) void {
    if (schedules.len == 0) return;
    const current_min = @divFloor(now_secs, 60);
    const dt = date.DateTime.fromTimestamp(now_secs);
    for (schedules, parsed_crons, 0..) |sched, cron, i| {
        if (last_fired_min[i] == current_min) continue;
        if (cron.matches(dt)) {
            last_fired_min[i] = current_min;
            sched.handler(alloc) catch |err| {
                std.log.err("Scheduled job '{s}' failed: {}", .{ sched.name, err });
            };
        }
    }
}

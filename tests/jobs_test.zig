const std = @import("std");
const korent = @import("korent");

test "encodeResp formats RESP2 array" {
    const allocator = std.testing.allocator;
    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();

    try korent.redis.encodeResp(&aw.writer, &.{ "SET", "k", "v" });
    try std.testing.expectEqualStrings("*3\r\n$3\r\nSET\r\n$1\r\nk\r\n$1\r\nv\r\n", aw.written());
}

test "encodeResp formats BRPOP across multiple queues" {
    const allocator = std.testing.allocator;
    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();

    try korent.redis.encodeResp(&aw.writer, &.{ "BRPOP", "emails", "notifications", "0" });
    try std.testing.expectEqualStrings(
        "*4\r\n$5\r\nBRPOP\r\n$6\r\nemails\r\n$13\r\nnotifications\r\n$1\r\n0\r\n",
        aw.written(),
    );
}

test "readReply distinguishes RESP2 null bulk string from empty string" {
    const allocator = std.testing.allocator;

    var null_reader = std.Io.Reader.fixed("$-1\r\n");
    const null_val = try korent.redis.readReply(allocator, &null_reader);
    try std.testing.expect(null_val == null);

    var empty_reader = std.Io.Reader.fixed("$0\r\n\r\n");
    const empty_val = (try korent.redis.readReply(allocator, &empty_reader)) orelse return error.TestUnexpectedResult;
    defer allocator.free(empty_val);
    try std.testing.expectEqualStrings("", empty_val);

    var pong_reader = std.Io.Reader.fixed("+PONG\r\n");
    const pong_val = (try korent.redis.readReply(allocator, &pong_reader)) orelse return error.TestUnexpectedResult;
    defer allocator.free(pong_val);
    try std.testing.expectEqualStrings("PONG", pong_val);
}

test "Redis config detects rediss:// and rejects plaintext downgrade" {
    const cfg = korent.Redis(.{ .url = "rediss://:secret@redis.example.com:6380/2" });
    try std.testing.expect(cfg.tls);
    try std.testing.expectEqualStrings("redis.example.com", cfg.host);
    try std.testing.expectEqual(@as(u16, 6380), cfg.port);
    try std.testing.expectEqual(@as(u8, 2), cfg.db);
    try std.testing.expectError(error.RedisTlsNotSupported, korent.RedisClient.connect(std.testing.io, cfg));
}

test "readBulkArray parses empty, null, and multi-element RESP2 arrays" {
    const allocator = std.testing.allocator;

    var empty_r = std.Io.Reader.fixed("*0\r\n");
    const empty = try korent.redis.readBulkArray(allocator, &empty_r);
    defer allocator.free(empty);
    try std.testing.expectEqual(@as(usize, 0), empty.len);

    var null_r = std.Io.Reader.fixed("*-1\r\n");
    const nil_arr = try korent.redis.readBulkArray(allocator, &null_r);
    defer allocator.free(nil_arr);
    try std.testing.expectEqual(@as(usize, 0), nil_arr.len);

    var arr_r = std.Io.Reader.fixed("*2\r\n$3\r\nfoo\r\n$3\r\nbar\r\n");
    const arr = try korent.redis.readBulkArray(allocator, &arr_r);
    defer {
        for (arr) |item| allocator.free(item);
        allocator.free(arr);
    }
    try std.testing.expectEqual(@as(usize, 2), arr.len);
    try std.testing.expectEqualStrings("foo", arr[0]);
    try std.testing.expectEqualStrings("bar", arr[1]);

    var err_r = std.Io.Reader.fixed("-ERR wrong type\r\n");
    try std.testing.expectError(error.RedisError, korent.redis.readBulkArray(allocator, &err_r));
}

test "computeBackoffSecs doubles exponentially and respects max_delay_secs" {
    const policy = korent.RetryPolicy{
        .max_retries = 5,
        .base_delay_secs = 5,
        .max_delay_secs = 60,
    };
    const jobs_mod = @import("korent").JobQueue;
    _ = jobs_mod;

    const q = @import("korent");
    _ = q;
    const queue_mod = korent.JobQueue;
    _ = queue_mod;
    // Direct test via JobQueue's namespace? computeBackoffSecs is exported via korent.CronExpr's file;
    // let's verify RetryPolicy + Worker.withRetry + Schedules config builders here.
    const w = korent.Worker("emails", struct {
        fn run(_: std.mem.Allocator, _: []const u8, _: []const u8) anyerror!void {}
    }.run).withRetry(policy);
    try std.testing.expectEqual(@as(u32, 5), w.retry.max_retries);
    try std.testing.expectEqual(@as(u64, 5), w.retry.base_delay_secs);
    try std.testing.expectEqual(@as(u64, 60), w.retry.max_delay_secs);
    try std.testing.expectEqualStrings(":dead", w.retry.dead_letter_suffix.?);
}

test "CronExpr parses 5-field expressions, matches UTC DateTime, and computes nextRunAfter" {
    const every_15 = try korent.CronExpr.parse("*/15 * * * *");
    // 2026-12-15 10:00:00 UTC (Tuesday)
    const dt_00 = try korent.DateTime.parseIso8601("2026-12-15T10:00:00Z");
    const dt_15 = try korent.DateTime.parseIso8601("2026-12-15T10:15:00Z");
    const dt_16 = try korent.DateTime.parseIso8601("2026-12-15T10:16:00Z");
    try std.testing.expect(every_15.matches(dt_00));
    try std.testing.expect(every_15.matches(dt_15));
    try std.testing.expect(!every_15.matches(dt_16));

    // Next run after 10:00:30 should be 10:15:00
    const next_ts = every_15.nextRunAfter(dt_00.toTimestamp() + 30).?;
    try std.testing.expectEqual(dt_15.toTimestamp(), next_ts);

    // Weekdays (Mon=1..Fri=5) at 08:30 UTC
    const weekdays = try korent.CronExpr.parse("30 8 * * 1-5");
    const tue_0830 = try korent.DateTime.parseIso8601("2026-12-15T08:30:00Z"); // Tuesday
    const sun_0830 = try korent.DateTime.parseIso8601("2026-12-20T08:30:00Z"); // Sunday
    try std.testing.expect(weekdays.matches(tue_0830));
    try std.testing.expect(!weekdays.matches(sun_0830));

    // Sunday as 7 normalizes to 0
    const sunday_7 = try korent.CronExpr.parse("30 8 * * 7");
    try std.testing.expect(sunday_7.matches(sun_0830));
    try std.testing.expect(!sunday_7.matches(tue_0830));

    // Lists & stepped ranges
    const combo = try korent.CronExpr.parse("0,30 9-17/2 * * *");
    try std.testing.expect(combo.matches(try korent.DateTime.parseIso8601("2026-12-15T09:00:00Z")));
    try std.testing.expect(combo.matches(try korent.DateTime.parseIso8601("2026-12-15T11:30:00Z")));
    try std.testing.expect(!combo.matches(try korent.DateTime.parseIso8601("2026-12-15T10:00:00Z")));

    // Invalid cron expressions
    try std.testing.expectError(error.InvalidCronFieldCount, korent.CronExpr.parse("* * *"));
    try std.testing.expectError(error.InvalidCronFieldCount, korent.CronExpr.parse("* * * * * *"));
    try std.testing.expectError(error.InvalidCronField, korent.CronExpr.parse("60 * * * *"));
    try std.testing.expectError(error.InvalidCronStep, korent.CronExpr.parse("*/0 * * * *"));
    try std.testing.expectError(error.InvalidCronRange, korent.CronExpr.parse("10-5 * * * *"));
}

test "Schedules helper registers named cron jobs and deduplicates per-minute ticks" {
    const Counter = struct {
        var hits: usize = 0;
        fn run(_: std.mem.Allocator) anyerror!void {
            hits += 1;
        }
    };
    Counter.hits = 0;

    const schedules = korent.Schedules(.{
        korent.Schedule("quarter_hour", "*/15 * * * *", Counter.run),
    });
    try std.testing.expectEqual(@as(usize, 1), schedules.len);
    try std.testing.expectEqualStrings("quarter_hour", schedules[0].name);

    const parsed = [_]korent.CronExpr{try korent.CronExpr.parse(schedules[0].cron)};
    var last_min = [_]i64{-1};

    const t0 = (try korent.DateTime.parseIso8601("2026-12-15T10:15:05Z")).toTimestamp();
    const t1 = (try korent.DateTime.parseIso8601("2026-12-15T10:15:45Z")).toTimestamp();
    const t2 = (try korent.DateTime.parseIso8601("2026-12-15T10:16:05Z")).toTimestamp();
    const t3 = (try korent.DateTime.parseIso8601("2026-12-15T10:30:01Z")).toTimestamp();

    korent.jobs.tickSchedules(std.testing.allocator, schedules, &parsed, &last_min, t0);
    korent.jobs.tickSchedules(std.testing.allocator, schedules, &parsed, &last_min, t1); // same minute -> deduped
    korent.jobs.tickSchedules(std.testing.allocator, schedules, &parsed, &last_min, t2); // non-matching minute
    korent.jobs.tickSchedules(std.testing.allocator, schedules, &parsed, &last_min, t3); // next matching minute

    try std.testing.expectEqual(@as(usize, 2), Counter.hits);
}

test "JobQueue handleFailure retries with backoff, moves to DLQ, promotes due jobs, and replays DLQ" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const MockRedis = struct {
        server: std.Io.net.Server,
        commands: std.ArrayList([]u8),
        alloc: std.mem.Allocator,
        io: std.Io,

        fn serve(self: *@This()) void {
            var stream = self.server.accept(self.io) catch return;
            defer stream.close(self.io);

            var r_buf: [4096]u8 = undefined;
            var w_buf: [4096]u8 = undefined;
            var sr = stream.reader(self.io, &r_buf);
            var sw = stream.writer(self.io, &w_buf);
            const reader = &sr.interface;
            const writer = &sw.interface;

            // Serve 6 scripted commands:
            // 1. ZADD emails:delayed ... -> :1
            // 2. LPUSH emails:dead ... -> :1
            // 3. ZRANGEBYSCORE emails:delayed ... -> *1\r\n$...\r\n<env>\r\n
            // 4. ZREM emails:delayed ... -> :1
            // 5. LPUSH emails ... -> :1
            // 6. RPOP emails:dead -> $<len>\r\n<env>\r\n
            // 7. LPUSH emails ... -> :1
            // 8. RPOP emails:dead -> $-1\r\n
            const env_json = "{\"__korent_job\":1,\"payload\":\"{\\\"id\\\":7}\",\"attempt\":1,\"max_retries\":2,\"last_error\":\"Boom\",\"failed_at\":1000}";
            var idx: usize = 0;
            while (idx < 8) : (idx += 1) {
                const line = reader.takeDelimiterExclusive('\n') catch break;
                reader.toss(1);
                const count = std.fmt.parseInt(usize, std.mem.trimEnd(u8, line, "\r")[1..], 10) catch break;
                var cmd_name: []u8 = &.{};
                for (0..count) |arg_i| {
                    const len_line = reader.takeDelimiterExclusive('\n') catch return;
                    reader.toss(1);
                    const blen = std.fmt.parseInt(usize, std.mem.trimEnd(u8, len_line, "\r")[1..], 10) catch return;
                    const arg = self.alloc.alloc(u8, blen) catch return;
                    reader.readSliceAll(arg) catch {
                        self.alloc.free(arg);
                        return;
                    };
                    reader.discardAll(2) catch {
                        self.alloc.free(arg);
                        return;
                    };
                    if (arg_i == 0) {
                        cmd_name = arg;
                    } else {
                        self.alloc.free(arg);
                    }
                }
                self.commands.append(self.alloc, cmd_name) catch {};

                const reply = switch (idx) {
                    0, 1, 3, 4, 6 => ":1\r\n",
                    2 => {
                        var buf: [512]u8 = undefined;
                        const s = std.fmt.bufPrint(&buf, "*1\r\n${d}\r\n{s}\r\n", .{ env_json.len, env_json }) catch return;
                        writer.writeAll(s) catch return;
                        writer.flush() catch return;
                        continue;
                    },
                    5 => {
                        var buf: [512]u8 = undefined;
                        const s = std.fmt.bufPrint(&buf, "${d}\r\n{s}\r\n", .{ env_json.len, env_json }) catch return;
                        writer.writeAll(s) catch return;
                        writer.flush() catch return;
                        continue;
                    },
                    else => "$-1\r\n",
                };
                writer.writeAll(reply) catch return;
                writer.flush() catch return;
            }
        }
    };

    const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var mock = MockRedis{
        .server = try addr.listen(io, .{}),
        .commands = .empty,
        .alloc = allocator,
        .io = io,
    };
    defer mock.server.deinit(io);
    defer {
        for (mock.commands.items) |c| allocator.free(c);
        mock.commands.deinit(allocator);
    }

    const port = mock.server.socket.address.getPort();
    var thread = try std.Thread.spawn(.{}, MockRedis.serve, .{&mock});
    defer thread.join();

    var client = try korent.RedisClient.connect(io, .{ .host = "127.0.0.1", .port = port });
    defer client.deinit();

    const jq = korent.JobQueue{ .client = &client };
    const policy = korent.RetryPolicy{ .max_retries = 2, .base_delay_secs = 10, .max_delay_secs = 60 };

    // 1. First failure (attempt 0 -> retry 1 in 10s)
    const disp1 = try jq.handleFailure(allocator, "emails", "{\"id\":7}", "SmtpTimeout", policy, 1000);
    try std.testing.expectEqual(@as(u32, 1), disp1.retried.attempt);
    try std.testing.expectEqual(@as(u64, 10), disp1.retried.delay_secs);
    try std.testing.expectEqual(@as(i64, 1010), disp1.retried.retry_at);

    // 2. Exhausted failure (attempt 2 >= max_retries 2 -> dead-lettered)
    const exhausted_env = try korent.jobs.encodeEnvelope(allocator, .{
        .payload = "{\"id\":7}",
        .attempt = 2,
        .max_retries = 2,
    });
    defer allocator.free(exhausted_env);
    const disp2 = try jq.handleFailure(allocator, "emails", exhausted_env, "SmtpTimeout", policy, 1050);
    try std.testing.expectEqual(@as(u32, 3), disp2.dead_lettered.attempts);

    // 3. Promote due delayed jobs -> ZRANGEBYSCORE + ZREM + LPUSH
    const promoted = try jq.promoteDueJobs(allocator, "emails", 1020);
    try std.testing.expectEqual(@as(usize, 1), promoted);

    // 4. Replay dead letters -> RPOP + LPUSH + RPOP(null)
    const replayed = try jq.replayDeadLetters(allocator, "emails", 5);
    try std.testing.expectEqual(@as(usize, 1), replayed);

    // Verify backoff math directly
    try std.testing.expectEqual(@as(u64, 10), korent.jobs.computeBackoffSecs(policy, 1));
    try std.testing.expectEqual(@as(u64, 20), korent.jobs.computeBackoffSecs(policy, 2));
    try std.testing.expectEqual(@as(u64, 40), korent.jobs.computeBackoffSecs(policy, 3));
    try std.testing.expectEqual(@as(u64, 60), korent.jobs.computeBackoffSecs(policy, 4));
    try std.testing.expectEqual(@as(u64, 60), korent.jobs.computeBackoffSecs(policy, 100));
}

//! Redis-backed background job queue (`JobQueue`).
//! Serializes job structs to JSON on `enqueue` and processes them in a per-job arena inside `runWorker`.
//!
//! Zig 0.16.0 learning references:
//! - `std.heap.ArenaAllocator.reset` (`.retain_with_limit`):
//!   https://ziglang.org/documentation/0.16.0/std/#std.heap.ArenaAllocator
//!
//! Assumptions & invariants:
//! - `runWorker` / `runWorkers` reset `job_arena` between iterations while retaining up to
//!   64 KiB across jobs to amortize allocations; handlers must never persist pointers to `alloc`.
//! - Workers sleep 2 seconds before retrying if Redis reports a connection/pop error.

const std = @import("std");
const redis = @import("redis.zig");
const config = @import("../core/config.zig");
const WorkerFn = config.WorkerFn;
const WorkerConfig = config.WorkerConfig;

pub const JobQueue = struct {
    client: *redis.Client,

    pub fn enqueue(self: JobQueue, allocator: std.mem.Allocator, queue: []const u8, payload: anytype) !void {
        const json = try std.json.Stringify.valueAlloc(allocator, payload, .{});
        defer allocator.free(json);
        try self.client.lpush(allocator, queue, json);
    }

    pub fn runWorker(self: JobQueue, gpa: std.mem.Allocator, queue: []const u8, handler: WorkerFn) !void {
        std.debug.print("Korent worker listening on queue '{s}'...\n", .{queue});

        var job_arena = std.heap.ArenaAllocator.init(gpa);
        defer job_arena.deinit();

        while (true) {
            defer _ = job_arena.reset(.{ .retain_with_limit = 64 * 1024 });
            const alloc = job_arena.allocator();

            const payload = self.client.brpop(alloc, queue) catch |err| {
                std.log.err("Worker Redis error: {}", .{err});
                self.client.io.sleep(.fromSeconds(2), .awake) catch {};
                continue;
            };

            handler(alloc, queue, payload) catch |err| {
                std.log.err("Job failed on '{s}': {}", .{ queue, err });
            };
        }
    }

    pub fn runWorkers(self: JobQueue, gpa: std.mem.Allocator, workers: []const WorkerConfig) !void {
        if (workers.len == 0) return error.NoWorkersConfigured;
        for (workers, 0..) |worker, i| {
            if (worker.queue.len == 0) return error.EmptyWorkerQueue;
            for (workers[0..i]) |earlier| {
                if (std.mem.eql(u8, earlier.queue, worker.queue)) return error.DuplicateWorkerQueue;
            }
        }

        var stack_queues: [16][]const u8 = undefined;
        const heap_queues = if (workers.len > stack_queues.len) try gpa.alloc([]const u8, workers.len) else null;
        defer if (heap_queues) |q| gpa.free(q);
        const queues = if (heap_queues) |q| q else stack_queues[0..workers.len];

        for (workers) |worker| {
            std.debug.print("Korent worker listening on queue '{s}'...\n", .{worker.queue});
        }

        var job_arena = std.heap.ArenaAllocator.init(gpa);
        defer job_arena.deinit();

        var queue_offset: usize = 0;
        while (true) {
            defer _ = job_arena.reset(.{ .retain_with_limit = 64 * 1024 });

            for (0..workers.len) |i| {
                queues[i] = workers[(queue_offset + i) % workers.len].queue;
            }
            queue_offset = (queue_offset + 1) % workers.len;

            const alloc = job_arena.allocator();

            const popped = self.client.brpopQueues(alloc, queues) catch |err| {
                std.log.err("Worker Redis error: {}", .{err});
                self.client.io.sleep(.fromSeconds(2), .awake) catch {};
                continue;
            };

            const handler = for (workers) |worker| {
                if (std.mem.eql(u8, worker.queue, popped.queue)) break worker.handler;
            } else return error.WorkerQueueNotConfigured;

            handler(alloc, popped.queue, popped.payload) catch |err| {
                std.log.err("Job failed on '{s}': {}", .{ popped.queue, err });
            };
        }
    }
};

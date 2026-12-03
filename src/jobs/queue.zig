//! Redis-backed background job queue (`JobQueue`).
//! Serializes job structs to JSON on `enqueue` and processes them in a per-job arena inside `runWorker`.

const std = @import("std");
const redis = @import("redis.zig");
const WorkerFn = @import("../core/config.zig").WorkerFn;

pub const JobQueue = struct {
    client: *redis.Client,

    pub fn enqueue(self: JobQueue, allocator: std.mem.Allocator, queue: []const u8, payload: anytype) !void {
        const json = try std.json.Stringify.valueAlloc(allocator, payload, .{});
        defer allocator.free(json);
        try self.client.lpush(allocator, queue, json);
    }

    pub fn runWorker(self: JobQueue, gpa: std.mem.Allocator, queue: []const u8, handler: WorkerFn) !void {
        std.debug.print("Korent worker listening on queue '{s}'...\n", .{queue});

        while (true) {
            var job_arena = std.heap.ArenaAllocator.init(gpa);
            defer job_arena.deinit();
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
};

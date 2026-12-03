//! Built-in CLI subcommand dispatcher for single-binary deployments.
//! Supports `serve` (default), `migrate`, `migrate:rollback`, `worker`, and `routes`.

const std = @import("std");
const config = @import("config.zig");
const server = @import("server.zig");
const router_mod = @import("router.zig");
const db_pool = @import("../db/pool.zig");
const migrate = @import("../db/migrate.zig");
const redis = @import("../jobs/redis.zig");
const queue_mod = @import("../jobs/queue.zig");

/// Parses the first CLI argument from `init` and runs the corresponding Korent mode.
pub fn dispatch(init: std.process.Init, cfg: config.Config) !void {
    const allocator = init.gpa;
    const io = init.io;

    // Step 1: Read the subcommand argument (defaulting to "serve").
    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.next();
    const cmd = args.next() orelse "serve";

    // Step 2: Dispatch to the selected runtime mode.
    if (std.mem.eql(u8, cmd, "serve")) {
        try server.run(io, allocator, cfg);
    } else if (std.mem.eql(u8, cmd, "migrate")) {
        const db_cfg = cfg.db orelse return error.DatabaseNotConfigured;
        var pool = try db_pool.connect(io, allocator, db_cfg);
        defer pool.deinit();
        try migrate.runUp(pool, allocator, cfg.migrations);
    } else if (std.mem.eql(u8, cmd, "migrate:rollback")) {
        const db_cfg = cfg.db orelse return error.DatabaseNotConfigured;
        var pool = try db_pool.connect(io, allocator, db_cfg);
        defer pool.deinit();
        try migrate.rollbackLast(pool, allocator, cfg.migrations);
    } else if (std.mem.eql(u8, cmd, "worker")) {
        const redis_cfg = cfg.redis orelse return error.RedisNotConfigured;
        const handler = cfg.worker_handler orelse return error.WorkerHandlerNotConfigured;
        var client = try redis.Client.connect(io, redis_cfg);
        defer client.deinit();

        const jq = queue_mod.JobQueue{ .client = &client };
        try jq.runWorker(allocator, cfg.worker_queue, handler);
    } else if (std.mem.eql(u8, cmd, "routes")) {
        printRoutes("", cfg.routes);
    } else {
        std.debug.print("Usage: korent [serve | worker | migrate | migrate:rollback | routes]\n", .{});
    }
}

fn printRoutes(prefix: []const u8, routes: []const router_mod.Route) void {
    for (routes) |r| {
        switch (r) {
            .path => |p| std.debug.print("{s:<6} {s}{s}\n", .{ @tagName(p.method), prefix, p.pattern }),
            .include => |inc| {
                var buf: [256]u8 = undefined;
                const next = std.fmt.bufPrint(&buf, "{s}{s}", .{ prefix, inc.prefix }) catch inc.prefix;
                printRoutes(next, inc.routes);
            },
        }
    }
}

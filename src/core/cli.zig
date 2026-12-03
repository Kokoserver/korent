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
    } else if (std.mem.eql(u8, cmd, "new")) {
        const app_name = args.next() orelse {
            std.debug.print("Usage: korent new <app-name>\n", .{});
            return;
        };
        try scaffoldApp(io, allocator, app_name);
    } else {
        std.debug.print("Usage: korent [serve | worker | migrate | migrate:rollback | routes | new <name>]\n", .{});
    }
}

/// Scaffolds a new Korent application directory with `build.zig`, `.env.example`, `.gitignore`, and `src/main.zig`.
pub fn scaffoldApp(io: std.Io, allocator: std.mem.Allocator, app_name: []const u8) !void {
    // Step 1: Validate app_name is a safe directory/identifier name.
    if (app_name.len == 0 or app_name.len > 64) return error.InvalidAppName;
    for (app_name) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return error.InvalidAppName;
    }

    // Step 2: Create project and src/ directories.
    const src_dir = try std.fs.path.join(allocator, &.{ app_name, "src" });
    defer allocator.free(src_dir);
    try std.Io.Dir.cwd().createDirPath(io, src_dir);

    // Step 3: Write starter files.
    const build_zig_path = try std.fs.path.join(allocator, &.{ app_name, "build.zig" });
    defer allocator.free(build_zig_path);
    const build_zig = try std.fmt.allocPrint(
        allocator,
        \\const std = @import("std");
        \\
        \\pub fn build(b: *std.Build) void {{
        \\    const target = b.standardTargetOptions(.{{}});
        \\    const optimize = b.standardOptimizeOption(.{{}});
        \\
        \\    const korent_dep = b.dependency("korent", .{{
        \\        .target = target,
        \\        .optimize = optimize,
        \\    }});
        \\
        \\    const exe = b.addExecutable(.{{
        \\        .name = "{s}",
        \\        .root_module = b.createModule(.{{
        \\            .root_source_file = b.path("src/main.zig"),
        \\            .target = target,
        \\            .optimize = optimize,
        \\            .imports = &.{{
        \\                .{{ .name = "korent", .module = korent_dep.module("korent") }},
        \\            }},
        \\        }}),
        \\    }});
        \\    b.installArtifact(exe);
        \\
        \\    const run_cmd = b.addRunArtifact(exe);
        \\    run_cmd.step.dependOn(b.getInstallStep());
        \\    if (b.args) |a| run_cmd.addArgs(a);
        \\    b.step("run", "Run {s}").dependOn(&run_cmd.step);
        \\}}
        \\
    ,
        .{ app_name, app_name },
    );
    defer allocator.free(build_zig);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = build_zig_path, .data = build_zig });

    const main_path = try std.fs.path.join(allocator, &.{ app_name, "src", "main.zig" });
    defer allocator.free(main_path);
    const main_zig =
        \\const std = @import("std");
        \\const korent = @import("korent");
        \\
        \\fn hello(ctx: *korent.Context) !void {
        \\    try ctx.ok(.{ .message = "Hello from Korent!" });
        \\}
        \\
        \\pub fn main(init: std.process.Init) !void {
        \\    var env = try korent.Env.load(init, ".env");
        \\    defer env.deinit();
        \\
        \\    var app = korent.Korent(.{
        \\        .port = env.getInt(u16, "PORT", 8080),
        \\        .cors = korent.Cors(.{}),
        \\        .docs = korent.Docs(.{ .title = "My Korent API" }),
        \\        .routes = &.{
        \\            korent.Get("/", hello),
        \\        },
        \\    });
        \\    defer app.deinit();
        \\    try app.run(init);
        \\}
        \\
    ;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = main_path, .data = main_zig });

    const env_path = try std.fs.path.join(allocator, &.{ app_name, ".env.example" });
    defer allocator.free(env_path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = env_path, .data = "PORT=8080\nJWT_SECRET=change-me\n" });

    std.debug.print("Scaffolded Korent app in ./{s}/\n", .{app_name});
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

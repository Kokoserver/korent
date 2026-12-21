//! Auto-reloading development watcher (`korent dev [--ts frontend/src/lib/api.ts]`).
//! Watches `src/`, `build.zig`, and `.env` for changes, optionally regenerates the
//! TypeScript API client, and restarts `zig build run` automatically.

const std = @import("std");

pub const DevOptions = struct {
    watch_dir: []const u8 = "src",
    ts_out: ?[]const u8 = null,
    valibot_out: ?[]const u8 = null,
    poll_ms: i64 = 500,
    /// Pass `-fincremental` to `zig build` (opt-in via `--incremental`; default `false` so Zig's build cache hits on startup).
    incremental: bool = false,
};

/// Computes an order-independent, deterministic fingerprint over all `.zig` files
/// in `watch_dir`, plus `build.zig` and `.env`.
pub fn fingerprintWorkspace(io: std.Io, allocator: std.mem.Allocator, watch_dir: []const u8) !u64 {
    var acc: u64 = 0;
    const cwd = std.Io.Dir.cwd();

    // Hash root config files if present
    for ([_][]const u8{ "build.zig", ".env" }) |root_file| {
        if (cwd.statFile(io, root_file, .{})) |st| {
            acc ^= hashFileStat(root_file, st.size, st.mtime.nanoseconds);
        } else |_| {}
    }

    // Walk watch_dir recursively for .zig files
    var dir = cwd.openDir(io, watch_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return acc,
        else => return err,
    };
    defer dir.close(io);

    var walker = try dir.walk(allocator);
    defer walker.deinit();

    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.path, ".zig")) continue;
        const st = dir.statFile(io, entry.path, .{}) catch continue;
        acc ^= hashFileStat(entry.path, st.size, st.mtime.nanoseconds);
    }

    return acc;
}

fn hashFileStat(path: []const u8, size: u64, mtime_ns: i96) u64 {
    var hasher = std.hash.Wyhash.init(0x9e3779b97f4a7c15);
    hasher.update(path);
    var size_buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &size_buf, size, .little);
    hasher.update(&size_buf);
    var mtime_buf: [16]u8 = undefined;
    std.mem.writeInt(i128, &mtime_buf, @as(i128, mtime_ns), .little);
    hasher.update(&mtime_buf);
    return hasher.final();
}

/// Runs the blocking `korent dev` watch-and-restart loop.
pub fn run(io: std.Io, allocator: std.mem.Allocator, opts: DevOptions) !void {
    if (opts.incremental) {
        std.debug.print("[korent dev] Watching ./{s}/ for .zig changes with -fincremental (Ctrl+C to stop)\n", .{opts.watch_dir});
    } else {
        std.debug.print("[korent dev] Watching ./{s}/ for .zig changes (Ctrl+C to stop)\n", .{opts.watch_dir});
    }
    if (opts.ts_out) |ts_path| {
        std.debug.print("[korent dev] Auto-generating TypeScript client -> {s}\n", .{ts_path});
    }
    if (opts.valibot_out) |vb_path| {
        std.debug.print("[korent dev] Auto-generating Valibot schemas -> {s}\n", .{vb_path});
    }

    var last_fp = try fingerprintWorkspace(io, allocator, opts.watch_dir);
    var child: ?std.process.Child = try startApp(io, opts.ts_out, opts.valibot_out, opts.incremental);
    defer if (child) |*c| c.kill(io);

    while (true) {
        io.sleep(std.Io.Duration.fromMilliseconds(opts.poll_ms), .awake) catch break;

        const next_fp = fingerprintWorkspace(io, allocator, opts.watch_dir) catch continue;
        if (next_fp == last_fp) continue;
        last_fp = next_fp;

        std.debug.print("\n[korent dev] Change detected, rebuilding...\n", .{});
        if (child) |*c| {
            c.kill(io);
            child = null;
        }
        child = startApp(io, opts.ts_out, opts.valibot_out, opts.incremental) catch |err| blk: {
            std.debug.print("[korent dev] Failed to restart: {}\n", .{err});
            break :blk null;
        };
    }
}

fn startApp(io: std.Io, ts_out: ?[]const u8, valibot_out: ?[]const u8, incremental: bool) !std.process.Child {
    if (ts_out) |ts_path| {
        const argv: []const []const u8 = if (incremental)
            &.{ "zig", "build", "run", "-fincremental", "--", "gen:ts", ts_path }
        else
            &.{ "zig", "build", "run", "--", "gen:ts", ts_path };
        var gen = try std.process.spawn(io, .{ .argv = argv });
        _ = gen.wait(io) catch {};
    }
    if (valibot_out) |vb_path| {
        const argv: []const []const u8 = if (incremental)
            &.{ "zig", "build", "run", "-fincremental", "--", "gen:valibot", vb_path }
        else
            &.{ "zig", "build", "run", "--", "gen:valibot", vb_path };
        var gen_vb = try std.process.spawn(io, .{ .argv = argv });
        _ = gen_vb.wait(io) catch {};
    }
    const run_argv: []const []const u8 = if (incremental)
        &.{ "zig", "build", "run", "-fincremental" }
    else
        &.{ "zig", "build", "run" };
    return try std.process.spawn(io, .{ .argv = run_argv });
}

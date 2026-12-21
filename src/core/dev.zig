//! Auto-reloading development watcher (`korent dev [--ts frontend/src/lib/api.ts]`).
//! Watches `src/`, `build.zig`, `build.zig.zon`, and `.env` for changes, caches the last
//! built fingerprint in `.zig-cache/korent-dev.fp` so unchanged startups skip `zig build`,
//! and launches the compiled binary in `zig-out/bin/` directly so reloads never orphan the server.

const std = @import("std");
const builtin = @import("builtin");

pub const DevOptions = struct {
    watch_dir: []const u8 = "src",
    ts_out: ?[]const u8 = null,
    valibot_out: ?[]const u8 = null,
    poll_ms: i64 = 500,
    /// Pass `-fincremental` to `zig build` (opt-in via `--incremental`; default `false` so Zig's build cache hits on startup).
    incremental: bool = false,
};

const fp_cache_path = ".zig-cache/korent-dev.fp";

/// Computes an order-independent, deterministic fingerprint over all `.zig` files
/// in `watch_dir`, plus `build.zig`, `build.zig.zon`, and `.env`.
pub fn fingerprintWorkspace(io: std.Io, allocator: std.mem.Allocator, watch_dir: []const u8) !u64 {
    return (try fingerprintBuildInputs(io, allocator, watch_dir)) ^ fingerprintEnv(io);
}

/// Computes a fingerprint over build-affecting files (`build.zig`, `build.zig.zon`, and `watch_dir/**/*.zig`).
pub fn fingerprintBuildInputs(io: std.Io, allocator: std.mem.Allocator, watch_dir: []const u8) !u64 {
    var acc: u64 = 0;
    const cwd = std.Io.Dir.cwd();

    // Hash root build files if present
    for ([_][]const u8{ "build.zig", "build.zig.zon" }) |root_file| {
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

fn fingerprintEnv(io: std.Io) u64 {
    const cwd = std.Io.Dir.cwd();
    if (cwd.statFile(io, ".env", .{})) |st| {
        return hashFileStat(".env", st.size, st.mtime.nanoseconds);
    } else |_| return 0;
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

fn readSavedFingerprint(io: std.Io, allocator: std.mem.Allocator) ?u64 {
    const raw = std.Io.Dir.cwd().readFileAlloc(io, fp_cache_path, allocator, .limited(64)) catch return null;
    defer allocator.free(raw);
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    return std.fmt.parseInt(u64, trimmed, 16) catch null;
}

fn saveFingerprint(io: std.Io, fp: u64) void {
    const cwd = std.Io.Dir.cwd();
    cwd.createDirPath(io, ".zig-cache") catch return;
    var buf: [32]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{x:0>16}\n", .{fp}) catch return;
    cwd.writeFile(io, .{ .sub_path = fp_cache_path, .data = text }) catch {};
}

fn findBuiltBinary(io: std.Io, allocator: std.mem.Allocator) ?[]u8 {
    var bin_dir = std.Io.Dir.cwd().openDir(io, "zig-out/bin", .{ .iterate = true }) catch return null;
    defer bin_dir.close(io);

    var it = bin_dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .file) continue;
        if (builtin.os.tag == .windows) {
            if (!std.mem.endsWith(u8, entry.name, ".exe")) continue;
        } else {
            if (std.mem.startsWith(u8, entry.name, ".")) continue;
        }
        return std.fs.path.join(allocator, &.{ "zig-out", "bin", entry.name }) catch return null;
    }
    return null;
}

fn buildApp(io: std.Io, incremental: bool) !bool {
    const argv: []const []const u8 = if (incremental)
        &.{ "zig", "build", "-fincremental" }
    else
        &.{ "zig", "build" };
    var builder = try std.process.spawn(io, .{ .argv = argv });
    const term = try builder.wait(io);
    return switch (term) {
        .exited => |code| code == 0,
        else => false,
    };
}

fn spawnBuiltOrFallback(
    io: std.Io,
    allocator: std.mem.Allocator,
    bin_path: ?[]const u8,
    ts_out: ?[]const u8,
    valibot_out: ?[]const u8,
    incremental: bool,
) !std.process.Child {
    if (bin_path) |bin| {
        if (ts_out) |ts_path| {
            var gen = try std.process.spawn(io, .{ .argv = &.{ bin, "gen:ts", ts_path } });
            _ = gen.wait(io) catch {};
        }
        if (valibot_out) |vb_path| {
            var gen_vb = try std.process.spawn(io, .{ .argv = &.{ bin, "gen:valibot", vb_path } });
            _ = gen_vb.wait(io) catch {};
        }
        return try std.process.spawn(io, .{ .argv = &.{bin} });
    }
    _ = allocator;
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

    var last_build_fp = try fingerprintBuildInputs(io, allocator, opts.watch_dir);
    var last_env_fp = fingerprintEnv(io);

    var bin_path = findBuiltBinary(io, allocator);
    defer if (bin_path) |p| allocator.free(p);

    const saved_fp = readSavedFingerprint(io, allocator);
    const needs_initial_build = (bin_path == null) or (saved_fp == null) or (saved_fp.? != last_build_fp);

    var child: ?std.process.Child = null;
    defer if (child) |*c| c.kill(io);

    if (needs_initial_build) {
        if (try buildApp(io, opts.incremental)) {
            saveFingerprint(io, last_build_fp);
            if (bin_path) |p| allocator.free(p);
            bin_path = findBuiltBinary(io, allocator);
            child = try spawnBuiltOrFallback(io, allocator, bin_path, opts.ts_out, opts.valibot_out, opts.incremental);
        }
    } else {
        std.debug.print("[korent dev] Build up to date, starting {s}\n", .{bin_path.?});
        child = try spawnBuiltOrFallback(io, allocator, bin_path, opts.ts_out, opts.valibot_out, opts.incremental);
    }

    while (true) {
        io.sleep(std.Io.Duration.fromMilliseconds(opts.poll_ms), .awake) catch break;

        const next_build_fp = fingerprintBuildInputs(io, allocator, opts.watch_dir) catch continue;
        const next_env_fp = fingerprintEnv(io);
        if (next_build_fp == last_build_fp and next_env_fp == last_env_fp) continue;

        const build_changed = next_build_fp != last_build_fp;
        last_build_fp = next_build_fp;
        last_env_fp = next_env_fp;

        if (child) |*c| {
            c.kill(io);
            child = null;
        }

        if (build_changed) {
            std.debug.print("\n[korent dev] Change detected, rebuilding...\n", .{});
            const ok = buildApp(io, opts.incremental) catch |err| blk: {
                std.debug.print("[korent dev] Build failed to start: {}\n", .{err});
                break :blk false;
            };
            if (!ok) continue;
            saveFingerprint(io, last_build_fp);
            if (bin_path) |p| allocator.free(p);
            bin_path = findBuiltBinary(io, allocator);
        } else {
            std.debug.print("\n[korent dev] .env changed, restarting...\n", .{});
        }

        child = spawnBuiltOrFallback(io, allocator, bin_path, opts.ts_out, opts.valibot_out, opts.incremental) catch |err| blk: {
            std.debug.print("[korent dev] Failed to restart: {}\n", .{err});
            break :blk null;
        };
    }
}

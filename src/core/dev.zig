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
};

const fp_cache_path = ".zig-cache/korent-dev-content.fp";
const FingerprintMode = enum { metadata, content };

/// Computes an order-independent, deterministic fingerprint over all `.zig` files
/// in `watch_dir`, plus `build.zig`, `build.zig.zon`, and `.env`.
pub fn fingerprintWorkspace(io: std.Io, allocator: std.mem.Allocator, watch_dir: []const u8) !u64 {
    return (try fingerprintBuildInputs(io, allocator, watch_dir)) ^ fingerprintEnv(io);
}

/// Computes a fingerprint over build-affecting files (`build.zig`, `build.zig.zon`, and `watch_dir/**/*.zig`).
pub fn fingerprintBuildInputs(io: std.Io, allocator: std.mem.Allocator, watch_dir: []const u8) !u64 {
    return fingerprintInputs(io, allocator, watch_dir, .content);
}

fn fingerprintInputs(io: std.Io, allocator: std.mem.Allocator, watch_dir: []const u8, mode: FingerprintMode) !u64 {
    var root_fp: u64 = 0;
    const cwd = std.Io.Dir.cwd();

    for ([_][]const u8{ "build.zig", "build.zig.zon" }) |root_file| {
        root_fp ^= fingerprintFile(io, allocator, cwd, root_file, mode) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
    }

    var dir = cwd.openDir(io, watch_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return root_fp,
        else => return err,
    };
    defer dir.close(io);

    var walker = try dir.walk(allocator);
    defer walker.deinit();

    var source_fp: u64 = 0;
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.path, ".zig")) continue;
        source_fp ^= try fingerprintFile(io, allocator, dir, entry.path, mode);
    }

    return root_fp ^ std.math.rotl(u64, source_fp, 1);
}

fn fingerprintFile(
    io: std.Io,
    allocator: std.mem.Allocator,
    dir: std.Io.Dir,
    path: []const u8,
    mode: FingerprintMode,
) !u64 {
    switch (mode) {
        .metadata => {
            const st = try dir.statFile(io, path, .{});
            return hashFileStat(path, st.size, st.mtime.nanoseconds);
        },
        .content => {
            const bytes = try dir.readFileAlloc(io, path, allocator, .unlimited);
            defer allocator.free(bytes);
            return std.hash.Wyhash.hash(std.hash.Wyhash.hash(0, path), bytes);
        },
    }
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

fn buildApp(io: std.Io) !bool {
    var builder = try std.process.spawn(io, .{ .argv = &.{ "zig", "build" } });
    const term = try builder.wait(io);
    return switch (term) {
        .exited => |code| code == 0,
        else => false,
    };
}

fn spawnBuiltOrFallback(
    io: std.Io,
    bin_path: ?[]const u8,
    ts_out: ?[]const u8,
    valibot_out: ?[]const u8,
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
    if (ts_out) |ts_path| {
        var gen = try std.process.spawn(io, .{ .argv = &.{ "zig", "build", "run", "--", "gen:ts", ts_path } });
        _ = gen.wait(io) catch {};
    }
    if (valibot_out) |vb_path| {
        var gen_vb = try std.process.spawn(io, .{ .argv = &.{ "zig", "build", "run", "--", "gen:valibot", vb_path } });
        _ = gen_vb.wait(io) catch {};
    }
    return try std.process.spawn(io, .{ .argv = &.{ "zig", "build", "run" } });
}

/// Runs the blocking `korent dev` watch-and-restart loop.
pub fn run(io: std.Io, allocator: std.mem.Allocator, opts: DevOptions) !void {
    std.debug.print("[korent dev] Watching ./{s}/ for .zig changes (Ctrl+C to stop)\n", .{opts.watch_dir});
    if (opts.ts_out) |ts_path| {
        std.debug.print("[korent dev] Auto-generating TypeScript client -> {s}\n", .{ts_path});
    }
    if (opts.valibot_out) |vb_path| {
        std.debug.print("[korent dev] Auto-generating Valibot schemas -> {s}\n", .{vb_path});
    }

    var last_metadata_fp = try fingerprintInputs(io, allocator, opts.watch_dir, .metadata);
    var last_build_fp = try fingerprintBuildInputs(io, allocator, opts.watch_dir);
    var last_env_fp = fingerprintEnv(io);

    var bin_path = findBuiltBinary(io, allocator);
    defer if (bin_path) |p| allocator.free(p);

    const saved_fp = readSavedFingerprint(io, allocator);
    const needs_initial_build = (bin_path == null) or (saved_fp == null) or (saved_fp.? != last_build_fp);

    var child: ?std.process.Child = null;
    defer if (child) |*c| c.kill(io);

    if (needs_initial_build) {
        if (try buildApp(io)) {
            saveFingerprint(io, last_build_fp);
            if (bin_path) |p| allocator.free(p);
            bin_path = findBuiltBinary(io, allocator);
            child = try spawnBuiltOrFallback(io, bin_path, opts.ts_out, opts.valibot_out);
        }
    } else {
        std.debug.print("[korent dev] Build up to date, starting {s}\n", .{bin_path.?});
        child = try spawnBuiltOrFallback(io, bin_path, opts.ts_out, opts.valibot_out);
    }

    while (true) {
        io.sleep(std.Io.Duration.fromMilliseconds(opts.poll_ms), .awake) catch break;

        // Poll metadata cheaply, then confirm a save actually changed the build inputs.
        const next_metadata_fp = fingerprintInputs(io, allocator, opts.watch_dir, .metadata) catch continue;
        const next_build_fp = if (next_metadata_fp != last_metadata_fp)
            fingerprintBuildInputs(io, allocator, opts.watch_dir) catch continue
        else
            last_build_fp;
        last_metadata_fp = next_metadata_fp;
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
            const ok = buildApp(io) catch |err| blk: {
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

        child = spawnBuiltOrFallback(io, bin_path, opts.ts_out, opts.valibot_out) catch |err| blk: {
            std.debug.print("[korent dev] Failed to restart: {}\n", .{err});
            break :blk null;
        };
    }
}

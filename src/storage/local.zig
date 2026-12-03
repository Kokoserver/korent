//! Local filesystem storage backend for development and single-node deployments.
//! Stores, reads, and deletes objects relative to a configured root directory.

const std = @import("std");
const LocalStorageConfig = @import("../core/config.zig").LocalStorageConfig;

pub const LocalBackend = struct {
    io: std.Io,
    dir: []const u8,

    pub fn init(io: std.Io, cfg: LocalStorageConfig) !LocalBackend {
        try std.Io.Dir.cwd().createDirPath(io, cfg.dir);
        return .{ .io = io, .dir = cfg.dir };
    }

    pub fn put(self: LocalBackend, allocator: std.mem.Allocator, key: []const u8, data: []const u8) !void {
        const full_path = try std.fs.path.join(allocator, &.{ self.dir, key });
        defer allocator.free(full_path);

        if (std.fs.path.dirname(full_path)) |parent| {
            try std.Io.Dir.cwd().createDirPath(self.io, parent);
        }
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = full_path, .data = data });
    }

    pub fn get(self: LocalBackend, allocator: std.mem.Allocator, key: []const u8, max_bytes: usize) ![]u8 {
        const full_path = try std.fs.path.join(allocator, &.{ self.dir, key });
        defer allocator.free(full_path);

        return std.Io.Dir.cwd().readFileAlloc(self.io, full_path, allocator, .limited(max_bytes));
    }

    pub fn delete(self: LocalBackend, allocator: std.mem.Allocator, key: []const u8) !void {
        const full_path = try std.fs.path.join(allocator, &.{ self.dir, key });
        defer allocator.free(full_path);

        std.Io.Dir.cwd().deleteFile(self.io, full_path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }
};

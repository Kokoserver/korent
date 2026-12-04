//! Local filesystem storage backend for development and single-node deployments.
//! Stores, reads, and deletes objects relative to a configured root directory,
//! enforcing strict path-traversal protection on every key.

const std = @import("std");
const LocalStorageConfig = @import("../core/config.zig").LocalStorageConfig;

/// Validates that a storage `key` cannot escape the configured base directory.
pub fn validateKey(key: []const u8) !void {
    if (key.len == 0 or key.len > 1024) return error.InvalidStorageKey;
    if (key[0] == '/' or key[0] == '\\') return error.InvalidStorageKey;
    for (key) |c| {
        if (c < 0x20 or c == 0x7f) return error.InvalidStorageKey;
    }
    if (std.mem.indexOfScalar(u8, key, ':') != null) return error.InvalidStorageKey;
    if (std.mem.indexOf(u8, key, "..") != null) return error.InvalidStorageKey;
    if (std.mem.indexOfScalar(u8, key, '\\') != null) return error.InvalidStorageKey;
}

/// Filesystem-backed storage implementation.
pub const LocalBackend = struct {
    io: std.Io,
    dir: []const u8,

    /// Ensures the base storage directory exists and returns a `LocalBackend`.
    pub fn init(io: std.Io, cfg: LocalStorageConfig) !LocalBackend {
        try std.Io.Dir.cwd().createDirPath(io, cfg.dir);
        return .{ .io = io, .dir = cfg.dir };
    }

    /// Writes `data` to `<dir>/<key>`, creating parent directories as needed.
    pub fn put(self: LocalBackend, allocator: std.mem.Allocator, key: []const u8, data: []const u8) !void {
        try validateKey(key);
        const full_path = try std.fs.path.join(allocator, &.{ self.dir, key });
        defer allocator.free(full_path);

        if (std.fs.path.dirname(full_path)) |parent| {
            try std.Io.Dir.cwd().createDirPath(self.io, parent);
        }
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = full_path, .data = data });
    }

    /// Reads `<dir>/<key>` up to `max_bytes`.
    pub fn get(self: LocalBackend, allocator: std.mem.Allocator, key: []const u8, max_bytes: usize) ![]u8 {
        try validateKey(key);
        const full_path = try std.fs.path.join(allocator, &.{ self.dir, key });
        defer allocator.free(full_path);

        return std.Io.Dir.cwd().readFileAlloc(self.io, full_path, allocator, .limited(max_bytes));
    }

    /// Deletes `<dir>/<key>` if present (idempotent on `FileNotFound`).
    pub fn delete(self: LocalBackend, allocator: std.mem.Allocator, key: []const u8) !void {
        try validateKey(key);
        const full_path = try std.fs.path.join(allocator, &.{ self.dir, key });
        defer allocator.free(full_path);

        std.Io.Dir.cwd().deleteFile(self.io, full_path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }
};

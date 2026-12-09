//! Unified `Storage` tagged union wrapping `LocalBackend` and `S3Backend` behind one API.
//!
//! Zig 0.16.0 learning references:
//! - Tagged unions (`union(enum)`): https://ziglang.org/documentation/0.16.0/#Tagged-union
//!
//! Assumptions & invariants:
//! - Callers own slices returned by `get`, `presignGet`, `presignPut`, `presignPutWithContentType`,
//!   and `publicUrl`, and must free them with `allocator` (unless `allocator` is a request arena).
//! - `Storage.get` enforces a 50 MB read cap on `LocalBackend` to prevent unbounded memory growth.

const std = @import("std");
const StorageConfig = @import("../core/config.zig").StorageConfig;
const LocalBackend = @import("local.zig").LocalBackend;
const S3Backend = @import("s3.zig").S3Backend;

pub const Storage = union(enum) {
    local: LocalBackend,
    s3: S3Backend,

    pub fn init(io: std.Io, cfg: StorageConfig) !Storage {
        return switch (cfg) {
            .local => |c| .{ .local = try LocalBackend.init(io, c) },
            .s3 => |c| .{ .s3 = S3Backend.init(io, c) },
        };
    }

    pub fn put(self: Storage, allocator: std.mem.Allocator, key: []const u8, data: []const u8, content_type: []const u8) !void {
        switch (self) {
            .local => |b| try b.put(allocator, key, data),
            .s3 => |b| try b.put(allocator, key, data, content_type),
        }
    }

    pub fn get(self: Storage, allocator: std.mem.Allocator, key: []const u8) ![]u8 {
        return switch (self) {
            .local => |b| b.get(allocator, key, 50 * 1024 * 1024), // 50 MB default cap
            .s3 => |b| b.get(allocator, key),
        };
    }

    pub fn delete(self: Storage, allocator: std.mem.Allocator, key: []const u8) !void {
        switch (self) {
            .local => |b| try b.delete(allocator, key),
            .s3 => |b| try b.delete(allocator, key),
        }
    }

    /// Generates a temporary presigned `GET` URL for private S3/R2/MinIO downloads.
    pub fn presignGet(self: Storage, allocator: std.mem.Allocator, key: []const u8, expires_seconds: u32) ![]u8 {
        return switch (self) {
            .local => error.PresignNotSupportedForLocalStorage,
            .s3 => |b| b.presignGet(allocator, key, expires_seconds),
        };
    }

    /// Generates a temporary presigned `PUT` URL so browsers can upload directly to S3/R2/MinIO.
    pub fn presignPut(self: Storage, allocator: std.mem.Allocator, key: []const u8, expires_seconds: u32) ![]u8 {
        return switch (self) {
            .local => error.PresignNotSupportedForLocalStorage,
            .s3 => |b| b.presignPut(allocator, key, expires_seconds),
        };
    }

    /// Generates a presigned `PUT` URL that strictly enforces `content_type` on direct browser uploads.
    pub fn presignPutWithContentType(self: Storage, allocator: std.mem.Allocator, key: []const u8, content_type: []const u8, expires_seconds: u32) ![]u8 {
        return switch (self) {
            .local => error.PresignNotSupportedForLocalStorage,
            .s3 => |b| b.presignPutWithContentType(allocator, key, content_type, expires_seconds),
        };
    }

    /// Builds a public CDN/asset URL using `S3Config.public_base_url` (or `{endpoint}/{bucket}/{key}`).
    pub fn publicUrl(self: Storage, allocator: std.mem.Allocator, key: []const u8) ![]u8 {
        return switch (self) {
            .local => error.PresignNotSupportedForLocalStorage,
            .s3 => |b| b.publicUrl(allocator, key),
        };
    }
};

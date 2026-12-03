const std = @import("std");
const argon2 = std.crypto.pwhash.argon2;

/// Hash a plaintext password using Argon2id and return an owned PHC-formatted string.
pub fn hash(allocator: std.mem.Allocator, io: std.Io, password: []const u8) ![]u8 {
    var buf: [256]u8 = undefined;
    const encoded = try argon2.strHash(
        password,
        .{
            .allocator = allocator,
            .params = argon2.Params.interactive_2id,
            .mode = .argon2id,
            .encoding = .phc,
        },
        &buf,
        io,
    );
    return try allocator.dupe(u8, encoded);
}

/// Verify a plaintext password against a PHC-formatted Argon2 hash.
pub fn verify(allocator: std.mem.Allocator, io: std.Io, encoded_hash: []const u8, password: []const u8) bool {
    argon2.strVerify(
        encoded_hash,
        password,
        .{ .allocator = allocator },
        io,
    ) catch return false;
    return true;
}

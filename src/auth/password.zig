//! Password hashing and verification using Argon2id (PHC string format).

const std = @import("std");
const argon2 = std.crypto.pwhash.argon2;

/// Hashes a plaintext password with Argon2id and returns an owned PHC-formatted string.
pub fn hash(allocator: std.mem.Allocator, io: std.Io, password: []const u8) ![]u8 {
    // Step 1: Compute the Argon2id PHC string into a stack buffer.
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

    // Step 2: Duplicate onto the caller's allocator so the caller owns the result.
    return try allocator.dupe(u8, encoded);
}

/// Verifies a plaintext password against a stored PHC-formatted Argon2 hash.
pub fn verify(allocator: std.mem.Allocator, io: std.Io, encoded_hash: []const u8, password: []const u8) bool {
    argon2.strVerify(
        encoded_hash,
        password,
        .{ .allocator = allocator },
        io,
    ) catch return false;
    return true;
}

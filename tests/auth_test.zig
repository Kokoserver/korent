const std = @import("std");
const korent = @import("korent");

test "jwt sign, verify, tamper, and expiry" {
    const allocator = std.testing.allocator;
    const secret = "super-secret-korent-key";

    const token = try korent.jwt.sign(allocator, secret, .{
        .sub = "user-123",
        .iat = 1_700_000_000,
        .exp = 1_700_003_600,
        .role = "admin",
    });
    defer allocator.free(token);

    const claims = try korent.jwt.verifyAt(allocator, secret, token, 1_700_000_100);
    defer {
        allocator.free(claims.sub);
        allocator.free(claims.role);
    }
    try std.testing.expectEqualStrings("user-123", claims.sub);
    try std.testing.expectEqualStrings("admin", claims.role);

    try std.testing.expectError(error.InvalidSignature, korent.jwt.verifyAt(allocator, "wrong-secret", token, 1_700_000_100));
    try std.testing.expectError(error.Expired, korent.jwt.verifyAt(allocator, secret, token, 1_700_004_000));
}

test "password hash and verify" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const hashed = try korent.password.hash(allocator, io, "s3cr3t-pass!");
    defer allocator.free(hashed);

    try std.testing.expect(std.mem.startsWith(u8, hashed, "$argon2id$"));
    try std.testing.expect(korent.password.verify(allocator, io, hashed, "s3cr3t-pass!"));
    try std.testing.expect(!korent.password.verify(allocator, io, hashed, "wrong-password"));
}

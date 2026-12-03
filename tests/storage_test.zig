const std = @import("std");
const korent = @import("korent");

test "LocalBackend put, get, delete" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const backend = try korent.LocalBackend.init(io, .{ .dir = ".zig-cache/korent_test_uploads" });
    try backend.put(allocator, "avatars/u1/hello.txt", "hello korent");

    const data = try backend.get(allocator, "avatars/u1/hello.txt", 1024);
    defer allocator.free(data);
    try std.testing.expectEqualStrings("hello korent", data);

    try backend.delete(allocator, "avatars/u1/hello.txt");
    try backend.delete(allocator, "avatars/u1/hello.txt");
}

test "S3Backend SigV4 header format" {
    const allocator = std.testing.allocator;
    const signed = try korent.S3Backend.signRequest(
        allocator,
        .{
            .bucket = "my-bucket",
            .region = "us-east-1",
            .endpoint = "https://s3.amazonaws.com",
            .access_key = "AKIAEXAMPLE",
            .secret_key = "SECRETEXAMPLE",
        },
        .GET,
        "s3.amazonaws.com",
        "/my-bucket/test.txt",
        "",
        1_700_000_000,
    );
    defer allocator.free(signed.auth_header);

    try std.testing.expectEqualStrings("20231114T221320Z", &signed.amz_date);
    try std.testing.expect(std.mem.startsWith(
        u8,
        signed.auth_header,
        "AWS4-HMAC-SHA256 Credential=AKIAEXAMPLE/20231114/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=",
    ));
}

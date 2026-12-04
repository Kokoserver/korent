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

test "S3Backend presignUrlAt generates valid SigV4 presigned PUT and GET URLs" {
    const allocator = std.testing.allocator;
    const cfg = korent.S3(.{
        .bucket = "uploads",
        .region = "auto",
        .endpoint = "http://127.0.0.1:9000/",
        .access_key = "MINIOKEY",
        .secret_key = "MINIOSECRET",
    }).s3;

    const put_url = try korent.S3Backend.presignUrlAt(allocator, cfg, .PUT, "avatars/my photo.png", 300, 1_700_000_000);
    defer allocator.free(put_url);

    try std.testing.expect(std.mem.startsWith(
        u8,
        put_url,
        "http://127.0.0.1:9000/uploads/avatars/my%20photo.png?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=MINIOKEY%2F20231114%2Fauto%2Fs3%2Faws4_request&X-Amz-Date=20231114T221320Z&X-Amz-Expires=300&X-Amz-SignedHeaders=host&X-Amz-Signature=",
    ));

    const get_url = try korent.S3Backend.presignUrlAt(allocator, cfg, .GET, "avatars/my photo.png", 300, 1_700_000_000);
    defer allocator.free(get_url);

    // GET and PUT signatures must differ for the same key and timestamp
    try std.testing.expect(!std.mem.eql(u8, put_url, get_url));

    // Invalid expiry bounds (0 or > 7 days) must fail
    try std.testing.expectError(error.InvalidExpires, korent.S3Backend.presignUrlAt(allocator, cfg, .PUT, "a.png", 0, 1_700_000_000));
    try std.testing.expectError(error.InvalidExpires, korent.S3Backend.presignUrlAt(allocator, cfg, .PUT, "a.png", 604_801, 1_700_000_000));

    // Content-Type signed presignPut + public_base_url CDN helper
    const ct_url = try korent.S3Backend.presignUrlWithContentTypeAt(allocator, cfg, .PUT, "avatars/u1.webp", "image/webp", 300, 1_700_000_000);
    defer allocator.free(ct_url);
    try std.testing.expect(std.mem.indexOf(u8, ct_url, "X-Amz-SignedHeaders=content-type%3Bhost") != null);

    const cdn_backend = korent.S3Backend.init(std.testing.io, .{
        .bucket = "uploads",
        .region = "auto",
        .endpoint = "https://r2.example.com",
        .access_key = "k",
        .secret_key = "s",
        .public_base_url = "https://cdn.example.com/",
    });
    const pub_url = try cdn_backend.publicUrl(allocator, "/avatars/my file.webp");
    defer allocator.free(pub_url);
    try std.testing.expectEqualStrings("https://cdn.example.com/avatars/my%20file.webp", pub_url);
}

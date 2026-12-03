const std = @import("std");
const korent = @import("korent");

test "toOpenApiPath converts colon params to braces" {
    const allocator = std.testing.allocator;
    const converted = try korent.openapi.toOpenApiPath(allocator, "/users/:user_id/posts/:post_id");
    defer allocator.free(converted);
    try std.testing.expectEqualStrings("/users/{user_id}/posts/{post_id}", converted);
}

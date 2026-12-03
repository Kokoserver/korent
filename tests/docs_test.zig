const std = @import("std");
const korent = @import("korent");

test "toOpenApiPath converts colon params to braces" {
    const allocator = std.testing.allocator;
    const converted = try korent.openapi.toOpenApiPath(allocator, "/users/:user_id/posts/:post_id");
    defer allocator.free(converted);
    try std.testing.expectEqualStrings("/users/{user_id}/posts/{post_id}", converted);
}

test "buildSpecJson documents QueryParams and RequireRole security" {
    const allocator = std.testing.allocator;
    const ListQ = struct {
        page: usize = 1,
        q: ?[]const u8 = null,
    };
    const handler = struct {
        fn call(_: *korent.Context, _: korent.RequireRole("admin"), _: korent.QueryParams(ListQ)) !void {}
    }.call;

    const routes = &[_]korent.Route{
        korent.Get("/admin/items", handler),
    };
    const spec = try korent.openapi.buildSpecJson(allocator, .{ .title = "Test" }, routes, true);
    defer allocator.free(spec);

    try std.testing.expect(std.mem.indexOf(u8, spec, "\"in\": \"query\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, spec, "\"name\": \"page\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, spec, "\"BearerAuth\"") != null);
}

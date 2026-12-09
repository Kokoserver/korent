//! Shared codegen & API documentation helpers for OpenAPI, TypeScript client,
//! and Valibot schema generators (`openapi.zig`, `tsgen.zig`, `valibot.zig`).
//!
//! Zig 0.16.0 learning references:
//! - `std.ArrayList.appendNTimes`: https://ziglang.org/documentation/0.16.0/std/#std.array_list.ArrayList
//! - `std.ascii` character helpers: https://ziglang.org/documentation/0.16.0/std/#std.ascii
//!
//! Assumptions & invariants:
//! - All route path patterns use Express-style `:param` segments separated by `/`.
//! - `makeTypePrefix` strips non-alphanumeric separators and converts segments into
//!   PascalCase identifiers (prefixing `:param` with `By`).

const std = @import("std");
const httpz = @import("httpz");
const router_mod = @import("../core/router.zig");

/// Appends `count` ASCII space characters using a single capacity reservation.
pub fn appendIndent(allocator: std.mem.Allocator, out: *std.ArrayList(u8), count: usize) !void {
    try out.appendNTimes(allocator, ' ', count);
}

/// Converts a route method + URL pattern (e.g. `GET /users/:id/posts`) into a
/// PascalCase identifier prefix (`GetUsersByIdPosts`).
pub fn makeTypePrefix(arena: std.mem.Allocator, method: httpz.Method, path: []const u8) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    try appendCapitalized(arena, &buf, methodLower(method, "request"));

    var it = std.mem.splitScalar(u8, path, '/');
    var has_seg = false;
    while (it.next()) |seg| {
        if (seg.len == 0) continue;
        has_seg = true;
        if (seg[0] == ':') {
            try buf.appendSlice(arena, "By");
            try appendIdentifierWords(arena, &buf, seg[1..]);
        } else {
            try appendIdentifierWords(arena, &buf, seg);
        }
    }
    if (!has_seg) try buf.appendSlice(arena, "Root");
    return buf.toOwnedSlice(arena);
}

/// Appends alphanumeric runs from `seg` in CamelCase/PascalCase form.
pub fn appendIdentifierWords(arena: std.mem.Allocator, buf: *std.ArrayList(u8), seg: []const u8) !void {
    var cap_next = true;
    for (seg) |c| {
        if (std.ascii.isAlphanumeric(c)) {
            try buf.append(arena, if (cap_next) std.ascii.toUpper(c) else std.ascii.toLower(c));
            cap_next = false;
        } else {
            cap_next = true;
        }
    }
}

/// Appends `word` with an uppercase first byte and lowercase remaining bytes.
pub fn appendCapitalized(arena: std.mem.Allocator, buf: *std.ArrayList(u8), word: []const u8) !void {
    if (word.len == 0) return;
    try buf.append(arena, std.ascii.toUpper(word[0]));
    for (word[1..]) |c| try buf.append(arena, std.ascii.toLower(c));
}

/// Returns the lowercase HTTP method string, using `fallback` for uncommon methods.
pub fn methodLower(method: httpz.Method, fallback: []const u8) []const u8 {
    return switch (method) {
        .GET => "get",
        .POST => "post",
        .PUT => "put",
        .PATCH => "patch",
        .DELETE => "delete",
        .HEAD => "head",
        .OPTIONS => "options",
        else => fallback,
    };
}

/// Returns the uppercase HTTP method string.
pub fn methodUpper(method: httpz.Method) []const u8 {
    return switch (method) {
        .GET => "GET",
        .POST => "POST",
        .PUT => "PUT",
        .PATCH => "PATCH",
        .DELETE => "DELETE",
        .HEAD => "HEAD",
        .OPTIONS => "OPTIONS",
        else => "GET",
    };
}

/// Merges any `:param` segments from `Include(...)` prefixes with handler `meta.params`.
pub fn mergeRouteParams(
    arena: std.mem.Allocator,
    full_path: []const u8,
    declared_params: []const router_mod.ParamMeta,
) ![]const router_mod.ParamMeta {
    var merged: std.ArrayList(router_mod.ParamMeta) = .empty;
    var seg_it = std.mem.splitScalar(u8, full_path, '/');
    while (seg_it.next()) |seg| {
        if (seg.len > 1 and seg[0] == ':') {
            const pname = seg[1..];
            var found: ?router_mod.ParamMeta = null;
            for (declared_params) |mp| {
                if (std.mem.eql(u8, mp.name, pname)) {
                    found = mp;
                    break;
                }
            }
            try merged.append(arena, found orelse .{
                .name = pname,
                .schema_type = "string",
            });
        }
    }
    return try merged.toOwnedSlice(arena);
}

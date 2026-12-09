//! Automatic OpenAPI 3.1.0 specification generator and Scalar UI HTML renderer.
//! Walks the configured route tree at startup and emits JSON schemas from comptime `RouteMeta`.
//!
//! Zig 0.16.0 learning references:
//! - `std.json.Value` dynamic JSON tree construction: https://ziglang.org/documentation/0.16.0/std/#std.json.Value
//! - `std.heap.ArenaAllocator`: https://ziglang.org/documentation/0.16.0/std/#std.heap.ArenaAllocator
//!
//! Assumptions & invariants:
//! - All JSON nodes are built inside a short-lived `ArenaAllocator` and serialized once into
//!   the caller's `allocator` at startup, so per-node frees are unnecessary.
//! - Multi-tenant nested routes group OpenAPI tags by the deepest static resource segment.

const std = @import("std");
const httpz = @import("httpz");
const config = @import("../core/config.zig");
const router_mod = @import("../core/router.zig");
const docs_common = @import("common.zig");

pub const ui_html = @embedFile("ui.html");

/// Convenience wrapper matching `openapi.generate(allocator, docs, routes)`.
pub fn generate(
    allocator: std.mem.Allocator,
    docs: config.DocsConfig,
    routes: []const router_mod.Route,
) ![]u8 {
    return buildSpecJson(allocator, docs, routes, true);
}

/// Build an OpenAPI 3.1.0 JSON specification string from the configured routes.
/// Caller owns the returned slice.
pub fn buildSpecJson(
    allocator: std.mem.Allocator,
    docs: config.DocsConfig,
    routes: []const router_mod.Route,
    has_auth: bool,
) ![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var root: std.json.ObjectMap = .empty;
    try root.put(arena, "openapi", .{ .string = "3.1.0" });

    var info: std.json.ObjectMap = .empty;
    try info.put(arena, "title", .{ .string = docs.title });
    try info.put(arena, "version", .{ .string = docs.version });
    try root.put(arena, "info", .{ .object = info });

    var paths: std.json.ObjectMap = .empty;
    var tag_names: std.ArrayList([]const u8) = .empty;
    try collectPaths(arena, &paths, &tag_names, "", &.{}, routes);
    try root.put(arena, "paths", .{ .object = paths });

    if (tag_names.items.len > 0) {
        var tags_arr = std.json.Array.init(arena);
        for (tag_names.items) |tname| {
            var t_obj: std.json.ObjectMap = .empty;
            try t_obj.put(arena, "name", .{ .string = tname });
            try tags_arr.append(.{ .object = t_obj });
        }
        try root.put(arena, "tags", .{ .array = tags_arr });
    }

    if (has_auth) {
        var bearer: std.json.ObjectMap = .empty;
        try bearer.put(arena, "type", .{ .string = "http" });
        try bearer.put(arena, "scheme", .{ .string = "bearer" });
        try bearer.put(arena, "bearerFormat", .{ .string = "JWT" });

        var schemes: std.json.ObjectMap = .empty;
        try schemes.put(arena, "BearerAuth", .{ .object = bearer });

        var components: std.json.ObjectMap = .empty;
        try components.put(arena, "securitySchemes", .{ .object = schemes });
        try root.put(arena, "components", .{ .object = components });
    }

    return std.json.Stringify.valueAlloc(allocator, std.json.Value{ .object = root }, .{
        .whitespace = .indent_2,
    });
}

/// Build an interactive HTML documentation page (Scalar UI) pointing at `docs.openapi_path`.
/// Escapes `docs.title` and `docs.openapi_path` to prevent HTML/attribute XSS injection.
/// Caller owns the returned slice.
pub fn buildDocsHtml(allocator: std.mem.Allocator, docs: config.DocsConfig) ![]u8 {
    const safe_title = try htmlEscape(allocator, docs.title);
    defer allocator.free(safe_title);
    const safe_url = try htmlEscape(allocator, docs.openapi_path);
    defer allocator.free(safe_url);

    return std.fmt.allocPrint(
        allocator,
        \\<!doctype html>
        \\<html lang="en">
        \\<head>
        \\  <meta charset="utf-8" />
        \\  <meta name="viewport" content="width=device-width, initial-scale=1" />
        \\  <title>{s} - API Docs</title>
        \\</head>
        \\<body>
        \\  <script id="api-reference" data-url="{s}"></script>
        \\  <script src="https://cdn.jsdelivr.net/npm/@scalar/api-reference"></script>
        \\</body>
        \\</html>
        \\
    ,
        .{ safe_title, safe_url },
    );
}

fn htmlEscape(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (input) |c| {
        switch (c) {
            '&' => try out.appendSlice(allocator, "&amp;"),
            '<' => try out.appendSlice(allocator, "&lt;"),
            '>' => try out.appendSlice(allocator, "&gt;"),
            '"' => try out.appendSlice(allocator, "&quot;"),
            '\'' => try out.appendSlice(allocator, "&#x27;"),
            else => try out.append(allocator, c),
        }
    }
    return out.toOwnedSlice(allocator);
}

fn collectPaths(
    arena: std.mem.Allocator,
    paths: *std.json.ObjectMap,
    tag_names: *std.ArrayList([]const u8),
    prefix: []const u8,
    inherited_tags: []const []const u8,
    routes: []const router_mod.Route,
) !void {
    for (routes) |route| {
        switch (route) {
            .path => |p| {
                const raw_full = try std.fmt.allocPrint(arena, "{s}{s}", .{ prefix, p.pattern });
                const oa_path = try toOpenApiPath(arena, raw_full);
                const method_key = docs_common.methodLower(p.method, "get");

                var op_tags: std.ArrayList([]const u8) = .empty;
                for (inherited_tags) |t| try addUniqueTag(arena, &op_tags, t);
                if (p.meta.tag) |t| try addUniqueTag(arena, &op_tags, t);
                for (p.meta.tags) |t| try addUniqueTag(arena, &op_tags, t);
                if (op_tags.items.len == 0) {
                    try addUniqueTag(arena, &op_tags, try inferTagFromPath(arena, raw_full));
                }
                for (op_tags.items) |t| try addUniqueTag(arena, tag_names, t);

                const gop = try paths.getOrPut(arena, oa_path);
                if (!gop.found_existing) {
                    gop.value_ptr.* = .{ .object = .empty };
                }

                const op = try buildOperation(arena, p.method, oa_path, p.meta, op_tags.items);
                try gop.value_ptr.object.put(arena, method_key, .{ .object = op });
            },
            .include => |inc| {
                const next = try std.fmt.allocPrint(arena, "{s}{s}", .{ prefix, inc.prefix });
                var next_tags: std.ArrayList([]const u8) = .empty;
                for (inherited_tags) |t| try addUniqueTag(arena, &next_tags, t);
                if (inc.tag) |t| try addUniqueTag(arena, &next_tags, t);
                for (inc.tags) |t| try addUniqueTag(arena, &next_tags, t);
                try collectPaths(arena, paths, tag_names, next, next_tags.items, inc.routes);
            },
        }
    }
}

fn addUniqueTag(arena: std.mem.Allocator, list: *std.ArrayList([]const u8), tag: []const u8) !void {
    for (list.items) |existing| {
        if (std.mem.eql(u8, existing, tag)) return;
    }
    try list.append(arena, tag);
}

fn isVersionSegment(seg: []const u8) bool {
    if (seg.len < 2 or (seg[0] != 'v' and seg[0] != 'V')) return false;
    for (seg[1..]) |c| {
        if (!std.ascii.isDigit(c)) return false;
    }
    return true;
}

/// Derives a clean Title-Case OpenAPI tag from a route path for automatic Scalar sidebar grouping.
/// Skips `api` and `v1`/`v2` prefixes; for multi-tenant paths like `/api/v1/tenants/:slug/projects/:id`,
/// groups under `Projects` instead of piling everything under `Tenants`.
fn inferTagFromPath(arena: std.mem.Allocator, raw_path: []const u8) ![]const u8 {
    var segs: [16][]const u8 = undefined;
    var count: usize = 0;
    var it = std.mem.splitScalar(u8, raw_path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0) continue;
        if (count < segs.len) {
            segs[count] = seg;
            count += 1;
        }
    }

    var idx: usize = 0;
    while (idx < count) : (idx += 1) {
        const s = segs[idx];
        if (std.ascii.eqlIgnoreCase(s, "api") or isVersionSegment(s)) continue;
        break;
    }

    if (idx >= count or segs[idx][0] == ':' or segs[idx][0] == '*') return "General";

    // If `<resource>/:param/<sub_resource>` (e.g. `tenants/:tenant_slug/projects`), group by `<sub_resource>`
    const chosen = if (idx + 2 < count and
        segs[idx + 1][0] == ':' and
        segs[idx + 2][0] != ':' and
        segs[idx + 2][0] != '*')
        segs[idx + 2]
    else
        segs[idx];

    return titleCaseSegment(arena, chosen);
}

fn titleCaseSegment(arena: std.mem.Allocator, seg: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var cap_next = true;
    for (seg) |c| {
        if (c == '-' or c == '_') {
            try out.append(arena, ' ');
            cap_next = true;
        } else {
            try out.append(arena, if (cap_next) std.ascii.toUpper(c) else std.ascii.toLower(c));
            cap_next = false;
        }
    }
    return out.toOwnedSlice(arena);
}

fn buildOperation(
    arena: std.mem.Allocator,
    method: httpz.Method,
    oa_path: []const u8,
    meta: router_mod.RouteMeta,
    tags: []const []const u8,
) !std.json.ObjectMap {
    var op: std.json.ObjectMap = .empty;
    const summary = try std.fmt.allocPrint(arena, "{s} {s}", .{ docs_common.methodUpper(method), oa_path });
    try op.put(arena, "summary", .{ .string = summary });

    var op_tags = std.json.Array.init(arena);
    for (tags) |t| try op_tags.append(.{ .string = t });
    try op.put(arena, "tags", .{ .array = op_tags });

    if (meta.params.len > 0 or meta.query_params.len > 0) {
        var params_arr = std.json.Array.init(arena);
        for (meta.params) |param| {
            var p_obj: std.json.ObjectMap = .empty;
            try p_obj.put(arena, "name", .{ .string = param.name });
            try p_obj.put(arena, "in", .{ .string = "path" });
            try p_obj.put(arena, "required", .{ .bool = true });

            var schema: std.json.ObjectMap = .empty;
            try schema.put(arena, "type", .{ .string = param.schema_type });
            if (param.format) |fmt| {
                try schema.put(arena, "format", .{ .string = fmt });
            }
            try p_obj.put(arena, "schema", .{ .object = schema });
            try params_arr.append(.{ .object = p_obj });
        }
        for (meta.query_params) |qp| {
            var p_obj: std.json.ObjectMap = .empty;
            try p_obj.put(arena, "name", .{ .string = qp.name });
            try p_obj.put(arena, "in", .{ .string = "query" });
            try p_obj.put(arena, "required", .{ .bool = qp.required });

            var schema: std.json.ObjectMap = .empty;
            try schema.put(arena, "type", .{ .string = qp.schema_type });
            if (qp.format) |fmt| {
                try schema.put(arena, "format", .{ .string = fmt });
            }
            try p_obj.put(arena, "schema", .{ .object = schema });
            try params_arr.append(.{ .object = p_obj });
        }
        try op.put(arena, "parameters", .{ .array = params_arr });
    }

    if (meta.body_fields.len > 0) {
        var body_obj: std.json.ObjectMap = .empty;
        try body_obj.put(arena, "required", .{ .bool = true });

        const schema_obj = try buildObjectSchema(arena, meta.body_fields);
        var json_media: std.json.ObjectMap = .empty;
        try json_media.put(arena, "schema", .{ .object = schema_obj });

        var content: std.json.ObjectMap = .empty;
        try content.put(arena, "application/json", .{ .object = json_media });
        try body_obj.put(arena, "content", .{ .object = content });
        try op.put(arena, "requestBody", .{ .object = body_obj });
    }

    if (meta.requires_auth) {
        var sec_arr = std.json.Array.init(arena);
        var sec_item: std.json.ObjectMap = .empty;
        try sec_item.put(arena, "BearerAuth", .{ .array = std.json.Array.init(arena) });
        try sec_arr.append(.{ .object = sec_item });
        try op.put(arena, "security", .{ .array = sec_arr });
    }

    var responses: std.json.ObjectMap = .empty;
    const is_void_resp = if (meta.response) |r| std.mem.eql(u8, r.schema_type, "void") else false;
    if (is_void_resp) {
        try responses.put(arena, "204", .{ .object = try descObj(arena, "No Content") });
    } else {
        const ok_code = if (method == .POST) "201" else "200";
        var ok_resp = try descObj(arena, "Successful Response");
        if (meta.response) |resp_schema| {
            const schema_obj = try buildResponseSchema(arena, resp_schema);
            var json_media: std.json.ObjectMap = .empty;
            try json_media.put(arena, "schema", .{ .object = schema_obj });
            var content: std.json.ObjectMap = .empty;
            try content.put(arena, "application/json", .{ .object = json_media });
            try ok_resp.put(arena, "content", .{ .object = content });
        }
        try responses.put(arena, ok_code, .{ .object = ok_resp });
    }
    if (meta.params.len > 0) {
        try responses.put(arena, "400", .{ .object = try descObj(arena, "Invalid path parameter") });
    }
    if (meta.requires_auth) {
        try responses.put(arena, "401", .{ .object = try descObj(arena, "Unauthorized") });
    }
    if (meta.body_fields.len > 0) {
        try responses.put(arena, "422", .{ .object = try descObj(arena, "Validation Error") });
    }
    try op.put(arena, "responses", .{ .object = responses });

    return op;
}

fn buildResponseSchema(arena: std.mem.Allocator, resp: router_mod.ResponseSchema) !std.json.ObjectMap {
    const item_schema = if (resp.fields.len > 0)
        try buildObjectSchema(arena, resp.fields)
    else blk: {
        var s: std.json.ObjectMap = .empty;
        try s.put(arena, "type", .{ .string = resp.schema_type });
        break :blk s;
    };

    if (resp.is_array) {
        var arr: std.json.ObjectMap = .empty;
        try arr.put(arena, "type", .{ .string = "array" });
        try arr.put(arena, "items", .{ .object = item_schema });
        return arr;
    }
    return item_schema;
}

fn buildObjectSchema(arena: std.mem.Allocator, fields: []const router_mod.FieldSchema) !std.json.ObjectMap {
    var obj: std.json.ObjectMap = .empty;
    try obj.put(arena, "type", .{ .string = "object" });

    var props: std.json.ObjectMap = .empty;
    var req_arr = std.json.Array.init(arena);

    for (fields) |f| {
        const inner_schema = if (f.nested.len > 0)
            try buildObjectSchema(arena, f.nested)
        else blk: {
            var s: std.json.ObjectMap = .empty;
            try s.put(arena, "type", .{ .string = f.schema_type });
            if (f.format) |fmt| try s.put(arena, "format", .{ .string = fmt });
            if (f.min_len) |min_l| try s.put(arena, "minLength", .{ .integer = @intCast(min_l) });
            if (f.max_len) |max_l| try s.put(arena, "maxLength", .{ .integer = @intCast(max_l) });
            break :blk s;
        };

        const f_schema = if (f.is_array) blk: {
            var arr: std.json.ObjectMap = .empty;
            try arr.put(arena, "type", .{ .string = "array" });
            try arr.put(arena, "items", .{ .object = inner_schema });
            break :blk arr;
        } else inner_schema;

        try props.put(arena, f.name, .{ .object = f_schema });
        if (f.required) {
            try req_arr.append(.{ .string = f.name });
        }
    }

    try obj.put(arena, "properties", .{ .object = props });
    if (req_arr.items.len > 0) {
        try obj.put(arena, "required", .{ .array = req_arr });
    }
    return obj;
}

fn descObj(arena: std.mem.Allocator, text: []const u8) !std.json.ObjectMap {
    var obj: std.json.ObjectMap = .empty;
    try obj.put(arena, "description", .{ .string = text });
    return obj;
}

/// Convert `:param` route segments to OpenAPI `{param}` syntax.
pub fn toOpenApiPath(arena: std.mem.Allocator, pattern: []const u8) ![]const u8 {
    if (pattern.len == 0) return "/";
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, pattern, '/');
    var first = true;
    while (it.next()) |seg| {
        if (!first) try out.append(arena, '/');
        first = false;
        if (seg.len > 1 and seg[0] == ':') {
            try out.append(arena, '{');
            try out.appendSlice(arena, seg[1..]);
            try out.append(arena, '}');
        } else {
            try out.appendSlice(arena, seg);
        }
    }
    return try out.toOwnedSlice(arena);
}

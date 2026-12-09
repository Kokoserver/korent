//! Built-in Kora template filters (`| title`, `| escape`, `| urlencode`, `| json`, etc.).
//! Extracted from `expr.zig` for maintainability and O(1) comptime dispatch via
//! `std.StaticStringMap`.
//!
//! Zig 0.16.0 learning references:
//! - `std.StaticStringMap`: comptime perfect/binary-search string-to-enum dispatch
//! - Saturating/checked arithmetic (`std.math.negate`):
//!   https://ziglang.org/documentation/0.16.0/#Integer-Overflow
//!
//! Assumptions & invariants:
//! - All allocations use the per-render arena `allocator`; intermediate slices (such as
//!   `toString` results) are reclaimed when the render arena tears down.
//! - `| safe` and `| escape` / `| e` and `| json` return `.safe_string` so `appendRendered`
//!   does not double-escape them. Note: if embedding `| json` inside an inline `<script>`
//!   tag with untrusted strings containing `</script>`, callers should sanitize or use a JSON endpoint.
//! - `| truncate` and `| reverse` operate on raw UTF-8 bytes, not Unicode scalar codepoints.

const std = @import("std");
const val_mod = @import("value.zig");
const encoding = @import("../core/encoding.zig");

const Value = val_mod.Value;
const CallArgs = val_mod.CallArgs;

pub const FilterError = error{
    InvalidExpression,
    UnsupportedTag,
    OutOfMemory,
};

const FilterKind = enum {
    safe,
    escape,
    title,
    capitalize,
    lower,
    upper,
    trim,
    urlencode,
    default,
    length,
    join,
    replace,
    truncate,
    first,
    last,
    reverse,
    abs,
    int,
    string,
    json,
};

const filter_map = std.StaticStringMap(FilterKind).initComptime(.{
    .{ "safe", .safe },
    .{ "escape", .escape },
    .{ "e", .escape },
    .{ "title", .title },
    .{ "capitalize", .capitalize },
    .{ "lower", .lower },
    .{ "upper", .upper },
    .{ "trim", .trim },
    .{ "urlencode", .urlencode },
    .{ "default", .default },
    .{ "d", .default },
    .{ "length", .length },
    .{ "count", .length },
    .{ "join", .join },
    .{ "replace", .replace },
    .{ "truncate", .truncate },
    .{ "first", .first },
    .{ "last", .last },
    .{ "reverse", .reverse },
    .{ "abs", .abs },
    .{ "int", .int },
    .{ "string", .string },
    .{ "json", .json },
    .{ "tojson", .json },
});

/// Applies a named Kora filter (`| name(args...)`) to `value`.
pub fn applyFilter(allocator: std.mem.Allocator, name: []const u8, value: Value, args: CallArgs) FilterError!Value {
    const kind = filter_map.get(name) orelse return error.UnsupportedTag;
    return switch (kind) {
        .safe => .{ .safe_string = try value.toString(allocator) },
        .escape => blk: {
            var out: std.ArrayList(u8) = .empty;
            try val_mod.appendHtmlEscaped(allocator, &out, try value.toString(allocator));
            break :blk .{ .safe_string = try out.toOwnedSlice(allocator) };
        },
        .title => .{ .string = try titleCase(allocator, try value.toString(allocator)) },
        .capitalize => .{ .string = try capitalize(allocator, try value.toString(allocator)) },
        .lower => blk: {
            const text = try value.toString(allocator);
            const out = try allocator.alloc(u8, text.len);
            for (text, 0..) |c, i| out[i] = std.ascii.toLower(c);
            break :blk .{ .string = out };
        },
        .upper => blk: {
            const text = try value.toString(allocator);
            const out = try allocator.alloc(u8, text.len);
            for (text, 0..) |c, i| out[i] = std.ascii.toUpper(c);
            break :blk .{ .string = out };
        },
        .trim => .{ .string = std.mem.trim(u8, try value.toString(allocator), " \t\r\n") },
        .urlencode => blk: {
            var out: std.ArrayList(u8) = .empty;
            try encoding.appendPercentEncoded(allocator, &out, try value.toString(allocator), true);
            break :blk .{ .string = try out.toOwnedSlice(allocator) };
        },
        .default => blk: {
            const fallback = if (args.positional.len > 0) args.positional[0] else Value{ .string = "" };
            const use_bool = if (args.positional.len > 1) args.positional[1].isTruthy() else false;
            if (value == .null or (use_bool and !value.isTruthy())) break :blk fallback;
            break :blk value;
        },
        .length => .{ .integer = value.length() },
        .join => blk: {
            const sep = if (args.positional.len > 0) try args.positional[0].toString(allocator) else "";
            switch (value) {
                .list => |items| {
                    var out: std.ArrayList(u8) = .empty;
                    for (items, 0..) |item, i| {
                        if (i > 0) try out.appendSlice(allocator, sep);
                        try out.appendSlice(allocator, try item.toString(allocator));
                    }
                    break :blk .{ .string = try out.toOwnedSlice(allocator) };
                },
                else => break :blk .{ .string = try value.toString(allocator) },
            }
        },
        .replace => blk: {
            if (args.positional.len < 2) return error.InvalidExpression;
            const text = try value.toString(allocator);
            const old_s = try args.positional[0].toString(allocator);
            const new_s = try args.positional[1].toString(allocator);
            if (old_s.len == 0) break :blk .{ .string = text };
            break :blk .{ .string = try std.mem.replaceOwned(u8, allocator, text, old_s, new_s) };
        },
        .truncate => blk: {
            const limit: usize = if (args.positional.len > 0 and args.positional[0] == .integer and args.positional[0].integer >= 0)
                @intCast(args.positional[0].integer)
            else
                255;
            const suffix = if (args.positional.len > 1) try args.positional[1].toString(allocator) else "...";
            const text = try value.toString(allocator);
            if (text.len <= limit) break :blk .{ .string = text };
            const cut = if (limit > suffix.len) limit - suffix.len else 0;
            break :blk .{ .string = try std.fmt.allocPrint(allocator, "{s}{s}", .{ text[0..cut], suffix }) };
        },
        .first => value.getIndex(0) orelse .null,
        .last => value.getIndex(-1) orelse .null,
        .reverse => switch (value) {
            .list => |items| blk: {
                const rev = try allocator.alloc(Value, items.len);
                for (items, 0..) |item, i| rev[items.len - 1 - i] = item;
                break :blk .{ .list = rev };
            },
            .string, .safe_string => |text| blk: {
                const rev = try allocator.alloc(u8, text.len);
                for (text, 0..) |c, i| rev[text.len - 1 - i] = c;
                break :blk .{ .string = rev };
            },
            else => value,
        },
        .abs => switch (value) {
            .integer => |n| if (n < 0) .{ .integer = std.math.negate(n) catch return error.InvalidExpression } else .{ .integer = n },
            .float => |f| .{ .float = @abs(f) },
            else => error.InvalidExpression,
        },
        .int => switch (value) {
            .integer => value,
            .float => |f| .{ .integer = floatToI64(f) },
            .boolean => |b| .{ .integer = if (b) 1 else 0 },
            .string, .safe_string => |s| .{ .integer = std.fmt.parseInt(i64, std.mem.trim(u8, s, " \t"), 10) catch 0 },
            else => .{ .integer = 0 },
        },
        .string => .{ .string = try value.toString(allocator) },
        .json => .{ .safe_string = try value.toJson(allocator) },
    };
}

fn floatToI64(f: f64) i64 {
    if (!std.math.isFinite(f)) return 0;
    const min_f: f64 = @floatFromInt(std.math.minInt(i64));
    const max_f: f64 = 9223372036854774784.0; // largest f64 strictly <= maxInt(i64)
    if (f < min_f or f > max_f) return 0;
    return @intFromFloat(f);
}

fn titleCase(allocator: std.mem.Allocator, text: []const u8) FilterError![]const u8 {
    const out = try allocator.alloc(u8, text.len);
    var start_of_word = true;
    for (text, 0..) |c, i| {
        if (std.ascii.isAlphanumeric(c)) {
            out[i] = if (start_of_word) std.ascii.toUpper(c) else std.ascii.toLower(c);
            start_of_word = false;
        } else {
            out[i] = c;
            start_of_word = true;
        }
    }
    return out;
}

fn capitalize(allocator: std.mem.Allocator, text: []const u8) FilterError![]const u8 {
    const out = try allocator.alloc(u8, text.len);
    for (text, 0..) |c, i| {
        out[i] = if (i == 0) std.ascii.toUpper(c) else std.ascii.toLower(c);
    }
    return out;
}

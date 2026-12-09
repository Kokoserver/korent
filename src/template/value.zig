//! Dynamic template value representation and recursive Zig-to-Value coercion.
//! Supports primitives, optionals, slices/arrays, nested structs, Korent DB/validation
//! field wrappers (`.value`), `korent.Uuid`, enums, and safe (pre-escaped) HTML strings.
//!
//! Contributor notes:
//! - **XSS safety**: `.string` values are always HTML-escaped when rendered via
//!   `appendRendered`, whereas `.safe_string` values (from `| safe`, `| escape`, or
//!   trusted helpers) are emitted verbatim.
//! - **Chunked escaping**: Both `appendHtmlEscaped` and `appendJson` scan for the next
//!   special byte and copy safe runs in bulk (`appendSlice`) rather than byte-by-byte,
//!   so plain strings copy with a single `memcpy`.

const std = @import("std");
const Uuid = @import("../types/uuid.zig").Uuid;

pub const Field = struct {
    key: []const u8,
    value: Value,
};

pub const Value = union(enum) {
    null,
    string: []const u8,
    /// Pre-escaped / trusted HTML string (produced by `| safe`, `| escape`, or helpers).
    safe_string: []const u8,
    integer: i64,
    float: f64,
    boolean: bool,
    list: []const Value,
    object: []const Field,

    /// Converts any Zig value (primitives, structs, nested structs, slices, optionals,
    /// Korent field wrappers, `Uuid`, enums) into a `Value` allocated in `allocator`.
    pub fn from(allocator: std.mem.Allocator, input: anytype) std.mem.Allocator.Error!Value {
        const T = @TypeOf(input);
        if (T == Value) return input;
        if (T == Uuid) {
            var buf: [36]u8 = undefined;
            const text = input.toString(&buf);
            return .{ .string = try allocator.dupe(u8, text) };
        }

        return switch (@typeInfo(T)) {
            .null, .void => .null,
            .optional => if (input) |inner| try from(allocator, inner) else .null,
            .bool => .{ .boolean = input },
            .int, .comptime_int => .{ .integer = @intCast(input) },
            .float, .comptime_float => .{ .float = @floatCast(input) },
            .@"enum", .enum_literal => .{ .string = @tagName(input) },
            .pointer => |ptr| switch (ptr.size) {
                .slice => blk: {
                    if (ptr.child == u8) break :blk .{ .string = input };
                    const items = try allocator.alloc(Value, input.len);
                    for (input, 0..) |elem, i| {
                        items[i] = try from(allocator, elem);
                    }
                    break :blk .{ .list = items };
                },
                .one => switch (@typeInfo(ptr.child)) {
                    .array => |arr| blk: {
                        if (arr.child == u8) break :blk .{ .string = input[0..] };
                        const items = try allocator.alloc(Value, arr.len);
                        for (input.*, 0..) |elem, i| {
                            items[i] = try from(allocator, elem);
                        }
                        break :blk .{ .list = items };
                    },
                    else => try from(allocator, input.*),
                },
                else => .null,
            },
            .array => |arr| blk: {
                if (arr.child == u8) break :blk .{ .string = try allocator.dupe(u8, &input) };
                const items = try allocator.alloc(Value, arr.len);
                for (input, 0..) |elem, i| {
                    items[i] = try from(allocator, elem);
                }
                break :blk .{ .list = items };
            },
            .@"struct" => |info| blk: {
                // Unwrap Korent DB / validation field wrappers (e.g. CharField, EmailField, IntField, UuidField).
                if (@hasDecl(T, "is_db_field") or @hasDecl(T, "is_validated_field")) {
                    break :blk try from(allocator, input.value);
                }
                if (info.is_tuple) {
                    const items = try allocator.alloc(Value, info.fields.len);
                    inline for (info.fields, 0..) |f, i| {
                        items[i] = try from(allocator, @field(input, f.name));
                    }
                    break :blk .{ .list = items };
                }
                const fields = try allocator.alloc(Field, info.fields.len);
                inline for (info.fields, 0..) |f, i| {
                    fields[i] = .{
                        .key = f.name,
                        .value = try from(allocator, @field(input, f.name)),
                    };
                }
                break :blk .{ .object = fields };
            },
            else => .null,
        };
    }

    /// Converts any Zig struct into a template `Value`, automatically omitting any field
    /// listed in `pub const hidden` (e.g. `password_hash`) so secrets never leak to HTML.
    pub fn fromPublic(allocator: std.mem.Allocator, input: anytype) std.mem.Allocator.Error!Value {
        const T = @TypeOf(input);
        if (@typeInfo(T) != .@"struct" or !@hasDecl(T, "hidden")) {
            return from(allocator, input);
        }
        const info = @typeInfo(T).@"struct";
        var list: std.ArrayList(Field) = .empty;
        inline for (info.fields) |f| {
            const is_hidden = comptime blk: {
                for (T.hidden) |h| {
                    if (std.mem.eql(u8, h, f.name)) break :blk true;
                }
                break :blk false;
            };
            if (!is_hidden) {
                try list.append(allocator, .{
                    .key = f.name,
                    .value = try fromPublic(allocator, @field(input, f.name)),
                });
            }
        }
        return .{ .object = try list.toOwnedSlice(allocator) };
    }

    /// Looks up a field by name on an `.object` value.
    pub fn getField(self: Value, key: []const u8) ?Value {
        return switch (self) {
            .object => |fields| {
                for (fields) |f| {
                    if (std.mem.eql(u8, f.key, key)) return f.value;
                }
                return null;
            },
            else => null,
        };
    }

    /// Looks up an item by index (supports negative indices like `-1`).
    pub fn getIndex(self: Value, idx: i64) ?Value {
        return switch (self) {
            .list => |items| {
                const len: i64 = @intCast(items.len);
                const resolved = if (idx < 0) len + idx else idx;
                if (resolved < 0 or resolved >= len) return null;
                return items[@intCast(resolved)];
            },
            .string, .safe_string => |text| {
                const len: i64 = @intCast(text.len);
                const resolved = if (idx < 0) len + idx else idx;
                if (resolved < 0 or resolved >= len) return null;
                const pos: usize = @intCast(resolved);
                return .{ .string = text[pos .. pos + 1] };
            },
            else => null,
        };
    }

    pub fn isTruthy(self: Value) bool {
        return switch (self) {
            .null => false,
            .string, .safe_string => |text| text.len > 0,
            .integer => |n| n != 0,
            .float => |f| f != 0.0 and !std.math.isNan(f),
            .boolean => |b| b,
            .list => |items| items.len > 0,
            .object => |fields| fields.len > 0,
        };
    }

    pub fn length(self: Value) i64 {
        return switch (self) {
            .null => 0,
            .string, .safe_string => |text| @intCast(text.len),
            .list => |items| @intCast(items.len),
            .object => |fields| @intCast(fields.len),
            else => 0,
        };
    }

    pub fn asFloat(self: Value) ?f64 {
        return switch (self) {
            .integer => |n| @floatFromInt(n),
            .float => |f| f,
            else => null,
        };
    }

    pub fn rawString(self: Value) ?[]const u8 {
        return switch (self) {
            .string, .safe_string => |s| s,
            else => null,
        };
    }

    pub fn toString(self: Value, allocator: std.mem.Allocator) std.mem.Allocator.Error![]const u8 {
        return switch (self) {
            .null => "",
            .string, .safe_string => |text| text,
            .integer => |n| std.fmt.allocPrint(allocator, "{d}", .{n}),
            .float => |f| std.fmt.allocPrint(allocator, "{d}", .{f}),
            .boolean => |b| if (b) "true" else "false",
            .list, .object => toJson(self, allocator),
        };
    }

    pub fn toJson(self: Value, allocator: std.mem.Allocator) std.mem.Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        try appendJson(allocator, &out, self);
        return out.toOwnedSlice(allocator);
    }

    pub fn eql(left: Value, right: Value) bool {
        if (left.rawString()) |a| {
            if (right.rawString()) |b| return std.mem.eql(u8, a, b);
            return false;
        }
        return switch (left) {
            .null => right == .null,
            .integer => |a| switch (right) {
                .integer => |b| a == b,
                .float => |b| @as(f64, @floatFromInt(a)) == b,
                else => false,
            },
            .float => |a| switch (right) {
                .float => |b| a == b,
                .integer => |b| a == @as(f64, @floatFromInt(b)),
                else => false,
            },
            .boolean => |a| switch (right) {
                .boolean => |b| a == b,
                else => false,
            },
            .list => |a| switch (right) {
                .list => |b| {
                    if (a.len != b.len) return false;
                    for (a, b) |x, y| {
                        if (!eql(x, y)) return false;
                    }
                    return true;
                },
                else => false,
            },
            else => false,
        };
    }

    pub fn compare(left: Value, right: Value) ?std.math.Order {
        if (left.rawString()) |a| {
            if (right.rawString()) |b| return std.mem.order(u8, a, b);
            return null;
        }
        return switch (left) {
            .integer => |a| switch (right) {
                .integer => |b| std.math.order(a, b),
                .float => |b| std.math.order(@as(f64, @floatFromInt(a)), b),
                else => null,
            },
            .float => |a| switch (right) {
                .float => |b| std.math.order(a, b),
                .integer => |b| std.math.order(a, @as(f64, @floatFromInt(b))),
                else => null,
            },
            else => null,
        };
    }

    pub fn contains(haystack: Value, needle: Value) bool {
        return switch (haystack) {
            .string, .safe_string => |s| {
                const n = needle.rawString() orelse return false;
                return std.mem.indexOf(u8, s, n) != null;
            },
            .list => |items| {
                for (items) |item| {
                    if (eql(item, needle)) return true;
                }
                return false;
            },
            .object => |fields| {
                const k = needle.rawString() orelse return false;
                for (fields) |f| {
                    if (std.mem.eql(u8, f.key, k)) return true;
                }
                return false;
            },
            else => false,
        };
    }
};

/// Writes a `Value` to `out`, HTML-escaping `.string` values while emitting trusted
/// `.safe_string` values verbatim (produced by `| safe`, `| escape`, or helpers).
pub fn appendRendered(allocator: std.mem.Allocator, out: *std.ArrayList(u8), value: Value) std.mem.Allocator.Error!void {
    switch (value) {
        .null => {},
        .string => |text| try appendHtmlEscaped(allocator, out, text),
        .safe_string => |text| try out.appendSlice(allocator, text),
        .integer => |n| {
            var buf: [32]u8 = undefined;
            const text = std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable;
            try out.appendSlice(allocator, text);
        },
        .float => |f| {
            var buf: [64]u8 = undefined;
            if (std.fmt.bufPrint(&buf, "{d}", .{f})) |text| {
                try out.appendSlice(allocator, text);
            } else |_| {
                const text = try std.fmt.allocPrint(allocator, "{d}", .{f});
                try out.appendSlice(allocator, text);
            }
        },
        .boolean => |b| try out.appendSlice(allocator, if (b) "true" else "false"),
        .list, .object => {
            const json = try value.toJson(allocator);
            try appendHtmlEscaped(allocator, out, json);
        },
    }
}

/// Escapes `&`, `<`, `>`, `"`, and `'` for safe HTML interpolation.
/// Scans in chunks so strings without special characters are copied in one `appendSlice`.
pub fn appendHtmlEscaped(allocator: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) std.mem.Allocator.Error!void {
    if (text.len == 0) return;
    try out.ensureUnusedCapacity(allocator, text.len);

    var chunk_start: usize = 0;
    for (text, 0..) |c, i| {
        const replacement: ?[]const u8 = switch (c) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            '"' => "&#34;",
            '\'' => "&#39;",
            else => null,
        };
        if (replacement) |rep| {
            if (i > chunk_start) {
                try out.appendSlice(allocator, text[chunk_start..i]);
            }
            try out.appendSlice(allocator, rep);
            chunk_start = i + 1;
        }
    }
    if (chunk_start < text.len) {
        try out.appendSlice(allocator, text[chunk_start..]);
    }
}

fn appendJson(allocator: std.mem.Allocator, out: *std.ArrayList(u8), value: Value) std.mem.Allocator.Error!void {
    switch (value) {
        .null => try out.appendSlice(allocator, "null"),
        .boolean => |b| try out.appendSlice(allocator, if (b) "true" else "false"),
        .integer => |n| {
            var buf: [32]u8 = undefined;
            const s = std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable;
            try out.appendSlice(allocator, s);
        },
        .float => |f| {
            var buf: [64]u8 = undefined;
            if (std.fmt.bufPrint(&buf, "{d}", .{f})) |s| {
                try out.appendSlice(allocator, s);
            } else |_| {
                const s = try std.fmt.allocPrint(allocator, "{d}", .{f});
                try out.appendSlice(allocator, s);
            }
        },
        .string, .safe_string => |s| {
            try out.ensureUnusedCapacity(allocator, s.len + 2);
            try out.append(allocator, '"');
            var chunk_start: usize = 0;
            for (s, 0..) |c, i| {
                const replacement: ?[]const u8 = switch (c) {
                    '"' => "\\\"",
                    '\\' => "\\\\",
                    '\n' => "\\n",
                    '\r' => "\\r",
                    '\t' => "\\t",
                    else => null,
                };
                if (replacement) |rep| {
                    if (i > chunk_start) {
                        try out.appendSlice(allocator, s[chunk_start..i]);
                    }
                    try out.appendSlice(allocator, rep);
                    chunk_start = i + 1;
                }
            }
            if (chunk_start < s.len) {
                try out.appendSlice(allocator, s[chunk_start..]);
            }
            try out.append(allocator, '"');
        },
        .list => |items| {
            try out.append(allocator, '[');
            for (items, 0..) |item, i| {
                if (i > 0) try out.append(allocator, ',');
                try appendJson(allocator, out, item);
            }
            try out.append(allocator, ']');
        },
        .object => |fields| {
            try out.append(allocator, '{');
            for (fields, 0..) |f, i| {
                if (i > 0) try out.append(allocator, ',');
                try appendJson(allocator, out, .{ .string = f.key });
                try out.append(allocator, ':');
                try appendJson(allocator, out, f.value);
            }
            try out.append(allocator, '}');
        },
    }
}

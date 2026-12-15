//! Dynamic template value representation and recursive Zig-to-Value coercion.
//! Supports primitives, optionals, slices/arrays, nested structs, Korent DB/validation
//! field wrappers (`.value`), `korent.Uuid`, enums, and safe (pre-escaped) HTML strings.
//!
//! Zig 0.17.0 learning references:
//! - Tagged unions (`union(enum)`): https://ziglang.org/documentation/0.17.0/#Tagged-union
//! - Compile-time type reflection (`@typeInfo`): https://ziglang.org/documentation/0.17.0/#Type-Reflection
//! - Switch expressions: https://ziglang.org/documentation/0.17.0/#switch
//!
//! Assumptions & invariants:
//! - **XSS safety**: `.string` values are always HTML-escaped when rendered via
//!   `appendRendered`, whereas `.safe_string` values (from `| safe`, `| escape`, or
//!   trusted helpers) are emitted verbatim. `{! ... !}` invokes `appendRaw`, which emits
//!   `.string` verbatim without HTML escaping.
//! - **Arena allocator contract**: `Value.from`, `Value.fromPublic`, `toString`, `toJson`,
//!   `appendRendered`, and `appendRaw` allocate into the per-render arena and do not free
//!   intermediate allocations individually.
//! - **Privacy (`fromPublic`)**: Recursively strips any field listed in `pub const hidden`
//!   (and runtime `__korent_hidden_fields` from `ModelRegistry.load`) across nested structs,
//!   optionals, slices, and arrays.
//! - **Unsupported types**: `Value.from` coerces unions (other than `Value`), many-item/C
//!   pointers, and opaque types to `.null`.

const std = @import("std");
const Uuid = @import("../types/uuid.zig").Uuid;
const encoding = @import("../core/encoding.zig");

pub const Field = struct {
    key: []const u8,
    value: Value,
};

pub const KwArg = struct {
    name: []const u8,
    value: Value,
};

pub const CallArgs = struct {
    positional: []const Value = &.{},
    kwargs: []const KwArg = &.{},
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
        return convertZigValue(allocator, input, false);
    }

    /// Converts any Zig value into a template `Value`, recursively omitting any field
    /// listed in `pub const hidden` (e.g. `password_hash`) so secrets never leak to HTML.
    pub fn fromPublic(allocator: std.mem.Allocator, input: anytype) std.mem.Allocator.Error!Value {
        return convertZigValue(allocator, input, true);
    }

    fn convertZigValue(
        allocator: std.mem.Allocator,
        input: anytype,
        comptime strip_hidden: bool,
    ) std.mem.Allocator.Error!Value {
        const T = @TypeOf(input);
        if (T == Value) return input;
        if (T == Uuid) {
            var buf: [36]u8 = undefined;
            const text = input.toString(&buf);
            return .{ .string = try allocator.dupe(u8, text) };
        }

        return switch (@typeInfo(T)) {
            .null, .void => .null,
            .optional => if (input) |inner| try convertZigValue(allocator, inner, strip_hidden) else .null,
            .bool => .{ .boolean = input },
            .int, .comptime_int => .{ .integer = @intCast(input) },
            .float, .comptime_float => .{ .float = @floatCast(input) },
            .@"enum", .enum_literal => .{ .string = @tagName(input) },
            .pointer => |ptr| switch (ptr.size) {
                .slice => blk: {
                    if (ptr.child == u8) break :blk .{ .string = input };
                    const items = try allocator.alloc(Value, input.len);
                    for (input, 0..) |elem, i| {
                        items[i] = try convertZigValue(allocator, elem, strip_hidden);
                    }
                    break :blk .{ .list = items };
                },
                .one => switch (@typeInfo(ptr.child)) {
                    .array => |arr| blk: {
                        if (arr.child == u8) break :blk .{ .string = input[0..] };
                        const items = try allocator.alloc(Value, arr.len);
                        for (input.*, 0..) |elem, i| {
                            items[i] = try convertZigValue(allocator, elem, strip_hidden);
                        }
                        break :blk .{ .list = items };
                    },
                    else => try convertZigValue(allocator, input.*, strip_hidden),
                },
                else => .null,
            },
            .array => |arr| blk: {
                if (arr.child == u8) break :blk .{ .string = try allocator.dupe(u8, &input) };
                const items = try allocator.alloc(Value, arr.len);
                for (input, 0..) |elem, i| {
                    items[i] = try convertZigValue(allocator, elem, strip_hidden);
                }
                break :blk .{ .list = items };
            },
            .@"struct" => |info| blk: {
                // Unwrap Korent DB / validation field wrappers (e.g. CharField, EmailField, IntField, UuidField).
                if (@hasDecl(T, "is_db_field") or @hasDecl(T, "is_validated_field")) {
                    break :blk try convertZigValue(allocator, input.value, strip_hidden);
                }
                if (info.is_tuple) {
                    const items = try allocator.alloc(Value, info.field_names.len);
                    inline for (info.field_names, 0..) |field_name, i| {
                        items[i] = try convertZigValue(allocator, @field(input, field_name), strip_hidden);
                    }
                    break :blk .{ .list = items };
                }

                if (comptime strip_hidden and @hasField(T, "__korent_hidden_fields")) {
                    var list: std.ArrayList(Field) = .empty;
                    try list.ensureTotalCapacity(allocator, info.field_names.len);
                    inline for (info.field_names) |field_name| {
                        if (comptime !std.mem.eql(u8, field_name, "__korent_hidden_fields") and !isComptimeHidden(T, field_name)) {
                            if (!isRuntimeHidden(input, field_name)) {
                                try list.append(allocator, .{
                                    .key = field_name,
                                    .value = try convertZigValue(allocator, @field(input, field_name), true),
                                });
                            }
                        }
                    }
                    break :blk .{ .object = try list.toOwnedSlice(allocator) };
                }

                const visible_count = comptime countVisibleFields(T, strip_hidden);
                const fields = try allocator.alloc(Field, visible_count);
                comptime var out_idx: usize = 0;
                inline for (info.field_names) |field_name| {
                    if (comptime !strip_hidden or (!std.mem.eql(u8, field_name, "__korent_hidden_fields") and !isComptimeHidden(T, field_name))) {
                        fields[out_idx] = .{
                            .key = field_name,
                            .value = try convertZigValue(allocator, @field(input, field_name), strip_hidden),
                        };
                        out_idx += 1;
                    }
                }
                break :blk .{ .object = fields };
            },
            else => .null,
        };
    }

    fn isComptimeHidden(comptime T: type, comptime field_name: []const u8) bool {
        if (!@hasDecl(T, "hidden")) return false;
        for (T.hidden) |h| {
            if (std.mem.eql(u8, h, field_name)) return true;
        }
        return false;
    }

    fn isRuntimeHidden(input: anytype, comptime field_name: []const u8) bool {
        for (@field(input, "__korent_hidden_fields")) |h| {
            if (std.mem.eql(u8, h, field_name)) return true;
        }
        return false;
    }

    fn countVisibleFields(comptime T: type, comptime strip_hidden: bool) usize {
        const info = @typeInfo(T).@"struct";
        if (!strip_hidden) return info.field_names.len;
        var n: usize = 0;
        for (info.field_names) |field_name| {
            if (!std.mem.eql(u8, field_name, "__korent_hidden_fields") and !isComptimeHidden(T, field_name)) {
                n += 1;
            }
        }
        return n;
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
            .object => |a| switch (right) {
                .object => |b| {
                    if (a.len != b.len) return false;
                    for (a) |fa| {
                        const fb = right.getField(fa.key) orelse return false;
                        if (!eql(fa.value, fb)) return false;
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

fn appendFloat(allocator: std.mem.Allocator, out: *std.ArrayList(u8), f: f64) std.mem.Allocator.Error!void {
    var buf: [64]u8 = undefined;
    if (std.fmt.bufPrint(&buf, "{d}", .{f})) |text| {
        try out.appendSlice(allocator, text);
    } else |_| {
        const text = try std.fmt.allocPrint(allocator, "{d}", .{f});
        try out.appendSlice(allocator, text);
    }
}

/// Writes a `Value` to `out`, HTML-escaping `.string` values while emitting trusted
/// `.safe_string` values verbatim (produced by `| safe`, `| escape`, or helpers).
pub fn appendRendered(allocator: std.mem.Allocator, out: *std.ArrayList(u8), value: Value) std.mem.Allocator.Error!void {
    switch (value) {
        .null => {},
        .string => |text| try appendHtmlEscaped(allocator, out, text),
        .safe_string => |text| try out.appendSlice(allocator, text),
        .integer => |n| {
            var buf: [21]u8 = undefined;
            try out.appendSlice(allocator, encoding.formatIntBuf(&buf, n));
        },
        .float => |f| try appendFloat(allocator, out, f),
        .boolean => |b| try out.appendSlice(allocator, if (b) "true" else "false"),
        .list, .object => {
            const json = try value.toJson(allocator);
            try appendHtmlEscaped(allocator, out, json);
        },
    }
}

/// Writes a `Value` to `out` verbatim without HTML escaping (used by `{! ... !}`).
/// Avoids intermediate heap allocations for integers, floats, booleans, lists, and objects.
pub fn appendRaw(allocator: std.mem.Allocator, out: *std.ArrayList(u8), value: Value) std.mem.Allocator.Error!void {
    switch (value) {
        .null => {},
        .string, .safe_string => |text| try out.appendSlice(allocator, text),
        .integer => |n| {
            var buf: [21]u8 = undefined;
            try out.appendSlice(allocator, encoding.formatIntBuf(&buf, n));
        },
        .float => |f| try appendFloat(allocator, out, f),
        .boolean => |b| try out.appendSlice(allocator, if (b) "true" else "false"),
        .list, .object => try appendJson(allocator, out, value),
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

/// Serializes `value` as RFC 8259 JSON into `out`, escaping quotes, backslashes, and
/// ASCII control bytes `< 0x20`, and mapping non-finite floats (`NaN`, `Inf`) to `null`.
pub fn appendJson(allocator: std.mem.Allocator, out: *std.ArrayList(u8), value: Value) std.mem.Allocator.Error!void {
    switch (value) {
        .null => try out.appendSlice(allocator, "null"),
        .boolean => |b| try out.appendSlice(allocator, if (b) "true" else "false"),
        .integer => |n| {
            var buf: [21]u8 = undefined;
            try out.appendSlice(allocator, encoding.formatIntBuf(&buf, n));
        },
        .float => |f| {
            if (std.math.isNan(f) or std.math.isInf(f)) {
                try out.appendSlice(allocator, "null");
            } else {
                try appendFloat(allocator, out, f);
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
                } else if (c < 0x20) {
                    if (i > chunk_start) {
                        try out.appendSlice(allocator, s[chunk_start..i]);
                    }
                    const hex = encoding.hex_pairs_lower[c];
                    try out.appendSlice(allocator, &.{ '\\', 'u', '0', '0', hex[0], hex[1] });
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

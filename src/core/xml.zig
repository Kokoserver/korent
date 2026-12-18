//! Pure-Zig comptime XML serializer for Korent API responses (`ctx.xml`, `ctx.xmlStatus`, `ctx.negotiate`).
//!
//! Serializes Zig structs, slices, arrays, optionals, primitives, enums, and `korent.Uuid`
//! into well-formed UTF-8 XML (`<?xml version="1.0" encoding="UTF-8"?>`), automatically
//! escaping XML special characters and stripping any `pub const hidden` fields.

const std = @import("std");
const Uuid = @import("../types/uuid.zig").Uuid;

/// Writes `text` to `out`, escaping `&`, `<`, `>`, `"`, and `'`.
pub fn appendEscaped(allocator: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    for (text) |ch| {
        switch (ch) {
            '&' => try out.appendSlice(allocator, "&amp;"),
            '<' => try out.appendSlice(allocator, "&lt;"),
            '>' => try out.appendSlice(allocator, "&gt;"),
            '"' => try out.appendSlice(allocator, "&quot;"),
            '\'' => try out.appendSlice(allocator, "&apos;"),
            else => try out.append(allocator, ch),
        }
    }
}

/// Returns an XML-escaped copy of `text` owned by `allocator`.
pub fn escape(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, text.len);
    try appendEscaped(allocator, &out, text);
    return out.toOwnedSlice(allocator);
}

fn isHiddenField(comptime T: type, comptime field_name: []const u8) bool {
    if (!@hasDecl(T, "hidden")) return false;
    inline for (T.hidden) |h| {
        if (std.mem.eql(u8, h, field_name)) return true;
    }
    return false;
}

fn isStringType(comptime T: type) bool {
    const info = @typeInfo(T);
    return switch (info) {
        .pointer => |ptr| switch (ptr.size) {
            .slice => ptr.child == u8,
            .one => switch (@typeInfo(ptr.child)) {
                .array => |arr| arr.child == u8,
                else => false,
            },
            else => false,
        },
        else => false,
    };
}

fn writeOpenTag(allocator: std.mem.Allocator, out: *std.ArrayList(u8), tag: []const u8) !void {
    try out.append(allocator, '<');
    try out.appendSlice(allocator, tag);
    try out.append(allocator, '>');
}

fn writeCloseTag(allocator: std.mem.Allocator, out: *std.ArrayList(u8), tag: []const u8) !void {
    try out.appendSlice(allocator, "</");
    try out.appendSlice(allocator, tag);
    try out.append(allocator, '>');
}

fn writeElement(allocator: std.mem.Allocator, out: *std.ArrayList(u8), tag: []const u8, value: anytype) !void {
    const T = @TypeOf(value);

    if (T == Uuid) {
        try writeOpenTag(allocator, out, tag);
        const formatted = value.toString();
        try out.appendSlice(allocator, &formatted);
        try writeCloseTag(allocator, out, tag);
        return;
    }

    if (comptime isStringType(T)) {
        try writeOpenTag(allocator, out, tag);
        const s: []const u8 = value;
        try appendEscaped(allocator, out, s);
        try writeCloseTag(allocator, out, tag);
        return;
    }

    switch (@typeInfo(T)) {
        .optional => {
            if (value) |inner| {
                try writeElement(allocator, out, tag, inner);
            }
        },
        .bool => {
            try writeOpenTag(allocator, out, tag);
            try out.appendSlice(allocator, if (value) "true" else "false");
            try writeCloseTag(allocator, out, tag);
        },
        .int, .comptime_int => {
            try writeOpenTag(allocator, out, tag);
            var buf: [48]u8 = undefined;
            const s = std.fmt.bufPrint(&buf, "{d}", .{value}) catch unreachable;
            try out.appendSlice(allocator, s);
            try writeCloseTag(allocator, out, tag);
        },
        .float, .comptime_float => {
            try writeOpenTag(allocator, out, tag);
            var buf: [64]u8 = undefined;
            const s = std.fmt.bufPrint(&buf, "{d}", .{value}) catch unreachable;
            try out.appendSlice(allocator, s);
            try writeCloseTag(allocator, out, tag);
        },
        .@"enum" => {
            try writeOpenTag(allocator, out, tag);
            try appendEscaped(allocator, out, @tagName(value));
            try writeCloseTag(allocator, out, tag);
        },
        .null => {},
        .pointer => |ptr| switch (ptr.size) {
            .slice => {
                try writeOpenTag(allocator, out, tag);
                for (value) |item| {
                    try writeElement(allocator, out, "item", item);
                }
                try writeCloseTag(allocator, out, tag);
            },
            .one => try writeElement(allocator, out, tag, value.*),
            else => @compileError("Unsupported pointer type for XML serialization: " ++ @typeName(T)),
        },
        .array => |arr| {
            if (arr.child == u8) {
                try writeOpenTag(allocator, out, tag);
                try appendEscaped(allocator, out, &value);
                try writeCloseTag(allocator, out, tag);
            } else {
                try writeOpenTag(allocator, out, tag);
                for (value) |item| {
                    try writeElement(allocator, out, "item", item);
                }
                try writeCloseTag(allocator, out, tag);
            }
        },
        .@"struct" => |info| {
            // Unwrap Korent validation/model field wrappers that expose `.value` and `korent_field_marker` or single `.value`
            if (@hasDecl(T, "is_korent_field") and @hasField(T, "value")) {
                try writeElement(allocator, out, tag, value.value);
                return;
            }
            try writeOpenTag(allocator, out, tag);
            inline for (info.field_names) |field_name| {
                if (comptime isHiddenField(T, field_name)) continue;
                try writeElement(allocator, out, field_name, @field(value, field_name));
            }
            try writeCloseTag(allocator, out, tag);
        },
        .@"union" => |u| {
            if (u.tag != null) {
                switch (value) {
                    inline else => |payload, active_tag| {
                        try writeOpenTag(allocator, out, tag);
                        try writeElement(allocator, out, @tagName(active_tag), payload);
                        try writeCloseTag(allocator, out, tag);
                    },
                }
            } else {
                @compileError("Untagged unions cannot be serialized to XML: " ++ @typeName(T));
            }
        },
        else => @compileError("Unsupported type for XML serialization: " ++ @typeName(T)),
    }
}

/// Serializes `value` into a UTF-8 XML document wrapped in `<root_tag>...</root_tag>`
/// with an `<?xml version="1.0" encoding="UTF-8"?>` header.
///
/// Automatically strips any fields listed in `pub const hidden` and escapes XML entities.
pub fn stringify(allocator: std.mem.Allocator, root_tag: []const u8, value: anytype) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, 128);
    try out.appendSlice(allocator, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>");
    try writeElement(allocator, &out, root_tag, value);
    return out.toOwnedSlice(allocator);
}

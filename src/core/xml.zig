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

// ============================================================================
// Pure-Zig XML Deserializer (`xml.parse`, `korent.XmlBody(T)`, `ctx.parseXml(T)`)
// ============================================================================

pub const ParseError = error{
    InvalidXml,
    MissingXmlField,
    InvalidXmlValue,
    OutOfMemory,
};

/// Unescapes standard XML entities (`&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`, `&#N;`, `&#xH;`).
pub fn unescape(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, text.len);

    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '&') {
            if (std.mem.indexOfScalarPos(u8, text, i + 1, ';')) |semi| {
                const ent = text[i + 1 .. semi];
                if (std.mem.eql(u8, ent, "amp")) {
                    try out.append(allocator, '&');
                    i = semi + 1;
                    continue;
                } else if (std.mem.eql(u8, ent, "lt")) {
                    try out.append(allocator, '<');
                    i = semi + 1;
                    continue;
                } else if (std.mem.eql(u8, ent, "gt")) {
                    try out.append(allocator, '>');
                    i = semi + 1;
                    continue;
                } else if (std.mem.eql(u8, ent, "quot")) {
                    try out.append(allocator, '"');
                    i = semi + 1;
                    continue;
                } else if (std.mem.eql(u8, ent, "apos")) {
                    try out.append(allocator, '\'');
                    i = semi + 1;
                    continue;
                } else if (ent.len >= 2 and ent[0] == '#') {
                    const cp: ?u21 = if (ent.len >= 3 and (ent[1] == 'x' or ent[1] == 'X'))
                        std.fmt.parseInt(u21, ent[2..], 16) catch null
                    else
                        std.fmt.parseInt(u21, ent[1..], 10) catch null;
                    if (cp) |codepoint| {
                        var utf8_buf: [4]u8 = undefined;
                        if (std.unicode.utf8Encode(codepoint, &utf8_buf)) |n| {
                            try out.appendSlice(allocator, utf8_buf[0..n]);
                            i = semi + 1;
                            continue;
                        } else |_| {}
                    }
                }
            }
        }
        try out.append(allocator, text[i]);
        i += 1;
    }
    return out.toOwnedSlice(allocator);
}

const XmlElement = struct {
    name: []const u8,
    inner: []const u8,
    next_pos: usize,
};

fn skipIgnorable(src: []const u8, start: usize) usize {
    var pos = start;
    // Skip optional UTF-8 BOM
    if (pos == 0 and std.mem.startsWith(u8, src, "\xEF\xBB\xBF")) pos = 3;
    while (pos < src.len) {
        while (pos < src.len and std.ascii.isWhitespace(src[pos])) pos += 1;
        if (pos + 2 <= src.len and std.mem.startsWith(u8, src[pos..], "<?")) {
            const end = std.mem.indexOfPos(u8, src, pos + 2, "?>") orelse return src.len;
            pos = end + 2;
            continue;
        }
        if (pos + 4 <= src.len and std.mem.startsWith(u8, src[pos..], "<!--")) {
            const end = std.mem.indexOfPos(u8, src, pos + 4, "-->") orelse return src.len;
            pos = end + 3;
            continue;
        }
        if (pos + 2 <= src.len and std.mem.startsWith(u8, src[pos..], "<!") and
            !std.mem.startsWith(u8, src[pos..], "<![CDATA["))
        {
            const end = std.mem.indexOfScalarPos(u8, src, pos + 2, '>') orelse return src.len;
            pos = end + 1;
            continue;
        }
        break;
    }
    return pos;
}

fn readElementAt(src: []const u8, start: usize) ParseError!?XmlElement {
    const pos = skipIgnorable(src, start);
    if (pos >= src.len) return null;
    if (src[pos] != '<') return error.InvalidXml;
    if (pos + 1 >= src.len or src[pos + 1] == '/') return null;

    const tag_close = std.mem.indexOfScalarPos(u8, src, pos + 1, '>') orelse return error.InvalidXml;
    const raw_open = src[pos + 1 .. tag_close];
    if (raw_open.len == 0) return error.InvalidXml;

    const self_closing = raw_open[raw_open.len - 1] == '/';
    const header = std.mem.trimEnd(u8, if (self_closing) raw_open[0 .. raw_open.len - 1] else raw_open, " \t\r\n");
    const name_end = std.mem.indexOfAny(u8, header, " \t\r\n") orelse header.len;
    const tag_name = header[0..name_end];
    if (tag_name.len == 0) return error.InvalidXml;

    if (self_closing) {
        return .{ .name = tag_name, .inner = "", .next_pos = tag_close + 1 };
    }

    // Scan forward balancing nested same-named tags while respecting CDATA and comments.
    var depth: usize = 1;
    var scan = tag_close + 1;
    while (scan < src.len) {
        const lt = std.mem.indexOfScalarPos(u8, src, scan, '<') orelse return error.InvalidXml;
        if (std.mem.startsWith(u8, src[lt..], "<!--")) {
            const end = std.mem.indexOfPos(u8, src, lt + 4, "-->") orelse return error.InvalidXml;
            scan = end + 3;
            continue;
        }
        if (std.mem.startsWith(u8, src[lt..], "<![CDATA[")) {
            const end = std.mem.indexOfPos(u8, src, lt + 9, "]]>") orelse return error.InvalidXml;
            scan = end + 3;
            continue;
        }
        const gt = std.mem.indexOfScalarPos(u8, src, lt + 1, '>') orelse return error.InvalidXml;
        const inner_tag = src[lt + 1 .. gt];
        if (inner_tag.len > 0 and inner_tag[0] == '/') {
            const close_name = std.mem.trim(u8, inner_tag[1..], " \t\r\n");
            if (std.mem.eql(u8, close_name, tag_name)) {
                depth -= 1;
                if (depth == 0) {
                    return .{
                        .name = tag_name,
                        .inner = src[tag_close + 1 .. lt],
                        .next_pos = gt + 1,
                    };
                }
            }
        } else if (inner_tag.len > 0 and inner_tag[inner_tag.len - 1] != '/' and inner_tag[0] != '?' and inner_tag[0] != '!') {
            const sub_end = std.mem.indexOfAny(u8, inner_tag, " \t\r\n") orelse inner_tag.len;
            if (std.mem.eql(u8, inner_tag[0..sub_end], tag_name)) {
                depth += 1;
            }
        }
        scan = gt + 1;
    }
    return error.InvalidXml;
}

fn extractTextContent(allocator: std.mem.Allocator, raw: []const u8) ![]u8 {
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (std.mem.startsWith(u8, trimmed, "<![CDATA[") and std.mem.endsWith(u8, trimmed, "]]>")) {
        return allocator.dupe(u8, trimmed[9 .. trimmed.len - 3]);
    }
    return unescape(allocator, raw);
}

fn decodeValue(comptime T: type, allocator: std.mem.Allocator, raw_inner: []const u8) ParseError!T {
    if (T == Uuid) {
        const s = std.mem.trim(u8, raw_inner, " \t\r\n");
        return Uuid.parse(s) catch return error.InvalidXmlValue;
    }

    if (T == []const u8) {
        return try extractTextContent(allocator, raw_inner);
    }

    switch (@typeInfo(T)) {
        .optional => |opt| {
            const trimmed = std.mem.trim(u8, raw_inner, " \t\r\n");
            if (trimmed.len == 0) return null;
            return try decodeValue(opt.child, allocator, raw_inner);
        },
        .bool => {
            const s = std.mem.trim(u8, raw_inner, " \t\r\n");
            if (std.ascii.eqlIgnoreCase(s, "true") or std.mem.eql(u8, s, "1")) return true;
            if (std.ascii.eqlIgnoreCase(s, "false") or std.mem.eql(u8, s, "0")) return false;
            return error.InvalidXmlValue;
        },
        .int => {
            const s = std.mem.trim(u8, raw_inner, " \t\r\n");
            return std.fmt.parseInt(T, s, 10) catch return error.InvalidXmlValue;
        },
        .float => {
            const s = std.mem.trim(u8, raw_inner, " \t\r\n");
            return std.fmt.parseFloat(T, s) catch return error.InvalidXmlValue;
        },
        .@"enum" => {
            const s = std.mem.trim(u8, raw_inner, " \t\r\n");
            return std.meta.stringToEnum(T, s) orelse return error.InvalidXmlValue;
        },
        .pointer => |ptr| {
            if (ptr.size == .slice) {
                var items: std.ArrayList(ptr.child) = .empty;
                errdefer items.deinit(allocator);
                var pos: usize = 0;
                while (try readElementAt(raw_inner, pos)) |child_el| {
                    pos = child_el.next_pos;
                    const decoded = try decodeValue(ptr.child, allocator, child_el.inner);
                    try items.append(allocator, decoded);
                }
                return try items.toOwnedSlice(allocator);
            }
            @compileError("Unsupported pointer type in xml.parse: " ++ @typeName(T));
        },
        .@"struct" => |info| {
            // Support Korent validation/model field wrappers (structs with `.value` and `validate`)
            if (@hasField(T, "value") and @hasDecl(T, "validate")) {
                const ValT = @TypeOf(@as(T, undefined).value);
                return .{ .value = try decodeValue(ValT, allocator, raw_inner) };
            }
            return try decodeStruct(T, info, allocator, raw_inner);
        },
        else => @compileError("Unsupported type in xml.parse: " ++ @typeName(T)),
    }
}

fn decodeStruct(comptime T: type, comptime info: std.builtin.Type.Struct, allocator: std.mem.Allocator, inner: []const u8) ParseError!T {
    var result: T = undefined;
    var found: [info.field_names.len]bool = @splat(false);

    // Initialize defaults and optionals
    inline for (info.field_names, info.field_types, info.field_attrs, 0..) |field_name, FieldT, attr, idx| {
        if (attr.default_value_ptr) |default_ptr| {
            @field(result, field_name) = @as(*const FieldT, @ptrCast(@alignCast(default_ptr))).*;
            found[idx] = true;
        } else if (@typeInfo(FieldT) == .optional) {
            @field(result, field_name) = null;
            found[idx] = true;
        }
    }

    var pos: usize = 0;
    while (try readElementAt(inner, pos)) |el| {
        pos = el.next_pos;
        inline for (info.field_names, info.field_types, 0..) |field_name, FieldT, idx| {
            if (std.mem.eql(u8, el.name, field_name)) {
                @field(result, field_name) = try decodeValue(FieldT, allocator, el.inner);
                found[idx] = true;
            }
        }
    }

    inline for (info.field_names, 0..) |_, idx| {
        if (!found[idx]) return error.MissingXmlField;
    }
    return result;
}

/// Parses an XML document (e.g. `<?xml version="1.0"?><user><name>Ada</name></user>`) into struct `T`.
pub fn parse(comptime T: type, allocator: std.mem.Allocator, input: []const u8) ParseError!T {
    const root = (try readElementAt(input, 0)) orelse return error.InvalidXml;
    return try decodeValue(T, allocator, root.inner);
}

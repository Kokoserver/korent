//! Comptime struct projection & SQL column-list utilities for Korent's ORM (`Model(T)` & `Query(T)`).
//!
//! Zig 0.17.0 learning references:
//! - Compile-time type construction (`@Struct` / `@typeInfo`):
//!   https://ziglang.org/documentation/0.17.0/#Type-Reflection
//! - `std.meta.FieldEnum`: derives an enum whose variants match a struct's field names
//! - Compile-time evaluation (`comptime`): https://ziglang.org/documentation/0.17.0/#comptime
//!
//! Assumptions & invariants:
//! - `Omit`, `Pick`, `OmitHidden*`, and `withFieldType` synthesize new anonymous `.auto`
//!   struct types at compile time while preserving field alignment and default values.
//! - `hidden_fields_marker` (`"__korent_hidden_fields"`) is an internal contract shared
//!   with `src/core/context.zig` (`PublicView`) and `src/template/value.zig` (`fromPublic`)
//!   so relation-loaded models still hide `ParentT.hidden` fields during JSON/HTML serialization.
//! - `columnList(T)` computes `"col1, col2, ..."` in O(N) comptime steps via a fixed
//!   buffer instead of quadratic `++` string concatenation.

const std = @import("std");

/// Internal field name attached to relation-enriched structs (`ModelRegistry.load*`)
/// so `PublicView` and `Value.fromPublic` strip `ParentT.hidden` fields at serialization time.
pub const hidden_fields_marker = "__korent_hidden_fields";

/// Computes a comma-separated SQL column list (`"col1, col2, ..."`) from `T`'s struct
/// fields in a single O(N) comptime pass.
pub inline fn columnList(comptime T: type) []const u8 {
    return comptime blk: {
        const field_names = @typeInfo(T).@"struct".field_names;
        if (field_names.len == 0) break :blk "";
        var total_len: usize = (field_names.len - 1) * 2;
        for (field_names) |name| total_len += name.len;
        var buf: [total_len]u8 = undefined;
        var pos: usize = 0;
        for (field_names, 0..) |name, i| {
            if (i > 0) {
                buf[pos] = ',';
                buf[pos + 1] = ' ';
                pos += 2;
            }
            @memcpy(buf[pos .. pos + name.len], name);
            pos += name.len;
        }
        const final = buf;
        break :blk &final;
    };
}

/// Creates a projected struct type containing all fields of `T` EXCEPT those listed in `excluded`.
pub fn Omit(comptime T: type, comptime excluded: []const std.meta.FieldEnum(T)) type {
    @setEvalBranchQuota(500_000);
    const field_names = @typeInfo(T).@"struct".field_names;
    const keep_count = comptime blk: {
        var n: usize = 0;
        for (field_names) |name| {
            var skip = false;
            for (excluded) |ex| {
                if (std.mem.eql(u8, name, @tagName(ex))) {
                    skip = true;
                    break;
                }
            }
            if (!skip) n += 1;
        }
        break :blk n;
    };
    if (keep_count == 0) @compileError("Omit() cannot exclude all fields of " ++ @typeName(T));

    comptime var names: [keep_count][]const u8 = undefined;
    comptime var idx: usize = 0;
    inline for (field_names) |name| {
        comptime var skip = false;
        inline for (excluded) |ex| {
            if (comptime std.mem.eql(u8, name, @tagName(ex))) skip = true;
        }
        if (!skip) {
            names[idx] = name;
            idx += 1;
        }
    }
    return projectStruct(T, &names);
}

pub fn hiddenFieldEnums(comptime T: type) []const std.meta.FieldEnum(T) {
    if (!@hasDecl(T, "hidden")) return &.{};

    comptime var fields: [T.hidden.len]std.meta.FieldEnum(T) = undefined;
    inline for (T.hidden, 0..) |hidden_name, i| {
        var found = false;
        inline for (@typeInfo(T).@"struct".field_names) |field_name| {
            if (std.mem.eql(u8, hidden_name, field_name)) {
                fields[i] = @field(std.meta.FieldEnum(T), field_name);
                found = true;
            }
        }
        if (!found) @compileError("Unknown hidden field '" ++ hidden_name ++ "' on " ++ @typeName(T));
    }
    return &fields;
}

/// Creates a projected type containing all fields except those declared in `T.hidden`.
pub fn OmitHidden(comptime T: type) type {
    return Omit(T, hiddenFieldEnums(T));
}

/// Creates a hidden-field projection with additional explicitly excluded fields.
pub fn OmitHiddenAnd(comptime T: type, comptime excluded: []const std.meta.FieldEnum(T)) type {
    const hidden = hiddenFieldEnums(T);
    comptime var combined: [hidden.len + excluded.len]std.meta.FieldEnum(T) = undefined;
    comptime var i: usize = 0;
    inline for (hidden) |field| {
        combined[i] = field;
        i += 1;
    }
    inline for (excluded) |field| {
        combined[i] = field;
        i += 1;
    }
    return Omit(T, &combined);
}

/// Creates a hidden-field projection while retaining one field needed internally for a relation.
pub fn OmitHiddenExcept(comptime T: type, comptime keep: std.meta.FieldEnum(T)) type {
    const hidden = hiddenFieldEnums(T);
    comptime var kept: [hidden.len]std.meta.FieldEnum(T) = undefined;
    comptime var count: usize = 0;
    inline for (hidden) |field| {
        if (field != keep) {
            kept[count] = field;
            count += 1;
        }
    }
    return Omit(T, kept[0..count]);
}

pub fn includesAllHiddenFields(comptime T: type, comptime OutT: type) bool {
    if (!@hasDecl(T, "hidden")) return true;
    inline for (T.hidden) |hidden_name| {
        if (!@hasField(OutT, hidden_name)) return false;
    }
    return true;
}

/// Creates a projected struct type containing ONLY the fields of `T` listed in `included`.
pub fn Pick(comptime T: type, comptime included: []const std.meta.FieldEnum(T)) type {
    if (included.len == 0) @compileError("Pick() must select at least one field of " ++ @typeName(T));

    comptime var names: [included.len][]const u8 = undefined;
    inline for (included, 0..) |inc, idx| {
        names[idx] = @tagName(inc);
    }
    return projectStruct(T, &names);
}

pub fn projectStruct(comptime T: type, comptime names: []const []const u8) type {
    const s = @typeInfo(T).@"struct";
    comptime var types: [names.len]type = undefined;
    comptime var attrs: [names.len]std.lang.Type.Struct.FieldAttributes = undefined;

    inline for (names, 0..) |name, idx| {
        var found = false;
        inline for (s.field_names, s.field_types, s.field_attrs) |field_name, field_type, field_attr| {
            if (comptime std.mem.eql(u8, field_name, name)) {
                types[idx] = field_type;
                attrs[idx] = field_attr;
                found = true;
            }
        }
        if (!found) @compileError("Unknown field '" ++ name ++ "' in projection of " ++ @typeName(T));
    }
    return @Struct(.auto, null, names, &types, &attrs);
}

pub fn projectValue(comptime OutT: type, value: anytype) OutT {
    var output: OutT = undefined;
    inline for (@typeInfo(OutT).@"struct".field_names) |field_name| {
        @field(output, field_name) = @field(value, field_name);
    }
    return output;
}

pub fn withFieldType(comptime T: type, comptime field_name: []const u8, comptime FieldT: type) type {
    const s = @typeInfo(T).@"struct";
    inline for (s.field_names) |existing_name| {
        if (std.mem.eql(u8, existing_name, field_name)) {
            @compileError("Cannot load relation '" ++ field_name ++ "' because " ++ @typeName(T) ++ " already has that field");
        }
    }
    const has_hidden_marker = @hasField(T, hidden_fields_marker);
    const extra_fields: usize = if (has_hidden_marker) 1 else 2;

    comptime var names: [s.field_names.len + extra_fields][]const u8 = undefined;
    comptime var types: [s.field_names.len + extra_fields]type = undefined;
    comptime var attrs: [s.field_names.len + extra_fields]std.lang.Type.Struct.FieldAttributes = undefined;
    inline for (s.field_names, s.field_types, s.field_attrs, 0..) |existing_name, existing_type, existing_attr, i| {
        names[i] = existing_name;
        types[i] = existing_type;
        attrs[i] = existing_attr;
    }
    if (!has_hidden_marker) {
        names[s.field_names.len] = hidden_fields_marker;
        types[s.field_names.len] = []const []const u8;
        attrs[s.field_names.len] = .{ .@"comptime" = false, .@"align" = @alignOf([]const []const u8), .default_value_ptr = null };
    }
    const relation_index = s.field_names.len + @intFromBool(!has_hidden_marker);
    names[relation_index] = field_name;
    types[relation_index] = FieldT;
    attrs[relation_index] = .{ .@"comptime" = false, .@"align" = @alignOf(FieldT), .default_value_ptr = null };
    return @Struct(.auto, null, &names, &types, &attrs);
}

pub fn modelHiddenFields(comptime ModelT: type) []const []const u8 {
    if (@hasDecl(ModelT, "hidden")) return ModelT.hidden;
    return &.{};
}

pub fn withFieldValue(
    comptime OutT: type,
    parent: anytype,
    comptime field_name: []const u8,
    field_value: anytype,
    hidden_fields: []const []const u8,
) OutT {
    var output: OutT = undefined;
    inline for (@typeInfo(@TypeOf(parent)).@"struct".field_names) |parent_field_name| {
        @field(output, parent_field_name) = @field(parent, parent_field_name);
    }
    @field(output, hidden_fields_marker) = hidden_fields;
    @field(output, field_name) = field_value;
    return output;
}

//! Comptime struct projection & SQL column-list utilities for Korent's ORM (`Model(T)` & `Query(T)`).
//!
//! Zig 0.16.0 learning references:
//! - Compile-time type construction (`@Struct` / `@typeInfo`):
//!   https://ziglang.org/documentation/0.16.0/#Type-Reflection
//! - `std.meta.FieldEnum`: derives an enum whose variants match a struct's field names
//! - Compile-time evaluation (`comptime`): https://ziglang.org/documentation/0.16.0/#comptime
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
        const fields = @typeInfo(T).@"struct".fields;
        if (fields.len == 0) break :blk "";
        var total_len: usize = (fields.len - 1) * 2;
        for (fields) |f| total_len += f.name.len;
        var buf: [total_len]u8 = undefined;
        var pos: usize = 0;
        for (fields, 0..) |f, i| {
            if (i > 0) {
                buf[pos] = ',';
                buf[pos + 1] = ' ';
                pos += 2;
            }
            @memcpy(buf[pos .. pos + f.name.len], f.name);
            pos += f.name.len;
        }
        const final = buf;
        break :blk &final;
    };
}

/// Creates a projected struct type containing all fields of `T` EXCEPT those listed in `excluded`.
pub fn Omit(comptime T: type, comptime excluded: []const std.meta.FieldEnum(T)) type {
    @setEvalBranchQuota(500_000);
    const all_fields = @typeInfo(T).@"struct".fields;
    const keep_count = comptime blk: {
        var n: usize = 0;
        for (all_fields) |f| {
            var skip = false;
            for (excluded) |ex| {
                if (std.mem.eql(u8, f.name, @tagName(ex))) {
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
    inline for (all_fields) |f| {
        comptime var skip = false;
        inline for (excluded) |ex| {
            if (comptime std.mem.eql(u8, f.name, @tagName(ex))) skip = true;
        }
        if (!skip) {
            names[idx] = f.name;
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
        inline for (@typeInfo(T).@"struct".fields) |field| {
            if (std.mem.eql(u8, hidden_name, field.name)) {
                fields[i] = @field(std.meta.FieldEnum(T), field.name);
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
    const all_fields = @typeInfo(T).@"struct".fields;
    comptime var types: [names.len]type = undefined;
    comptime var attrs: [names.len]std.builtin.Type.StructField.Attributes = undefined;

    inline for (names, 0..) |name, idx| {
        var found = false;
        inline for (all_fields) |f| {
            if (comptime std.mem.eql(u8, f.name, name)) {
                types[idx] = f.type;
                attrs[idx] = .{
                    .@"comptime" = f.is_comptime,
                    .@"align" = f.alignment,
                    .default_value_ptr = f.default_value_ptr,
                };
                found = true;
            }
        }
        if (!found) @compileError("Unknown field '" ++ name ++ "' in projection of " ++ @typeName(T));
    }
    return @Struct(.auto, null, names, &types, &attrs);
}

pub fn projectValue(comptime OutT: type, value: anytype) OutT {
    var output: OutT = undefined;
    inline for (@typeInfo(OutT).@"struct".fields) |field| {
        @field(output, field.name) = @field(value, field.name);
    }
    return output;
}

pub fn withFieldType(comptime T: type, comptime field_name: []const u8, comptime FieldT: type) type {
    const fields = @typeInfo(T).@"struct".fields;
    inline for (fields) |field| {
        if (std.mem.eql(u8, field.name, field_name)) {
            @compileError("Cannot load relation '" ++ field_name ++ "' because " ++ @typeName(T) ++ " already has that field");
        }
    }
    const has_hidden_marker = @hasField(T, hidden_fields_marker);
    const extra_fields: usize = if (has_hidden_marker) 1 else 2;

    comptime var names: [fields.len + extra_fields][]const u8 = undefined;
    comptime var types: [fields.len + extra_fields]type = undefined;
    comptime var attrs: [fields.len + extra_fields]std.builtin.Type.StructField.Attributes = undefined;
    inline for (fields, 0..) |field, i| {
        names[i] = field.name;
        types[i] = field.type;
        attrs[i] = .{
            .@"comptime" = field.is_comptime,
            .@"align" = field.alignment,
            .default_value_ptr = field.default_value_ptr,
        };
    }
    if (!has_hidden_marker) {
        names[fields.len] = hidden_fields_marker;
        types[fields.len] = []const []const u8;
        attrs[fields.len] = .{ .@"comptime" = false, .@"align" = @alignOf([]const []const u8), .default_value_ptr = null };
    }
    const relation_index = fields.len + @intFromBool(!has_hidden_marker);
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
    inline for (@typeInfo(@TypeOf(parent)).@"struct".fields) |field| {
        @field(output, field.name) = @field(parent, field.name);
    }
    @field(output, hidden_fields_marker) = hidden_fields;
    @field(output, field_name) = field_value;
    return output;
}

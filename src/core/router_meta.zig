//! Comptime route metadata extraction for OpenAPI 3.1, TypeScript client generation,
//! Valibot schema generation, and reverse URL routing (`ParamMeta`, `FieldSchema`, `RouteMeta`).
//!
//! Zig 0.17.0 learning references:
//! - Compile-time reflection (`@typeInfo`, `@hasDecl`):
//!   https://ziglang.org/documentation/0.17.0/#Type-Reflection
//! - Compile-time evaluation & branch quota (`@setEvalBranchQuota`):
//!   https://ziglang.org/documentation/0.17.0/#comptime
//!
//! Assumptions & invariants:
//! - Every extractor or response wrapper used in handler signatures exposes a known boolean
//!   marker (`is_body_extractor`, `is_query_extractor`, `is_form_extractor`,
//!   `is_named_param_extractor`, `is_auth_extractor`, `is_role_extractor`,
//!   `is_permission_extractor`, `is_current_user_extractor`, `is_result_response`,
//!   `is_status_response`, `is_no_content_response`).
//! - Deeply nested DTOs use `@setEvalBranchQuota(500_000)` at comptime; `extractMeta`
//!   zero-cost compiles metadata slices into static `.rodata` without runtime overhead.

const std = @import("std");
const Context = @import("context.zig").Context;
const Uuid = @import("../types/uuid.zig").Uuid;

pub const ParamMeta = struct {
    name: []const u8,
    schema_type: []const u8,
    format: ?[]const u8 = null,
    required: bool = true,
};

pub const FieldSchema = struct {
    name: []const u8,
    schema_type: []const u8,
    format: ?[]const u8 = null,
    min_len: ?usize = null,
    max_len: ?usize = null,
    min_val: ?i64 = null,
    max_val: ?i64 = null,
    choices: []const []const u8 = &.{},
    required: bool = true,
    is_array: bool = false,
    nested: []const FieldSchema = &.{},
};

pub const ResponseSchema = struct {
    schema_type: []const u8,
    is_array: bool = false,
    fields: []const FieldSchema = &.{},
};

pub const RouteMeta = struct {
    params: []const ParamMeta = &.{},
    query_params: []const ParamMeta = &.{},
    body_fields: []const FieldSchema = &.{},
    response: ?ResponseSchema = null,
    requires_auth: bool = false,
    tag: ?[]const u8 = null,
    tags: []const []const u8 = &.{},
    name: ?[]const u8 = null,
};

pub fn extractMeta(comptime pattern: []const u8, comptime handler: anytype) RouteMeta {
    comptime {
        @setEvalBranchQuota(500_000);
        const fn_info = @typeInfo(@TypeOf(handler)).@"fn";
        var params: []const ParamMeta = &.{};
        var query_params: []const ParamMeta = &.{};
        var body_fields: []const FieldSchema = &.{};
        var requires_auth = false;
        var param_idx: usize = 0;

        for (fn_info.param_types) |maybe_param_t| {
            const ParamT = maybe_param_t.?;
            if (ParamT == *Context) {
                continue;
            } else if (@typeInfo(ParamT) == .@"struct" and (@hasDecl(ParamT, "is_auth_extractor") or @hasDecl(ParamT, "is_role_extractor") or @hasDecl(ParamT, "is_permission_extractor") or @hasDecl(ParamT, "is_current_user_extractor"))) {
                requires_auth = true;
            } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_query_extractor")) {
                query_params = extractQueryParams(ParamT.Inner);
            } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_body_extractor")) {
                body_fields = extractStructFields(ParamT.Inner);
            } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_xml_body_extractor")) {
                body_fields = extractStructFields(ParamT.Inner);
            } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_form_extractor")) {
                body_fields = extractStructFields(ParamT.Inner);
            } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_named_param_extractor")) {
                params = params ++ &[_]ParamMeta{.{
                    .name = ParamT.name,
                    .schema_type = jsonTypeFor(ParamT.Inner),
                    .format = jsonFormatFor(ParamT.Inner),
                }};
            } else {
                const name = nthParamName(pattern, param_idx);
                param_idx += 1;
                params = params ++ &[_]ParamMeta{.{
                    .name = name,
                    .schema_type = jsonTypeFor(ParamT),
                    .format = jsonFormatFor(ParamT),
                }};
            }
        }

        const RetT = fn_info.return_type.?;
        const PayloadT = if (@typeInfo(RetT) == .error_union) @typeInfo(RetT).error_union.payload else RetT;
        const inferred_response: ?ResponseSchema = if (PayloadT == void)
            null
        else if (@typeInfo(PayloadT) == .@"struct" and @hasDecl(PayloadT, "is_no_content_response"))
            .{ .schema_type = "void" }
        else if (@typeInfo(PayloadT) == .@"union" and @hasDecl(PayloadT, "is_result_response"))
            extractResponseSchema(PayloadT.Inner)
        else if (@typeInfo(PayloadT) == .@"struct" and @hasDecl(PayloadT, "is_status_response"))
            extractResponseSchema(PayloadT.Inner)
        else if (@typeInfo(PayloadT) == .optional)
            extractResponseSchema(@typeInfo(PayloadT).optional.child)
        else
            extractResponseSchema(PayloadT);

        return .{
            .params = params,
            .query_params = query_params,
            .body_fields = body_fields,
            .response = inferred_response,
            .requires_auth = requires_auth,
        };
    }
}

pub fn extractResponseSchema(comptime T: type) ResponseSchema {
    comptime {
        if (T == []const u8 or T == []u8) return .{ .schema_type = "string" };
        switch (@typeInfo(T)) {
            .pointer => |ptr| {
                if (ptr.size == .slice) {
                    const Child = ptr.child;
                    if (@typeInfo(Child) == .@"struct" and !@hasDecl(Child, "is_validated_field") and !@hasDecl(Child, "is_db_field") and Child != Uuid) {
                        return .{ .schema_type = "object", .is_array = true, .fields = extractStructFields(Child) };
                    }
                    return .{ .schema_type = jsonTypeFor(Child), .is_array = true };
                }
            },
            .@"struct" => {
                if (!@hasDecl(T, "is_validated_field") and !@hasDecl(T, "is_db_field") and T != Uuid) {
                    return .{ .schema_type = "object", .fields = extractStructFields(T) };
                }
            },
            else => {},
        }
        return .{ .schema_type = jsonTypeFor(T) };
    }
}

pub fn nthParamName(comptime pattern: []const u8, comptime target_index: usize) []const u8 {
    comptime {
        var it = std.mem.splitScalar(u8, pattern, '/');
        var idx: usize = 0;
        while (it.next()) |seg| {
            if (seg.len > 1 and seg[0] == ':') {
                if (idx == target_index) return seg[1..];
                idx += 1;
            }
        }
        @compileError("Handler expects more path parameters than exist in pattern: " ++ pattern);
    }
}

fn isHiddenField(comptime T: type, comptime field_name: []const u8) bool {
    if (!@hasDecl(T, "hidden")) return false;
    for (T.hidden) |h| {
        if (std.mem.eql(u8, h, field_name)) return true;
    }
    return false;
}

fn extractQueryParams(comptime T: type) []const ParamMeta {
    comptime {
        const info = @typeInfo(T);
        if (info != .@"struct") return &.{};
        const s = info.@"struct";
        var out: []const ParamMeta = &.{};
        for (s.field_names, s.field_types, s.field_attrs) |field_name, FieldT, attr| {
            const is_opt = @typeInfo(FieldT) == .optional;
            const BaseT = if (is_opt) @typeInfo(FieldT).optional.child else FieldT;
            const required = !is_opt and attr.default_value_ptr == null;
            out = out ++ &[_]ParamMeta{.{
                .name = field_name,
                .schema_type = jsonTypeFor(BaseT),
                .format = jsonFormatFor(BaseT),
                .required = required,
            }};
        }
        return out;
    }
}

fn extractStructFields(comptime T: type) []const FieldSchema {
    comptime {
        @setEvalBranchQuota(500_000);
        const info = @typeInfo(T);
        if (info != .@"struct") return &.{};

        const s = info.@"struct";
        var out: []const FieldSchema = &.{};
        for (s.field_names, s.field_types, s.field_attrs) |field_name, FieldT, attr| {
            if (isHiddenField(T, field_name)) continue;

            const is_opt = @typeInfo(FieldT) == .optional;
            const BaseT = if (is_opt) @typeInfo(FieldT).optional.child else FieldT;
            const required = !is_opt and attr.default_value_ptr == null;

            if (BaseT == Uuid) {
                out = out ++ &[_]FieldSchema{.{
                    .name = field_name,
                    .schema_type = "string",
                    .format = "uuid",
                    .required = required,
                }};
            } else if (@typeInfo(BaseT) == .@"struct") {
                if (@hasDecl(BaseT, "is_validated_field")) {
                    const min_l: ?usize = if (@hasDecl(BaseT, "min_len") and BaseT.min_len > 0) BaseT.min_len else null;
                    const max_l: ?usize = if (@hasDecl(BaseT, "max_len") and BaseT.max_len < std.math.maxInt(usize)) BaseT.max_len else null;
                    const min_v: ?i64 = if (@hasDecl(BaseT, "has_int_bounds") and BaseT.min_val > std.math.minInt(i64)) BaseT.min_val else null;
                    const max_v: ?i64 = if (@hasDecl(BaseT, "has_int_bounds") and BaseT.max_val < std.math.maxInt(i64)) BaseT.max_val else null;
                    const choice_list: []const []const u8 = if (@hasDecl(BaseT, "allowed_choices")) BaseT.allowed_choices else &.{};
                    const oa_type: []const u8 = if (@hasDecl(BaseT, "openapi_type")) BaseT.openapi_type else "string";
                    out = out ++ &[_]FieldSchema{.{
                        .name = field_name,
                        .schema_type = oa_type,
                        .format = jsonFormatFor(BaseT),
                        .min_len = min_l,
                        .max_len = max_l,
                        .min_val = min_v,
                        .max_val = max_v,
                        .choices = choice_list,
                        .required = required,
                    }};
                } else if (@hasDecl(BaseT, "is_db_field")) {
                    const Inner = BaseT.ValueType;
                    out = out ++ &[_]FieldSchema{.{
                        .name = field_name,
                        .schema_type = jsonTypeFor(Inner),
                        .format = if (Inner == Uuid) "uuid" else jsonFormatFor(BaseT),
                        .required = required,
                    }};
                } else {
                    out = out ++ &[_]FieldSchema{.{
                        .name = field_name,
                        .schema_type = "object",
                        .required = required,
                        .nested = extractStructFields(BaseT),
                    }};
                }
            } else if (@typeInfo(BaseT) == .pointer and @typeInfo(BaseT).pointer.size == .slice and @typeInfo(BaseT).pointer.child != u8) {
                const Elem = @typeInfo(BaseT).pointer.child;
                if (@typeInfo(Elem) == .@"struct" and Elem != Uuid and !@hasDecl(Elem, "is_validated_field") and !@hasDecl(Elem, "is_db_field")) {
                    out = out ++ &[_]FieldSchema{.{
                        .name = field_name,
                        .schema_type = "object",
                        .required = required,
                        .is_array = true,
                        .nested = extractStructFields(Elem),
                    }};
                } else {
                    out = out ++ &[_]FieldSchema{.{
                        .name = field_name,
                        .schema_type = jsonTypeFor(Elem),
                        .format = if (Elem == Uuid) "uuid" else jsonFormatFor(Elem),
                        .required = required,
                        .is_array = true,
                    }};
                }
            } else {
                out = out ++ &[_]FieldSchema{.{
                    .name = field_name,
                    .schema_type = jsonTypeFor(BaseT),
                    .format = jsonFormatFor(BaseT),
                    .required = required,
                }};
            }
        }
        return out;
    }
}

fn jsonTypeFor(comptime T: type) []const u8 {
    if (T == []const u8 or T == []u8) return "string";
    if (T == bool) return "boolean";
    return switch (@typeInfo(T)) {
        .int => "integer",
        .float => "number",
        .@"struct" => if (@hasDecl(T, "openapi_type")) T.openapi_type else if (@hasDecl(T, "is_validated_field")) "string" else "object",
        else => "string",
    };
}

fn jsonFormatFor(comptime T: type) ?[]const u8 {
    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "openapi_format")) {
        return T.openapi_format;
    }
    return null;
}

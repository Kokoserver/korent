//! Comptime-typed validation fields and recursive struct validator.
//! Supports strings, emails, URLs, slugs, passwords, phones, ISO dates, choices,
//! booleans, bounded integers/floats, arrays, dynamic JSON objects, optionals, and cross-field rules.

const std = @import("std");

pub const FieldError = struct {
    field: []const u8,
    message: []const u8,
};

pub fn parseJsonValue(comptime T: type, allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !T {
    return std.json.innerParse(T, allocator, source, options);
}

pub fn stringifyJsonValue(value: anytype, jw: anytype) !void {
    try jw.write(value);
}

// ============================================================================
// String & Text Validators
// ============================================================================

pub const StringOpts = struct {
    min_len: usize = 0,
    max_len: usize = std.math.maxInt(usize),
    not_blank: bool = false,
    alphanumeric: bool = false,
    prefix: ?[]const u8 = null,
    suffix: ?[]const u8 = null,
};

pub fn StringField(comptime opts: StringOpts) type {
    return struct {
        pub const is_validated_field = true;
        pub const ValueType = []const u8;
        pub const min_len: usize = opts.min_len;
        pub const max_len: usize = opts.max_len;
        pub const openapi_type: []const u8 = "string";
        pub const openapi_format: ?[]const u8 = null;
        value: []const u8,

        pub fn validate(self: @This()) ?[]const u8 {
            if (opts.not_blank and std.mem.trim(u8, self.value, " \t\r\n").len == 0) {
                return "Field cannot be blank";
            }
            if (self.value.len < opts.min_len) return "String is too short";
            if (self.value.len > opts.max_len) return "String is too long";
            if (opts.alphanumeric) {
                for (self.value) |c| {
                    if (!std.ascii.isAlphanumeric(c)) return "Must contain only letters and numbers";
                }
            }
            if (opts.prefix) |pre| {
                if (!std.mem.startsWith(u8, self.value, pre)) return "Must start with '" ++ pre ++ "'";
            }
            if (opts.suffix) |suf| {
                if (!std.mem.endsWith(u8, self.value, suf)) return "Must end with '" ++ suf ++ "'";
            }
            return null;
        }

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const raw = try parseJsonValue([]const u8, allocator, source, options);
            return .{ .value = raw };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try stringifyJsonValue(self.value, jw);
        }
    };
}

pub const EmailField = struct {
    pub const is_validated_field = true;
    pub const ValueType = []const u8;
    pub const max_len: usize = 254;
    pub const openapi_type: []const u8 = "string";
    pub const openapi_format: ?[]const u8 = "email";
    value: []const u8,

    pub fn validate(self: @This()) ?[]const u8 {
        if (self.value.len < 3 or self.value.len > 254) return "Invalid email address";
        for (self.value) |c| {
            if (std.ascii.isWhitespace(c)) return "Invalid email address";
        }
        const at = std.mem.indexOfScalar(u8, self.value, '@') orelse return "Invalid email address";
        if (at == 0 or at == self.value.len - 1) return "Invalid email address";
        if (std.mem.indexOfScalarPos(u8, self.value, at + 1, '@') != null) return "Invalid email address";
        const dot = std.mem.lastIndexOfScalar(u8, self.value, '.') orelse return "Invalid email address";
        if (dot <= at + 1 or dot == self.value.len - 1) return "Invalid email address";
        return null;
    }

    pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
        const raw = try parseJsonValue([]const u8, allocator, source, options);
        return .{ .value = raw };
    }

    pub fn jsonStringify(self: @This(), jw: anytype) !void {
        try stringifyJsonValue(self.value, jw);
    }
};

pub const UrlField = struct {
    pub const is_validated_field = true;
    pub const ValueType = []const u8;
    pub const openapi_type: []const u8 = "string";
    pub const openapi_format: ?[]const u8 = "uri";
    value: []const u8,

    pub fn validate(self: @This()) ?[]const u8 {
        const rest = if (std.mem.startsWith(u8, self.value, "https://"))
            self.value["https://".len..]
        else if (std.mem.startsWith(u8, self.value, "http://"))
            self.value["http://".len..]
        else
            return "URL must start with http:// or https://";

        if (rest.len == 0 or rest[0] == '/' or rest[0] == '.') return "URL must include a valid host";
        for (self.value) |c| {
            if (std.ascii.isWhitespace(c)) return "URL cannot contain whitespace";
        }
        return null;
    }

    pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
        const raw = try parseJsonValue([]const u8, allocator, source, options);
        return .{ .value = raw };
    }

    pub fn jsonStringify(self: @This(), jw: anytype) !void {
        try stringifyJsonValue(self.value, jw);
    }
};

pub const SlugOpts = struct {
    min_len: usize = 1,
    max_len: usize = 100,
};

pub fn SlugField(comptime opts: SlugOpts) type {
    return struct {
        pub const is_validated_field = true;
        pub const ValueType = []const u8;
        pub const min_len: usize = opts.min_len;
        pub const max_len: usize = opts.max_len;
        pub const openapi_type: []const u8 = "string";
        pub const openapi_format: ?[]const u8 = null;
        value: []const u8,

        pub fn validate(self: @This()) ?[]const u8 {
            if (self.value.len < opts.min_len) return "Slug is too short";
            if (self.value.len > opts.max_len) return "Slug is too long";
            if (self.value[0] == '-' or self.value[self.value.len - 1] == '-') {
                return "Slug cannot start or end with a hyphen";
            }
            for (self.value) |c| {
                const ok = (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '-';
                if (!ok) return "Slug must contain only lowercase letters, numbers, and hyphens";
            }
            return null;
        }

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const raw = try parseJsonValue([]const u8, allocator, source, options);
            return .{ .value = raw };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try stringifyJsonValue(self.value, jw);
        }
    };
}

pub const PasswordOpts = struct {
    min_len: usize = 8,
    max_len: usize = 128,
    require_upper: bool = true,
    require_lower: bool = true,
    require_digit: bool = true,
    require_special: bool = false,
};

pub fn PasswordField(comptime opts: PasswordOpts) type {
    return struct {
        pub const is_validated_field = true;
        pub const ValueType = []const u8;
        pub const min_len: usize = opts.min_len;
        pub const max_len: usize = opts.max_len;
        pub const openapi_type: []const u8 = "string";
        pub const openapi_format: ?[]const u8 = "password";
        value: []const u8,

        pub fn validate(self: @This()) ?[]const u8 {
            if (self.value.len < opts.min_len) return "Password is too short";
            if (self.value.len > opts.max_len) return "Password is too long";

            var has_upper = false;
            var has_lower = false;
            var has_digit = false;
            var has_special = false;

            for (self.value) |c| {
                if (std.ascii.isUpper(c)) has_upper = true else if (std.ascii.isLower(c)) has_lower = true else if (std.ascii.isDigit(c)) has_digit = true else has_special = true;
            }

            if (opts.require_upper and !has_upper) return "Password must contain an uppercase letter";
            if (opts.require_lower and !has_lower) return "Password must contain a lowercase letter";
            if (opts.require_digit and !has_digit) return "Password must contain a digit";
            if (opts.require_special and !has_special) return "Password must contain a special character";
            return null;
        }

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const raw = try parseJsonValue([]const u8, allocator, source, options);
            return .{ .value = raw };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try stringifyJsonValue(self.value, jw);
        }
    };
}

pub const PhoneField = struct {
    pub const is_validated_field = true;
    pub const ValueType = []const u8;
    pub const max_len: usize = 20;
    pub const openapi_type: []const u8 = "string";
    pub const openapi_format: ?[]const u8 = null;
    value: []const u8,

    pub fn validate(self: @This()) ?[]const u8 {
        if (self.value.len < 7 or self.value.len > 20) return "Invalid phone number";
        var digits: usize = 0;
        for (self.value, 0..) |c, i| {
            if (c == '+' and i == 0) continue;
            if (std.ascii.isDigit(c)) {
                digits += 1;
            } else if (c == ' ' or c == '-' or c == '(' or c == ')') {
                continue;
            } else {
                return "Invalid phone number";
            }
        }
        if (digits < 7 or digits > 15) return "Phone number must have between 7 and 15 digits";
        return null;
    }

    pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
        const raw = try parseJsonValue([]const u8, allocator, source, options);
        return .{ .value = raw };
    }

    pub fn jsonStringify(self: @This(), jw: anytype) !void {
        try stringifyJsonValue(self.value, jw);
    }
};

pub const DateField = struct {
    pub const is_validated_field = true;
    pub const ValueType = []const u8;
    pub const max_len: usize = 10;
    pub const openapi_type: []const u8 = "string";
    pub const openapi_format: ?[]const u8 = "date";
    value: []const u8,

    /// Validates ISO-8601 `YYYY-MM-DD` format.
    pub fn validate(self: @This()) ?[]const u8 {
        if (self.value.len != 10 or self.value[4] != '-' or self.value[7] != '-') {
            return "Date must be in YYYY-MM-DD format";
        }
        _ = std.fmt.parseInt(u16, self.value[0..4], 10) catch return "Invalid year";
        const month = std.fmt.parseInt(u8, self.value[5..7], 10) catch return "Invalid month";
        const day = std.fmt.parseInt(u8, self.value[8..10], 10) catch return "Invalid day";
        if (month < 1 or month > 12) return "Month must be between 01 and 12";
        if (day < 1 or day > 31) return "Day must be between 01 and 31";
        return null;
    }

    pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
        const raw = try parseJsonValue([]const u8, allocator, source, options);
        return .{ .value = raw };
    }

    pub fn jsonStringify(self: @This(), jw: anytype) !void {
        try stringifyJsonValue(self.value, jw);
    }
};

/// Validates that a string matches one of the comptime-provided allowed values.
pub fn ChoiceField(comptime choices: []const []const u8) type {
    return struct {
        pub const is_validated_field = true;
        pub const ValueType = []const u8;
        pub const openapi_type: []const u8 = "string";
        pub const openapi_format: ?[]const u8 = null;
        pub const allowed_choices = choices;
        value: []const u8,

        pub fn validate(self: @This()) ?[]const u8 {
            inline for (choices) |c| {
                if (std.mem.eql(u8, self.value, c)) return null;
            }
            return "Value is not one of the allowed choices";
        }

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const raw = try parseJsonValue([]const u8, allocator, source, options);
            return .{ .value = raw };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try stringifyJsonValue(self.value, jw);
        }
    };
}

// ============================================================================
// Boolean Validator
// ============================================================================

/// Options for `BoolField`.
pub const BoolOpts = struct {
    /// When set, requires the boolean to equal this exact value
    /// (for example `.must_be = true` for terms-of-service acceptance).
    must_be: ?bool = null,
    /// Optional custom error message returned when `must_be` is not satisfied.
    message: ?[]const u8 = null,
};

/// Validated boolean field (`bool` in JSON, query params, OpenAPI, and TypeScript).
/// Example: `accept_terms: korent.validation.BoolField(.{ .must_be = true })`
pub fn BoolField(comptime opts: BoolOpts) type {
    return struct {
        pub const is_validated_field = true;
        pub const ValueType = bool;
        pub const required_value: ?bool = opts.must_be;
        pub const openapi_type: []const u8 = "boolean";
        pub const openapi_format: ?[]const u8 = null;
        value: bool,

        pub fn validate(self: @This()) ?[]const u8 {
            if (opts.must_be) |expected| {
                if (self.value != expected) {
                    return opts.message orelse (if (expected) "Field must be true" else "Field must be false");
                }
            }
            return null;
        }

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const raw = try parseJsonValue(bool, allocator, source, options);
            return .{ .value = raw };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try stringifyJsonValue(self.value, jw);
        }
    };
}

/// Shorthand for an unrestricted validated boolean field (`BoolField(.{})`).
pub const BooleanField = BoolField(.{});

// ============================================================================
// Numeric Validators
// ============================================================================

/// Bounded integer validator. Defaults to `i64` for ergonomics; pass `.type = u6` (or any Zig int) to optimize.
/// Example: `IntField(.{ .min = 18, .max = 120 })` or `IntField(.{ .min = 1, .max = 50, .type = u6 })`.
pub fn IntField(comptime opts: anytype) type {
    const OptsT = @TypeOf(opts);
    inline for (@typeInfo(OptsT).@"struct".fields) |f| {
        if (!std.mem.eql(u8, f.name, "min") and !std.mem.eql(u8, f.name, "max") and !std.mem.eql(u8, f.name, "type")) {
            @compileError("Unknown IntField option: '" ++ f.name ++ "' (expected min, max, or type)");
        }
    }
    const T: type = if (@hasField(OptsT, "type")) opts.type else i64;
    if (@typeInfo(T) != .int) @compileError("IntField .type must be an integer type (e.g. u6, u8, i32, i64), got " ++ @typeName(T));
    const min_bound: T = if (@hasField(OptsT, "min")) opts.min else std.math.minInt(T);
    const max_bound: T = if (@hasField(OptsT, "max")) opts.max else std.math.maxInt(T);

    return struct {
        pub const is_validated_field = true;
        pub const ValueType = T;
        pub const has_int_bounds = true;
        pub const min_val: i64 = @intCast(min_bound);
        pub const max_val: i64 = @intCast(max_bound);
        pub const openapi_type: []const u8 = "integer";
        pub const openapi_format: ?[]const u8 = null;
        value: T,

        pub fn validate(self: @This()) ?[]const u8 {
            if (self.value < min_bound) return "Number is below minimum";
            if (self.value > max_bound) return "Number exceeds maximum";
            return null;
        }

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const raw = try parseJsonValue(T, allocator, source, options);
            return .{ .value = raw };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try stringifyJsonValue(self.value, jw);
        }
    };
}

/// Bounded floating-point validator. Defaults to `f64`; pass `.type = f32` to optimize.
/// Example: `FloatField(.{ .min = 0.0, .max = 100.0 })` or `FloatField(.{ .min = 0.0, .type = f32 })`.
pub fn FloatField(comptime opts: anytype) type {
    const OptsT = @TypeOf(opts);
    inline for (@typeInfo(OptsT).@"struct".fields) |f| {
        if (!std.mem.eql(u8, f.name, "min") and !std.mem.eql(u8, f.name, "max") and !std.mem.eql(u8, f.name, "type")) {
            @compileError("Unknown FloatField option: '" ++ f.name ++ "' (expected min, max, or type)");
        }
    }
    const T: type = if (@hasField(OptsT, "type")) opts.type else f64;
    if (@typeInfo(T) != .float) @compileError("FloatField .type must be a float type (e.g. f32, f64), got " ++ @typeName(T));
    const min_bound: ?T = if (@hasField(OptsT, "min")) opts.min else null;
    const max_bound: ?T = if (@hasField(OptsT, "max")) opts.max else null;

    return struct {
        pub const is_validated_field = true;
        pub const ValueType = T;
        pub const openapi_type: []const u8 = "number";
        pub const openapi_format: ?[]const u8 = null;
        value: T,

        pub fn validate(self: @This()) ?[]const u8 {
            if (std.math.isNan(self.value) or std.math.isInf(self.value)) return "Must be a finite number";
            if (min_bound) |lo| if (self.value < lo) return "Number is below minimum";
            if (max_bound) |hi| if (self.value > hi) return "Number exceeds maximum";
            return null;
        }

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const raw = try parseJsonValue(T, allocator, source, options);
            return .{ .value = raw };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try stringifyJsonValue(self.value, jw);
        }
    };
}

// ============================================================================
// Array / List Validator
// ============================================================================

pub const ArrayOpts = struct {
    min_items: usize = 0,
    max_items: usize = std.math.maxInt(usize),
    unique: bool = false,
};

pub fn ArrayField(comptime ElemT: type, comptime opts: ArrayOpts) type {
    return struct {
        pub const is_validated_field = true;
        pub const is_array_field = true;
        pub const Elem = ElemT;
        pub const min_items: usize = opts.min_items;
        pub const max_items: usize = opts.max_items;
        pub const openapi_type: []const u8 = "array";
        pub const openapi_format: ?[]const u8 = null;

        items: []const ElemT,

        pub fn validate(self: @This()) ?[]const u8 {
            if (self.items.len < opts.min_items) return "Array has too few items";
            if (self.items.len > opts.max_items) return "Array has too many items";
            if (opts.unique) {
                for (self.items, 0..) |a, i| {
                    for (self.items[i + 1 ..]) |b| {
                        if (elemEql(ElemT, a, b)) return "Array items must be unique";
                    }
                }
            }
            return null;
        }

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const parsed = try parseJsonValue([]const ElemT, allocator, source, options);
            return .{ .items = parsed };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try stringifyJsonValue(self.items, jw);
        }
    };
}

fn elemEql(comptime T: type, a: T, b: T) bool {
    if (T == []const u8 or T == []u8) return std.mem.eql(u8, a, b);
    if (@typeInfo(T) == .@"struct" and @hasField(T, "value")) {
        return elemEql(@TypeOf(a.value), a.value, b.value);
    }
    return std.meta.eql(a, b);
}

// ============================================================================
// Dynamic JSON Object Validator (for arbitrary key-value embedded objects)
// ============================================================================

pub const ObjectOpts = struct {
    min_keys: usize = 0,
    max_keys: usize = std.math.maxInt(usize),
    required_keys: []const []const u8 = &.{},
    allowed_keys: ?[]const []const u8 = null,
};

pub fn ObjectField(comptime opts: ObjectOpts) type {
    return struct {
        pub const is_validated_field = true;
        pub const ValueType = std.json.ObjectMap;
        pub const openapi_type: []const u8 = "object";
        pub const openapi_format: ?[]const u8 = null;

        map: std.json.ObjectMap,

        pub fn get(self: *const @This(), key: []const u8) ?std.json.Value {
            return self.map.get(key);
        }

        pub fn validate(self: @This()) ?[]const u8 {
            const count = self.map.count();
            if (count < opts.min_keys) return "Object has too few keys";
            if (count > opts.max_keys) return "Object has too many keys";

            inline for (opts.required_keys) |req_key| {
                if (!self.map.contains(req_key)) return "Missing required key: " ++ req_key;
            }

            if (opts.allowed_keys) |allowed| {
                var it = self.map.iterator();
                while (it.next()) |entry| {
                    var ok = false;
                    inline for (allowed) |ak| {
                        if (std.mem.eql(u8, entry.key_ptr.*, ak)) {
                            ok = true;
                            break;
                        }
                    }
                    if (!ok) return "Object contains an unrecognized key";
                }
            }
            return null;
        }

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const val = try std.json.Value.jsonParse(allocator, source, options);
            return switch (val) {
                .object => |obj| .{ .map = obj },
                else => error.UnexpectedToken,
            };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try jw.write(std.json.Value{ .object = self.map });
        }
    };
}

/// Shorthand for an unrestricted validated JSON object (`Record<string, unknown>` in `gen:ts`).
pub const JsonObjectField = ObjectField(.{});

// ============================================================================
// Recursive Struct Validator (supports nested structs, optionals, slices, arrays, & custom validate)
// ============================================================================

pub fn validateStruct(
    allocator: std.mem.Allocator,
    value: anytype,
    prefix: []const u8,
    errors: *std.ArrayList(FieldError),
) !void {
    const T = @TypeOf(value);
    const fields = @typeInfo(T).@"struct".fields;

    inline for (fields) |f| {
        const field_val = @field(value, f.name);
        const path = if (prefix.len == 0)
            f.name
        else
            try std.fmt.allocPrint(allocator, "{s}.{s}", .{ prefix, f.name });

        try validateValue(allocator, field_val, path, errors);
    }

    // Optional struct-level cross-field validator: `pub fn validate(self) ?[]const u8`
    if (@hasDecl(T, "validate")) {
        if (value.validate()) |err_msg| {
            try errors.append(allocator, .{
                .field = if (prefix.len == 0) "_root" else prefix,
                .message = err_msg,
            });
        }
    }
}

fn validateValue(
    allocator: std.mem.Allocator,
    val: anytype,
    path: []const u8,
    errors: *std.ArrayList(FieldError),
) !void {
    const FieldT = @TypeOf(val);
    switch (@typeInfo(FieldT)) {
        .optional => {
            if (val) |inner| {
                try validateValue(allocator, inner, path, errors);
            }
        },
        .@"struct" => {
            if (@hasDecl(FieldT, "is_validated_field")) {
                if (val.validate()) |err_msg| {
                    try errors.append(allocator, .{ .field = path, .message = err_msg });
                }
                if (@hasDecl(FieldT, "is_array_field")) {
                    for (val.items, 0..) |elem, idx| {
                        const elem_path = try std.fmt.allocPrint(allocator, "{s}[{d}]", .{ path, idx });
                        try validateValue(allocator, elem, elem_path, errors);
                    }
                }
            } else {
                try validateStruct(allocator, val, path, errors);
            }
        },
        .array => |arr| {
            if (arr.child != u8) {
                for (val, 0..) |elem, idx| {
                    const elem_path = try std.fmt.allocPrint(allocator, "{s}[{d}]", .{ path, idx });
                    try validateValue(allocator, elem, elem_path, errors);
                }
            }
        },
        .pointer => |ptr| {
            if (ptr.size == .slice and ptr.child != u8) {
                for (val, 0..) |elem, idx| {
                    const elem_path = try std.fmt.allocPrint(allocator, "{s}[{d}]", .{ path, idx });
                    try validateValue(allocator, elem, elem_path, errors);
                }
            }
        },
        else => {},
    }
}

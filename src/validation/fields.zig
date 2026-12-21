//! Comptime-typed validation fields and recursive struct validator.
//! Supports strings, emails, URLs, slugs, passwords, phones, ISO dates, choices,
//! booleans, bounded integers/floats, arrays, dynamic JSON objects, optionals, and cross-field rules.
//!
//! Zig 0.17.0 learning references:
//! - Compile-time type reflection (`@typeInfo`, `@hasDecl`, `@hasField`):
//!   https://ziglang.org/documentation/0.17.0/#Type-Reflection
//! - Compile-time generics (`fn(comptime opts: ...) type`):
//!   https://ziglang.org/documentation/0.17.0/#comptime
//! - `inline for` over struct fields: https://ziglang.org/documentation/0.17.0/#inline-for
//!
//! Assumptions & invariants:
//! - **Zero-allocation valid path**: `validateStruct` tracks nested field/array paths on the
//!   call stack via linked `PathNode` frames and only allocates a formatted path string
//!   (e.g. `"items[2].email"`) when a field actually fails validation.
//! - **Allocator lifetime**: Error path strings appended to `errors` are allocated with
//!   `allocator` (typically `req.arena`); top-level field names when `prefix.len == 0`
//!   return static comptime field-name slices directly without allocating.
//! - **ASCII & calendar simplifications**:
//!   - `StringField`, `SlugField`, `PasswordField`, `EmailField`, `PhoneField` validate ASCII bytes.
//!   - `DateField` validates `YYYY-MM-DD` syntax with `month` in `1..12` and `day` in `1..31`
//!     (use `korent.DateTime.parseDate` if strict per-month/leap-year calendar checks are needed).
//!   - `ArrayField.unique` uses pairwise O(N^2) comparison; intended for typical request arrays.

const std = @import("std");
const encoding = @import("../core/encoding.zig");

/// A single validation failure returned in 422 Unprocessable Entity responses.
pub const FieldError = struct {
    /// Dot/bracket path to the invalid field (e.g. `"email"`, `"items[2].title"`, or `"_root"`).
    field: []const u8,
    /// Human-readable validation error message.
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

/// Configuration options for `StringField`.
pub const StringOpts = struct {
    /// Minimum allowed byte length (default `0`).
    min_len: usize = 0,
    /// Maximum allowed byte length (default unbounded).
    max_len: usize = std.math.maxInt(usize),
    /// Rejects empty or whitespace-only strings when `true`.
    not_blank: bool = false,
    /// Restricts characters to ASCII letters and digits (`A-Z`, `a-z`, `0-9`) when `true`.
    alphanumeric: bool = false,
    /// Requires the string to start with this exact prefix when set.
    prefix: ?[]const u8 = null,
    /// Requires the string to end with this exact suffix when set.
    suffix: ?[]const u8 = null,
};

/// Validated string field for JSON bodies, forms, and query parameters.
///
/// Unwraps to `.value: []const u8`, validates length/content rules automatically in route
/// extractors (`korent.Body`, `korent.Form`, `korent.QueryParams`), and emits OpenAPI
/// `minLength`/`maxLength` constraints.
///
/// Example:
/// ```zig
/// const CreatePost = struct {
///     title: v.StringField(.{ .min_len = 3, .max_len = 200, .not_blank = true }),
///     handle: v.StringField(.{ .min_len = 2, .alphanumeric = true }),
/// };
/// ```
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

/// Validated email address field (`local@domain.tld`, max 254 bytes, no whitespace/control chars).
///
/// Emits OpenAPI `type: "string", format: "email"`. Access the raw slice via `.value`.
///
/// Example:
/// ```zig
/// const LoginInput = struct {
///     email: v.EmailField,
///     password: v.StringField(.{ .min_len = 8 }),
/// };
/// ```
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
            if (c <= 0x20 or c == 0x7f or std.ascii.isWhitespace(c)) return "Invalid email address";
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

/// Validated HTTP/HTTPS URL field (must start with `http://` or `https://` with a non-empty host).
///
/// Emits OpenAPI `type: "string", format: "uri"`. Access the raw slice via `.value`.
///
/// Example:
/// ```zig
/// website: ?v.UrlField = null,
/// ```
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
            if (c <= 0x20 or c == 0x7f or std.ascii.isWhitespace(c)) return "URL cannot contain whitespace or control characters";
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

/// Configuration options for `SlugField`.
pub const SlugOpts = struct {
    /// Minimum allowed slug length (default `1`).
    min_len: usize = 1,
    /// Maximum allowed slug length (default `100`).
    max_len: usize = 100,
};

/// Validated URL-safe slug field (lowercase ASCII `a-z`, `0-9`, and `-`; no leading/trailing hyphen).
///
/// Example:
/// ```zig
/// slug: v.SlugField(.{ .min_len = 2, .max_len = 80 }),
/// ```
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
            if (self.value.len > 0 and (self.value[0] == '-' or self.value[self.value.len - 1] == '-')) {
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

/// Configuration options for `PasswordField`.
pub const PasswordOpts = struct {
    /// Minimum password length (default `8`).
    min_len: usize = 8,
    /// Maximum password length (default `128`).
    max_len: usize = 128,
    /// Requires at least one uppercase ASCII letter (`A-Z`) when `true` (default `true`).
    require_upper: bool = true,
    /// Requires at least one lowercase ASCII letter (`a-z`) when `true` (default `true`).
    require_lower: bool = true,
    /// Requires at least one ASCII digit (`0-9`) when `true` (default `true`).
    require_digit: bool = true,
    /// Requires at least one non-alphanumeric symbol when `true` (default `false`).
    require_special: bool = false,
};

/// Validated password field with configurable length and character-class rules.
///
/// Emits OpenAPI `type: "string", format: "password"`.
///
/// Example:
/// ```zig
/// password: v.PasswordField(.{ .min_len = 10, .require_special = true }),
/// ```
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

/// Validated phone number field (7–15 digits; allows leading `+`, spaces, hyphens, and parentheses).
///
/// Example:
/// ```zig
/// phone: ?v.PhoneField = null,
/// ```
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

/// Validated ISO-8601 calendar date field (`YYYY-MM-DD`, including per-month day and leap-year checks).
///
/// Emits OpenAPI `type: "string", format: "date"`.
///
/// Example:
/// ```zig
/// birth_date: v.DateField,
/// ```
pub const DateField = struct {
    pub const is_validated_field = true;
    pub const ValueType = []const u8;
    pub const max_len: usize = 10;
    pub const openapi_type: []const u8 = "string";
    pub const openapi_format: ?[]const u8 = "date";
    value: []const u8,

    /// Validates ISO-8601 `YYYY-MM-DD` format and Gregorian calendar day bounds (including leap years).
    pub fn validate(self: @This()) ?[]const u8 {
        if (self.value.len != 10 or self.value[4] != '-' or self.value[7] != '-') {
            return "Date must be in YYYY-MM-DD format";
        }
        for ([_]usize{ 0, 1, 2, 3, 5, 6, 8, 9 }) |idx| {
            if (!std.ascii.isDigit(self.value[idx])) return "Date digits must be ASCII 0-9";
        }
        const year = std.fmt.parseInt(u16, self.value[0..4], 10) catch return "Invalid year";
        const month = std.fmt.parseInt(u8, self.value[5..7], 10) catch return "Invalid month";
        const day = std.fmt.parseInt(u8, self.value[8..10], 10) catch return "Invalid day";
        const is_leap = (year % 4 == 0 and year % 100 != 0) or (year % 400 == 0);
        const max_day: u8 = switch (month) {
            1, 3, 5, 7, 8, 10, 12 => 31,
            4, 6, 9, 11 => 30,
            2 => if (is_leap) 29 else 28,
            else => return "Month must be between 01 and 12",
        };
        if (day < 1 or day > max_day) return "Invalid calendar day for month";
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
///
/// Emits OpenAPI `enum` values and a TypeScript string union in `gen:ts`.
///
/// Example:
/// ```zig
/// role: v.ChoiceField(&.{ "admin", "editor", "member" }),
/// ```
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

/// Alias for `ChoiceField`.
pub const ChoicesField = ChoiceField;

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
    inline for (@typeInfo(OptsT).@"struct".field_names) |field_name| {
        if (!std.mem.eql(u8, field_name, "min") and !std.mem.eql(u8, field_name, "max") and !std.mem.eql(u8, field_name, "type")) {
            @compileError("Unknown IntField option: '" ++ field_name ++ "' (expected min, max, or type)");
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
    inline for (@typeInfo(OptsT).@"struct".field_names) |field_name| {
        if (!std.mem.eql(u8, field_name, "min") and !std.mem.eql(u8, field_name, "max") and !std.mem.eql(u8, field_name, "type")) {
            @compileError("Unknown FloatField option: '" ++ field_name ++ "' (expected min, max, or type)");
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

/// Configuration options for `ArrayField`.
pub const ArrayOpts = struct {
    /// Minimum number of elements required (default `0`).
    min_items: usize = 0,
    /// Maximum number of elements allowed (default unbounded).
    max_items: usize = std.math.maxInt(usize),
    /// Rejects duplicate elements when `true` (default `false`).
    unique: bool = false,
};

/// Validated array/list field with length bounds, optional uniqueness, and recursive element validation.
///
/// Access elements via `.items: []const ElemT`.
///
/// Example:
/// ```zig
/// tags: v.ArrayField(v.SlugField(.{}), .{ .min_items = 1, .max_items = 5, .unique = true }),
/// ```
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

/// Configuration options for `ObjectField`.
pub const ObjectOpts = struct {
    /// Minimum number of keys required in the JSON object (default `0`).
    min_keys: usize = 0,
    /// Maximum number of keys allowed in the JSON object (default unbounded).
    max_keys: usize = std.math.maxInt(usize),
    /// Keys that must be present in the JSON object.
    required_keys: []const []const u8 = &.{},
    /// Whitelist of permitted keys; any other key fails validation when non-null.
    allowed_keys: ?[]const []const u8 = null,
};

/// Validated dynamic JSON object field (`std.json.ObjectMap`) with key count and allow/require rules.
///
/// Access entries via `.get("key")` or `.map`. Emits `Record<string, unknown>` in `gen:ts`.
///
/// Example:
/// ```zig
/// metadata: v.ObjectField(.{ .max_keys = 10, .required_keys = &.{"source"} }),
/// ```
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
// Zero-Allocation Field Unwrapping (`Unwrapped(T)` & `unwrap(value)`)
// ============================================================================

/// Computes the plain Zig type corresponding to `T` with all Korent validated/model field
/// wrappers stripped (e.g. `StringField(...)` -> `[]const u8`, `?EmailField` -> `?[]const u8`,
/// `IntField(.{ .type = u8 })` -> `u8`, `ArrayField(E, ...)` -> `[]const E`, `ObjectField(...)` -> `std.json.ObjectMap`).
/// Recursively unwraps nested structs; structs containing no wrapped fields are returned as-is.
pub fn Unwrapped(comptime T: type) type {
    @setEvalBranchQuota(500_000);
    return switch (@typeInfo(T)) {
        .optional => |opt| ?Unwrapped(opt.child),
        .@"struct" => |s| blk: {
            if (@hasDecl(T, "is_validated_field") or @hasDecl(T, "is_db_field")) {
                if (@hasDecl(T, "is_array_field") and @hasDecl(T, "Elem")) {
                    break :blk []const T.Elem;
                }
                if (@hasDecl(T, "ValueType")) {
                    break :blk T.ValueType;
                }
                break :blk T;
            }
            if (s.field_names.len == 0) break :blk T;

            var any_changed = false;
            var types: [s.field_names.len]type = undefined;
            var attrs: [s.field_names.len]std.lang.Type.Struct.FieldAttributes = undefined;
            for (s.field_types, 0..) |FT, i| {
                const UT = Unwrapped(FT);
                types[i] = UT;
                attrs[i] = .{
                    .@"comptime" = false,
                    .@"align" = @alignOf(UT),
                    .default_value_ptr = null,
                };
                if (UT != FT) any_changed = true;
            }
            if (!any_changed) break :blk T;
            break :blk @Struct(.auto, null, s.field_names, &types, &attrs);
        },
        else => T,
    };
}

/// Unwraps a Korent validated/model field or struct containing wrapped fields into plain Zig values
/// with zero heap allocations.
pub fn unwrap(value: anytype) Unwrapped(@TypeOf(value)) {
    const T = @TypeOf(value);
    const OutT = Unwrapped(T);
    if (OutT == T) return value;

    return switch (@typeInfo(T)) {
        .optional => if (value) |inner| unwrap(inner) else null,
        .@"struct" => blk: {
            if (@hasDecl(T, "is_validated_field") or @hasDecl(T, "is_db_field")) {
                if (@hasDecl(T, "is_array_field") and @hasField(T, "items")) {
                    break :blk value.items;
                }
                if (@hasField(T, "value")) {
                    break :blk value.value;
                }
                if (@hasField(T, "map")) {
                    break :blk value.map;
                }
                break :blk value;
            }
            var out: OutT = undefined;
            inline for (@typeInfo(T).@"struct".field_names) |field_name| {
                @field(out, field_name) = unwrap(@field(value, field_name));
            }
            break :blk out;
        },
        else => value,
    };
}

// ============================================================================
// Recursive Struct Validator (Zero-Allocation Fast Path on Valid Inputs)
// ============================================================================

const PathSegment = union(enum) {
    field: []const u8,
    index: usize,
};

const PathNode = struct {
    parent: ?*const PathNode = null,
    seg: PathSegment,
};

fn materializePath(
    allocator: std.mem.Allocator,
    prefix: []const u8,
    leaf: ?*const PathNode,
) std.mem.Allocator.Error![]const u8 {
    const node = leaf orelse return if (prefix.len == 0) "_root" else prefix;

    // Fast path: top-level field with empty prefix returns the comptime field name slice directly.
    if (prefix.len == 0 and node.parent == null) {
        if (node.seg == .field) return node.seg.field;
    }

    var stack_nodes: [32]*const PathNode = undefined;
    var depth: usize = 0;
    var heap_nodes: std.ArrayList(*const PathNode) = .empty;
    defer heap_nodes.deinit(allocator);

    var cur: ?*const PathNode = node;
    while (cur) |n| {
        if (depth < stack_nodes.len and heap_nodes.items.len == 0) {
            stack_nodes[depth] = n;
            depth += 1;
        } else {
            if (heap_nodes.items.len == 0) {
                try heap_nodes.ensureTotalCapacity(allocator, depth + 8);
                try heap_nodes.appendSlice(allocator, stack_nodes[0..depth]);
            }
            try heap_nodes.append(allocator, n);
        }
        cur = n.parent;
    }
    const ordered = if (heap_nodes.items.len > 0) heap_nodes.items else stack_nodes[0..depth];

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, prefix.len + ordered.len * 12);
    if (prefix.len > 0) {
        try out.appendSlice(allocator, prefix);
    }

    var idx = ordered.len;
    while (idx > 0) {
        idx -= 1;
        switch (ordered[idx].seg) {
            .field => |name| {
                if (out.items.len > 0) try out.append(allocator, '.');
                try out.appendSlice(allocator, name);
            },
            .index => |arr_idx| {
                var num_buf: [20]u8 = undefined;
                const num_str = encoding.formatUintBuf(&num_buf, @intCast(arr_idx));
                try out.append(allocator, '[');
                try out.appendSlice(allocator, num_str);
                try out.append(allocator, ']');
            },
        }
    }

    return out.toOwnedSlice(allocator);
}

/// Validates every field of `value` recursively (including nested structs, optionals,
/// slices, arrays, and optional struct-level `pub fn validate(self) ?[]const u8`).
/// Performs zero heap allocations when all fields pass validation.
pub fn validateStruct(
    allocator: std.mem.Allocator,
    value: anytype,
    prefix: []const u8,
    errors: *std.ArrayList(FieldError),
) !void {
    try validateStructInner(allocator, value, prefix, null, errors);
}

fn validateStructInner(
    allocator: std.mem.Allocator,
    value: anytype,
    prefix: []const u8,
    parent_path: ?*const PathNode,
    errors: *std.ArrayList(FieldError),
) !void {
    const T = @TypeOf(value);
    const field_names = @typeInfo(T).@"struct".field_names;

    inline for (field_names) |field_name| {
        const field_val = @field(value, field_name);
        const node = PathNode{ .parent = parent_path, .seg = .{ .field = field_name } };
        try validateValue(allocator, field_val, prefix, &node, errors);
    }

    // Optional struct-level cross-field validator: `pub fn validate(self) ?[]const u8`
    if (@hasDecl(T, "validate")) {
        if (value.validate()) |err_msg| {
            try errors.append(allocator, .{
                .field = try materializePath(allocator, prefix, parent_path),
                .message = err_msg,
            });
        }
    }
}

fn validateValue(
    allocator: std.mem.Allocator,
    val: anytype,
    prefix: []const u8,
    path_node: *const PathNode,
    errors: *std.ArrayList(FieldError),
) !void {
    const FieldT = @TypeOf(val);
    switch (@typeInfo(FieldT)) {
        .optional => {
            if (val) |inner| {
                try validateValue(allocator, inner, prefix, path_node, errors);
            }
        },
        .@"struct" => {
            if (@hasDecl(FieldT, "is_validated_field")) {
                if (val.validate()) |err_msg| {
                    try errors.append(allocator, .{
                        .field = try materializePath(allocator, prefix, path_node),
                        .message = err_msg,
                    });
                }
                if (@hasDecl(FieldT, "is_array_field")) {
                    for (val.items, 0..) |elem, idx| {
                        const elem_node = PathNode{ .parent = path_node, .seg = .{ .index = idx } };
                        try validateValue(allocator, elem, prefix, &elem_node, errors);
                    }
                }
            } else {
                try validateStructInner(allocator, val, prefix, path_node, errors);
            }
        },
        .array => |arr| {
            if (arr.child != u8) {
                for (val, 0..) |elem, idx| {
                    const elem_node = PathNode{ .parent = path_node, .seg = .{ .index = idx } };
                    try validateValue(allocator, elem, prefix, &elem_node, errors);
                }
            }
        },
        .pointer => |ptr| {
            if (ptr.size == .slice and ptr.child != u8) {
                for (val, 0..) |elem, idx| {
                    const elem_node = PathNode{ .parent = path_node, .seg = .{ .index = idx } };
                    try validateValue(allocator, elem, prefix, &elem_node, errors);
                }
            }
        },
        else => {},
    }
}

//! Declarative Django-style model fields + comptime `CREATE TABLE` DDL generator,
//! alongside an Eloquent-style imperative `Blueprint` and `Schema` runner.
//!
//! Zig 0.17.0 references:
//! - Comptime type reflection (`@typeInfo`, `@TypeOf`): https://ziglang.org/documentation/0.17.0/#comptime
//! - Error handling & `errdefer`: https://ziglang.org/documentation/0.17.0/#errdefer
//! - `std.Io.Writer.Allocating`: https://ziglang.org/documentation/0.17.0/std/#std.Io.Writer.Allocating
//!
//! Assumptions & Invariants:
//! - Identifier validation (`validateIdentifier`) restricts table and column names to
//!   ASCII alphanumeric and underscores (`[A-Za-z0-9_]`), rejecting SQL injection via DDL names.
//! - Declarative model DDL (`createTableSql` / `dropTableSql`) executes at comptime into
//!   fixed string literals, so dialect quoting must be chosen at comptime.
//! - Imperative `Blueprint` methods append column/constraint specs into caller-provided
//!   allocators; callers own returned SQL slices from `toCreateSql`/`toAlterAddSql`.

const std = @import("std");
const Uuid = @import("../types/uuid.zig").Uuid;
const validation = @import("../validation/fields.zig");
const Database = @import("database.zig").Database;

/// Referential action applied when a referenced parent row is deleted.
///
/// Used with `ForeignKey(ParentModel, .{ .on_delete = ... })`:
/// ```zig
/// user_id: m.ForeignKey(User, .{ .on_delete = .cascade, .index = true }),
/// ```
pub const OnDelete = enum {
    /// Automatically delete child rows when the parent row is deleted (`ON DELETE CASCADE`).
    cascade,
    /// Set the foreign key column to `NULL` when the parent row is deleted (`ON DELETE SET NULL`).
    set_null,
    /// Prevent deleting the parent row while referencing child rows exist (`ON DELETE RESTRICT`).
    restrict,

    /// Returns the uppercase SQL keyword (`"CASCADE"`, `"SET NULL"`, or `"RESTRICT"`).
    pub fn toSql(self: OnDelete) []const u8 {
        return switch (self) {
            .cascade => "CASCADE",
            .set_null => "SET NULL",
            .restrict => "RESTRICT",
        };
    }
};

/// Declarative composite, partial, or functional index definition for model structs.
///
/// Declare `pub const indexes` on your model struct and Korent's `Schema.sync` / `autoMigration`
/// will emit the corresponding `CREATE [UNIQUE] INDEX IF NOT EXISTS ...` statements:
/// ```zig
/// const Post = struct {
///     pub const table_name = "posts";
///     pub const indexes = &[_]korent.Index{
///         .{ .columns = &.{ "user_id", "slug" }, .unique = true, .where = "deleted_at IS NULL" },
///         .{ .name = "uq_posts_lower_slug", .expressions = &.{ "user_id", "LOWER(slug)" }, .unique = true },
///     };
///     // ...
/// };
/// ```
pub const Index = struct {
    /// Column names included in the index in order (e.g. `&.{ "user_id", "slug" }`).
    columns: []const []const u8 = &.{},
    /// Raw SQL expressions for functional indexes (e.g. `&.{ "tenant_id", "LOWER(name)" }`).
    expressions: []const []const u8 = &.{},
    /// Optional explicit index name. Auto-generated from table + columns when `null`.
    name: ?[]const u8 = null,
    /// When `true`, creates a `UNIQUE INDEX`.
    unique: bool = false,
    /// Optional SQL `WHERE` predicate for partial indexes (e.g. `"deleted_at IS NULL"`).
    where: ?[]const u8 = null,
};

// ============================================================================
// Django-Style Declarative Model Fields (comptime DDL + validation + JSON)
// ============================================================================

fn isCallableDefault(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"fn" => true,
        .pointer => |p| p.size == .one and @typeInfo(p.child) == .@"fn",
        else => false,
    };
}

fn isStringLiteralOrSlice(comptime T: type) bool {
    if (T == []const u8 or T == []u8) return true;
    return switch (@typeInfo(T)) {
        .pointer => |p| switch (@typeInfo(p.child)) {
            .array => |a| a.child == u8,
            else => false,
        },
        else => false,
    };
}

fn checkAllowedOpts(comptime field_label: []const u8, comptime OptsT: type, comptime allowed: []const []const u8) void {
    inline for (@typeInfo(OptsT).@"struct".field_names) |fname| {
        var ok = false;
        inline for (allowed) |a| {
            if (std.mem.eql(u8, fname, a)) {
                ok = true;
                break;
            }
        }
        if (!ok) @compileError("Unknown models." ++ field_label ++ " option: '" ++ fname ++ "'");
    }
}

/// Configuration options for `UuidField`.
pub const UuidFieldOpts = struct {
    /// Marks this column as `PRIMARY KEY`.
    primary_key: bool = false,
    /// Adds a `UNIQUE` constraint to the column.
    unique: bool = false,
    /// Creates a non-unique B-tree index on this column during `Schema.sync`.
    index: bool = false,
    /// Optional raw SQL `DEFAULT` expression (e.g. `"gen_random_uuid()"`) OR a Zig generator
    /// function (e.g. `korent.Uuid.v4`, `fn () Uuid`, `fn (std.Io) Uuid`, or `fn (std.mem.Allocator) !Uuid`).
    /// Fields with a default may be omitted in `Model(T).create(...)`.
    default: ?[]const u8 = null,
};

/// UUID model field (`UUID` in PostgreSQL, RFC 4122 `korent.Uuid` in Zig & JSON).
///
/// Wraps a `korent.Uuid` in `.value` and serializes directly as a hyphenated UUID string
/// in JSON responses and OpenAPI schemas (`type: "string", format: "uuid"`).
///
/// `.default` accepts either a SQL expression (`"gen_random_uuid()"`) or a Zig function
/// (such as `korent.Uuid.v4` or a custom generator):
/// ```zig
/// const User = struct {
///     pub const table_name = "users";
///     id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
/// };
/// ```
pub fn UuidField(comptime opts: anytype) type {
    const OptsT = @TypeOf(opts);
    comptime checkAllowedOpts("UuidField", OptsT, &.{ "primary_key", "unique", "index", "default" });
    const primary_key_val: bool = if (@hasField(OptsT, "primary_key")) opts.primary_key else false;
    const unique_val: bool = if (@hasField(OptsT, "unique")) opts.unique else false;
    const index_val: bool = if (@hasField(OptsT, "index")) opts.index else false;
    const has_fn = comptime @hasField(OptsT, "default") and isCallableDefault(@TypeOf(opts.default));
    const default_sql_val: ?[]const u8 = if (@hasField(OptsT, "default") and !has_fn) blk: {
        const DefT = @TypeOf(opts.default);
        if (DefT == @TypeOf(null)) break :blk null;
        if (@typeInfo(DefT) == .optional) break :blk opts.default;
        if (isStringLiteralOrSlice(DefT)) break :blk opts.default;
        @compileError("UuidField .default must be a SQL expression string or a Zig generator function");
    } else null;

    return struct {
        pub const is_db_field = true;
        pub const ValueType = Uuid;
        pub const sql_type: []const u8 = "UUID";
        pub const is_primary: bool = primary_key_val;
        pub const is_unique: bool = unique_val;
        pub const is_indexed: bool = index_val;
        pub const default_sql: ?[]const u8 = default_sql_val;
        pub const default_fn = if (has_fn) opts.default else null;

        value: Uuid,

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            return .{ .value = try Uuid.jsonParse(allocator, source, options) };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try self.value.jsonStringify(jw);
        }
    };
}

/// Configuration options for `CharField`.
pub const CharFieldOpts = struct {
    /// Minimum allowed byte length when validated (default `0`).
    min_len: usize = 0,
    /// Maximum allowed length; also sets the SQL column type to `VARCHAR(max_len)` (default `255`).
    max_len: u16 = 255,
    /// Rejects strings that are empty or contain only whitespace when `true`.
    not_blank: bool = false,
    /// Restricts characters to ASCII letters and digits (`A-Z`, `a-z`, `0-9`) when `true`.
    alphanumeric: bool = false,
    /// Requires the string to start with this prefix when set.
    prefix: ?[]const u8 = null,
    /// Requires the string to end with this suffix when set.
    suffix: ?[]const u8 = null,
    /// Marks this column as `PRIMARY KEY`.
    primary_key: bool = false,
    /// Adds a `UNIQUE` constraint to the column.
    unique: bool = false,
    /// Creates a non-unique B-tree index on this column during `Schema.sync`.
    index: bool = false,
    /// Optional SQL string default (quoted automatically, e.g. `.default = "member"` -> `DEFAULT 'member'`)
    /// OR a Zig generator function (`fn () []const u8`, `fn (std.mem.Allocator) ![]const u8`, etc.).
    default: ?[]const u8 = null,
};

/// Bounded string model field (`VARCHAR(max_len)` in SQL) with built-in request validation and JSON support.
///
/// Combines DDL metadata (`VARCHAR(N)`, `UNIQUE`, `PRIMARY KEY`, `DEFAULT`) with `validation.StringField`
/// rules (`min_len`, `max_len`, `not_blank`, `alphanumeric`, `prefix`, `suffix`) and OpenAPI schema generation.
/// `.default` accepts either a string literal or a Zig generator function.
///
/// Example:
/// ```zig
/// const User = struct {
///     pub const table_name = "users";
///     username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
///     role: m.CharField(.{ .max_len = 32, .default = "member" }),
///     code: m.CharField(.{ .max_len = 32, .default = generateInviteCode }),
/// };
/// ```
pub fn CharField(comptime opts: anytype) type {
    const OptsT = @TypeOf(opts);
    comptime checkAllowedOpts("CharField", OptsT, &.{
        "min_len", "max_len", "not_blank", "alphanumeric", "prefix", "suffix",
        "primary_key", "unique", "index", "default",
    });
    const min_len_val: usize = if (@hasField(OptsT, "min_len")) opts.min_len else 0;
    const max_len_val: u16 = if (@hasField(OptsT, "max_len")) opts.max_len else 255;
    const not_blank_val: bool = if (@hasField(OptsT, "not_blank")) opts.not_blank else false;
    const alphanumeric_val: bool = if (@hasField(OptsT, "alphanumeric")) opts.alphanumeric else false;
    const prefix_val: ?[]const u8 = if (@hasField(OptsT, "prefix")) opts.prefix else null;
    const suffix_val: ?[]const u8 = if (@hasField(OptsT, "suffix")) opts.suffix else null;
    const primary_key_val: bool = if (@hasField(OptsT, "primary_key")) opts.primary_key else false;
    const unique_val: bool = if (@hasField(OptsT, "unique")) opts.unique else false;
    const index_val: bool = if (@hasField(OptsT, "index")) opts.index else false;
    const has_fn = comptime @hasField(OptsT, "default") and isCallableDefault(@TypeOf(opts.default));
    const default_sql_val: ?[]const u8 = if (@hasField(OptsT, "default") and !has_fn) blk: {
        const DefT = @TypeOf(opts.default);
        if (DefT == @TypeOf(null)) break :blk null;
        if (@typeInfo(DefT) == .optional) break :blk if (opts.default) |d| "'" ++ d ++ "'" else null;
        if (isStringLiteralOrSlice(DefT)) break :blk "'" ++ opts.default ++ "'";
        @compileError("CharField .default must be a string literal or a Zig generator function");
    } else null;

    const Validator = validation.StringField(.{
        .min_len = min_len_val,
        .max_len = max_len_val,
        .not_blank = not_blank_val,
        .alphanumeric = alphanumeric_val,
        .prefix = prefix_val,
        .suffix = suffix_val,
    });
    return struct {
        pub const is_db_field = true;
        pub const is_validated_field = true;
        pub const ValueType = []const u8;
        pub const sql_type: []const u8 = std.fmt.comptimePrint("VARCHAR({d})", .{max_len_val});
        pub const is_primary: bool = primary_key_val;
        pub const is_unique: bool = unique_val;
        pub const is_indexed: bool = index_val;
        pub const default_sql: ?[]const u8 = default_sql_val;
        pub const default_fn = if (has_fn) opts.default else null;
        pub const min_len: usize = min_len_val;
        pub const max_len: usize = max_len_val;
        pub const openapi_type: []const u8 = "string";
        pub const openapi_format: ?[]const u8 = null;

        value: []const u8,

        pub fn validate(self: @This()) ?[]const u8 {
            return (Validator{ .value = self.value }).validate();
        }

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const raw = try validation.parseJsonValue([]const u8, allocator, source, options);
            return .{ .value = raw };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try validation.stringifyJsonValue(self.value, jw);
        }
    };
}

/// Configuration options for `EmailField`.
pub const EmailFieldOpts = struct {
    /// Adds a `UNIQUE` constraint to the email column.
    unique: bool = false,
    /// Creates a non-unique B-tree index on this column during `Schema.sync`.
    index: bool = false,
};

/// Email model field (`VARCHAR(255)` in SQL) with built-in email validation and OpenAPI `format: "email"`.
///
/// Validates basic email syntax (`local@domain.tld`, no whitespace/control chars, max 254 bytes)
/// and serializes directly as a JSON string.
///
/// Example:
/// ```zig
/// email: m.EmailField(.{ .unique = true }),
/// ```
pub fn EmailField(comptime opts: EmailFieldOpts) type {
    return struct {
        pub const is_db_field = true;
        pub const is_validated_field = true;
        pub const ValueType = []const u8;
        pub const sql_type: []const u8 = "VARCHAR(255)";
        pub const is_primary: bool = false;
        pub const is_unique: bool = opts.unique;
        pub const is_indexed: bool = opts.index;
        pub const default_sql: ?[]const u8 = null;
        pub const openapi_type: []const u8 = "string";
        pub const openapi_format: ?[]const u8 = "email";

        value: []const u8,

        pub fn validate(self: @This()) ?[]const u8 {
            return (validation.EmailField{ .value = self.value }).validate();
        }

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const raw = try validation.parseJsonValue([]const u8, allocator, source, options);
            return .{ .value = raw };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try validation.stringifyJsonValue(self.value, jw);
        }
    };
}

/// Configuration options for `TextField`.
pub const TextFieldOpts = struct {
    /// Marks this column as `PRIMARY KEY`.
    primary_key: bool = false,
    /// Optional SQL string default (quoted automatically, e.g. `.default = ""` -> `DEFAULT ''`).
    default: ?[]const u8 = null,
    /// Creates a non-unique B-tree index on this column during `Schema.sync`.
    index: bool = false,
};

/// Unbounded text model field (`TEXT` in SQL, `[]const u8` in Zig & JSON).
///
/// Use for long-form content (article bodies, bios, password hashes, serialized blobs).
/// Wrap in `?m.TextField(.{})` to make the column nullable.
///
/// Example:
/// ```zig
/// body: m.TextField(.{}),
/// bio: ?m.TextField(.{}) = null,
/// ```
pub fn TextField(comptime opts: anytype) type {
    const OptsT = @TypeOf(opts);
    comptime checkAllowedOpts("TextField", OptsT, &.{ "primary_key", "default", "index" });
    const primary_key_val: bool = if (@hasField(OptsT, "primary_key")) opts.primary_key else false;
    const index_val: bool = if (@hasField(OptsT, "index")) opts.index else false;
    const has_fn = comptime @hasField(OptsT, "default") and isCallableDefault(@TypeOf(opts.default));
    const default_sql_val: ?[]const u8 = if (@hasField(OptsT, "default") and !has_fn) blk: {
        const DefT = @TypeOf(opts.default);
        if (DefT == @TypeOf(null)) break :blk null;
        if (@typeInfo(DefT) == .optional) break :blk if (opts.default) |d| "'" ++ d ++ "'" else null;
        if (isStringLiteralOrSlice(DefT)) break :blk "'" ++ opts.default ++ "'";
        @compileError("TextField .default must be a string literal or a Zig generator function");
    } else null;

    return struct {
        pub const is_db_field = true;
        pub const ValueType = []const u8;
        pub const sql_type: []const u8 = "TEXT";
        pub const is_primary: bool = primary_key_val;
        pub const is_unique: bool = false;
        pub const is_indexed: bool = index_val;
        pub const default_sql: ?[]const u8 = default_sql_val;
        pub const default_fn = if (has_fn) opts.default else null;

        value: []const u8,

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const raw = try validation.parseJsonValue([]const u8, allocator, source, options);
            return .{ .value = raw };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try validation.stringifyJsonValue(self.value, jw);
        }
    };
}

/// Configuration options for `BoolField`.
pub const BoolFieldOpts = struct {
    /// Optional SQL boolean default (`true` -> `DEFAULT true`, `false` -> `DEFAULT false`)
    /// OR a Zig generator function (`fn () bool`, etc.).
    /// Fields with a default may be omitted in `Model(T).create(...)`.
    default: ?bool = null,
    /// Creates a non-unique B-tree index on this column during `Schema.sync`.
    index: bool = false,
};

/// Boolean model field (`BOOLEAN` in SQL, `bool` in Zig & JSON).
///
/// Example:
/// ```zig
/// is_active: m.BoolField(.{ .default = true }),
/// published: m.BoolField(.{ .default = false, .index = true }),
/// ```
pub fn BoolField(comptime opts: anytype) type {
    const OptsT = @TypeOf(opts);
    comptime checkAllowedOpts("BoolField", OptsT, &.{ "default", "index" });
    const index_val: bool = if (@hasField(OptsT, "index")) opts.index else false;
    const has_fn = comptime @hasField(OptsT, "default") and isCallableDefault(@TypeOf(opts.default));
    const default_sql_val: ?[]const u8 = if (@hasField(OptsT, "default") and !has_fn) blk: {
        const DefT = @TypeOf(opts.default);
        if (DefT == @TypeOf(null)) break :blk null;
        if (@typeInfo(DefT) == .optional) break :blk if (opts.default) |d| (if (d) "true" else "false") else null;
        const d: bool = opts.default;
        break :blk if (d) "true" else "false";
    } else null;

    return struct {
        pub const is_db_field = true;
        pub const ValueType = bool;
        pub const sql_type: []const u8 = "BOOLEAN";
        pub const is_primary: bool = false;
        pub const is_unique: bool = false;
        pub const is_indexed: bool = index_val;
        pub const default_sql: ?[]const u8 = default_sql_val;
        pub const default_fn = if (has_fn) opts.default else null;

        value: bool,

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            return .{ .value = try validation.parseJsonValue(bool, allocator, source, options) };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try validation.stringifyJsonValue(self.value, jw);
        }
    };
}

/// Typed integer model field with comptime range validation and SQL type mapping.
///
/// Defaults to `i32` (`INTEGER` in PostgreSQL). Pass `.type = u8` / `i16` / `i64` (or any Zig int)
/// to pick the backing integer type (`SMALLINT`, `INTEGER`, or `BIGINT`).
///
/// Supported options in `opts`:
/// - `.type`: Zig integer type (default `i32`).
/// - `.min` / `.max`: Inclusive validation bounds.
/// - `.primary_key`: Marks column as `PRIMARY KEY` (default `false`).
/// - `.unique`: Adds `UNIQUE` constraint (default `false`).
/// - `.index`: Creates a B-tree index during `Schema.sync` (default `false`).
/// - `.default`: Integer literal or raw SQL default expression (e.g. `.default = 0`).
///
/// Example:
/// ```zig
/// views: m.IntField(.{ .default = 0 }),
/// rating: m.IntField(.{ .min = 1, .max = 5, .type = u8 }),
/// ```
pub fn IntField(comptime opts: anytype) type {
    const OptsT = @TypeOf(opts);
    inline for (@typeInfo(OptsT).@"struct".field_names) |field_name| {
        if (!std.mem.eql(u8, field_name, "min") and
            !std.mem.eql(u8, field_name, "max") and
            !std.mem.eql(u8, field_name, "primary_key") and
            !std.mem.eql(u8, field_name, "unique") and
            !std.mem.eql(u8, field_name, "index") and
            !std.mem.eql(u8, field_name, "default") and
            !std.mem.eql(u8, field_name, "type"))
        {
            @compileError("Unknown models.IntField option: '" ++ field_name ++ "'");
        }
    }
    const T: type = if (@hasField(OptsT, "type")) opts.type else i32;
    const min_bound: T = if (@hasField(OptsT, "min")) opts.min else std.math.minInt(T);
    const max_bound: T = if (@hasField(OptsT, "max")) opts.max else std.math.maxInt(T);
    const primary_key_val: bool = if (@hasField(OptsT, "primary_key")) opts.primary_key else false;
    const unique_val: bool = if (@hasField(OptsT, "unique")) opts.unique else false;
    const index_val: bool = if (@hasField(OptsT, "index")) opts.index else false;
    const has_fn = comptime @hasField(OptsT, "default") and isCallableDefault(@TypeOf(opts.default));
    const default_sql_val: ?[]const u8 = if (@hasField(OptsT, "default") and !has_fn) blk: {
        const DefT = @TypeOf(opts.default);
        if (DefT == @TypeOf(null)) break :blk null;
        if (isStringLiteralOrSlice(DefT)) {
            break :blk opts.default;
        }
        const d: T = opts.default;
        break :blk std.fmt.comptimePrint("{d}", .{d});
    } else null;

    const Validator = validation.IntField(.{ .min = min_bound, .max = max_bound, .type = T });
    return struct {
        pub const is_db_field = true;
        pub const is_validated_field = true;
        pub const ValueType = T;
        pub const has_int_bounds = true;
        pub const min_val: i64 = @intCast(min_bound);
        pub const max_val: i64 = @intCast(max_bound);
        pub const sql_type: []const u8 = pgIntSqlType(T);
        pub const is_primary: bool = primary_key_val;
        pub const is_unique: bool = unique_val;
        pub const is_indexed: bool = index_val;
        pub const default_sql: ?[]const u8 = default_sql_val;
        pub const default_fn = if (has_fn) opts.default else null;
        pub const openapi_type: []const u8 = "integer";
        pub const openapi_format: ?[]const u8 = null;

        value: T,

        pub fn validate(self: @This()) ?[]const u8 {
            return (Validator{ .value = self.value }).validate();
        }

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            return .{ .value = try validation.parseJsonValue(T, allocator, source, options) };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try validation.stringifyJsonValue(self.value, jw);
        }
    };
}

/// Configuration options for `TimestampField`.
pub const TimestampFieldOpts = struct {
    /// When `true`, emits `DEFAULT NOW()` in SQL so the column can be omitted in `Model(T).create(...)`.
    auto_now_add: bool = false,
    /// Creates a non-unique B-tree index on this column during `Schema.sync`.
    index: bool = false,
};

/// Timestamp model field (`TIMESTAMPTZ` in PostgreSQL, Unix epoch `i64` in Zig & JSON).
///
/// Set `.auto_now_add = true` to let PostgreSQL populate the column via `DEFAULT NOW()` on insert.
///
/// Example:
/// ```zig
/// created_at: m.TimestampField(.{ .auto_now_add = true, .index = true }),
/// ```
pub fn TimestampField(comptime opts: TimestampFieldOpts) type {
    return struct {
        pub const is_db_field = true;
        pub const ValueType = i64;
        pub const sql_type: []const u8 = "TIMESTAMPTZ";
        pub const is_primary: bool = false;
        pub const is_unique: bool = false;
        pub const is_indexed: bool = opts.index;
        pub const default_sql: ?[]const u8 = if (opts.auto_now_add) "NOW()" else null;

        value: i64,

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            return .{ .value = try validation.parseJsonValue(i64, allocator, source, options) };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try validation.stringifyJsonValue(self.value, jw);
        }
    };
}

/// Configuration options for `ForeignKey`.
pub const ForeignKeyOpts = struct {
    /// Target column name on `ParentModel`'s table (default `"id"`).
    ref_column: []const u8 = "id",
    /// Referential action on parent deletion (`OnDelete.cascade`, `.set_null`, `.restrict`, or `null` for none).
    on_delete: ?OnDelete = .cascade,
    /// Creates a non-unique B-tree index on this foreign key column during `Schema.sync` (recommended).
    index: bool = false,
};

/// Declarative Django-style foreign key referencing `ParentModel` (`UUID` + `FOREIGN KEY (...) REFERENCES ...`).
///
/// Automatically wires table-level `FOREIGN KEY` DDL in `createTableSql` / `Schema.sync` and
/// enables N+1-free relation loading via `ModelRegistry`.
///
/// Example:
/// ```zig
/// const Post = struct {
///     pub const table_name = "posts";
///     id: m.UuidField(.{ .primary_key = true }),
///     user_id: m.ForeignKey(User, .{ .on_delete = .cascade, .index = true }),
/// };
/// ```
pub fn ForeignKey(comptime ParentModel: type, comptime opts: ForeignKeyOpts) type {
    return struct {
        pub const is_db_field = true;
        pub const is_foreign_key = true;
        pub const fk_model: type = ParentModel;
        pub const ValueType = Uuid;
        pub const sql_type: []const u8 = "UUID";
        pub const is_primary: bool = false;
        pub const is_unique: bool = false;
        pub const is_indexed: bool = opts.index;
        pub const default_sql: ?[]const u8 = null;
        pub const fk_table: []const u8 = ParentModel.table_name;
        pub const fk_column: []const u8 = opts.ref_column;
        pub const fk_on_delete: ?OnDelete = opts.on_delete;

        value: Uuid,

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            return .{ .value = try Uuid.jsonParse(allocator, source, options) };
        }

        pub fn jsonStringify(self: @This(), jw: anytype) !void {
            try self.value.jsonStringify(jw);
        }
    };
}

// ============================================================================
// Comptime Auto-DDL Generator (Django-style: Struct -> CREATE TABLE SQL)
// ============================================================================

fn columnConstraintSuffix(
    comptime is_primary: bool,
    comptime is_nullable: bool,
    comptime is_unique: bool,
    comptime default_expr: ?[]const u8,
) []const u8 {
    var suffix: []const u8 = "";
    if (is_primary) suffix = suffix ++ " PRIMARY KEY";
    if (!is_nullable and !is_primary) suffix = suffix ++ " NOT NULL";
    if (is_unique) suffix = suffix ++ " UNIQUE";
    if (default_expr) |def| suffix = suffix ++ " DEFAULT " ++ def;
    return suffix;
}

/// Generates `CREATE TABLE IF NOT EXISTS ...` PostgreSQL DDL at comptime directly from a model struct `T`.
/// Supports Django-style `korent.db.*Field`, `korent.validation.*Field`, `Uuid`, and plain Zig types (`?T` = nullable).
pub fn createTableSql(comptime T: type) []const u8 {
    return comptime blk: {
        @setEvalBranchQuota(500_000);
        const s = @typeInfo(T).@"struct";
        var sql: []const u8 = "CREATE TABLE IF NOT EXISTS " ++ T.table_name ++ " (\n";
        var fk_clauses: []const u8 = "";

        for (s.field_names, s.field_types, 0..) |field_name, FieldT, i| {
            if (i > 0) sql = sql ++ ",\n";

            const is_nullable = @typeInfo(FieldT) == .optional;
            const BaseT = if (is_nullable) @typeInfo(FieldT).optional.child else FieldT;

            const col_sql_type = inferSqlType(BaseT);
            const is_primary = if (@typeInfo(BaseT) == .@"struct" and @hasDecl(BaseT, "is_db_field"))
                BaseT.is_primary
            else
                std.mem.eql(u8, field_name, "id");
            const is_unique = if (@typeInfo(BaseT) == .@"struct" and @hasDecl(BaseT, "is_db_field"))
                BaseT.is_unique
            else
                false;
            const default_expr: ?[]const u8 = if (@typeInfo(BaseT) == .@"struct" and @hasDecl(BaseT, "is_db_field"))
                BaseT.default_sql
            else
                null;

            sql = sql ++ "    " ++ field_name ++ " " ++ col_sql_type;
            sql = sql ++ columnConstraintSuffix(is_primary, is_nullable, is_unique, default_expr);

            if (@typeInfo(BaseT) == .@"struct" and @hasDecl(BaseT, "is_foreign_key")) {
                fk_clauses = fk_clauses ++ ",\n    FOREIGN KEY (" ++ field_name ++ ") REFERENCES " ++ BaseT.fk_table ++ "(" ++ BaseT.fk_column ++ ")";
                if (BaseT.fk_on_delete) |act| {
                    fk_clauses = fk_clauses ++ " ON DELETE " ++ act.toSql();
                }
            }
        }

        break :blk sql ++ fk_clauses ++ "\n);";
    };
}

fn pgIntSqlType(comptime T: type) []const u8 {
    const info = @typeInfo(T).int;
    if (info.signedness == .signed) {
        if (info.bits <= 16) return "SMALLINT";
        if (info.bits <= 32) return "INTEGER";
        if (info.bits <= 64) return "BIGINT";
    } else {
        if (info.bits <= 15) return "SMALLINT";
        if (info.bits <= 31) return "INTEGER";
        if (info.bits <= 63) return "BIGINT";
    }
    @compileError("Integer type too wide for PostgreSQL BIGINT: " ++ @typeName(T));
}

fn inferSqlType(comptime T: type) []const u8 {
    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "is_db_field")) {
        return T.sql_type;
    }
    if (T == Uuid) return "UUID";
    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "is_validated_field")) {
        if (@hasDecl(T, "ValueType") and T.ValueType != []const u8) {
            return inferSqlType(T.ValueType);
        }
        if (@hasDecl(T, "max_len") and T.max_len < std.math.maxInt(usize)) {
            return std.fmt.comptimePrint("VARCHAR({d})", .{T.max_len});
        }
        return "VARCHAR(255)";
    }
    if (T == []const u8 or T == []u8) return "TEXT";
    if (T == bool) return "BOOLEAN";
    return switch (@typeInfo(T)) {
        .int => pgIntSqlType(T),
        .float => "DOUBLE PRECISION",
        else => "TEXT",
    };
}

// ============================================================================
// Imperative Schema Runner (supports both Auto-DDL `sync(Model)` & manual Blueprint)
// ============================================================================

pub const Column = struct {
    name: []const u8,
    sql_type: []const u8,
    is_primary: bool = false,
    is_unique: bool = false,
    is_nullable: bool = false,
    default_expr: ?[]const u8 = null,

    pub fn primary(self: *Column) *Column {
        self.is_primary = true;
        return self;
    }
    pub fn unique(self: *Column) *Column {
        self.is_unique = true;
        return self;
    }
    pub fn nullable(self: *Column) *Column {
        self.is_nullable = true;
        return self;
    }
    pub fn default(self: *Column, expr: []const u8) *Column {
        self.default_expr = expr;
        return self;
    }
};

fn appendColumnConstraints(
    buf: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    col: Column,
    include_primary: bool,
) !void {
    if (include_primary and col.is_primary) try buf.appendSlice(allocator, " PRIMARY KEY");
    if (!col.is_nullable and !col.is_primary) try buf.appendSlice(allocator, " NOT NULL");
    if (col.is_unique) try buf.appendSlice(allocator, " UNIQUE");
    if (col.default_expr) |def| {
        try buf.appendSlice(allocator, " DEFAULT ");
        try buf.appendSlice(allocator, def);
    }
}

pub const ForeignKeyDef = struct {
    column: []const u8,
    ref_column: []const u8 = "id",
    ref_table: []const u8 = "",
    on_delete: ?OnDelete = null,

    pub fn references(self: *ForeignKeyDef, col: []const u8) *ForeignKeyDef {
        self.ref_column = col;
        return self;
    }
    pub fn on(self: *ForeignKeyDef, table: []const u8) *ForeignKeyDef {
        self.ref_table = table;
        return self;
    }
    pub fn onDelete(self: *ForeignKeyDef, action: OnDelete) *ForeignKeyDef {
        self.on_delete = action;
        return self;
    }
};

pub const Blueprint = struct {
    allocator: std.mem.Allocator,
    table_name: []const u8,
    columns: std.ArrayList(Column) = .empty,
    foreign_keys: std.ArrayList(ForeignKeyDef) = .empty,

    pub fn init(allocator: std.mem.Allocator, table_name: []const u8) Blueprint {
        return .{ .allocator = allocator, .table_name = table_name };
    }

    fn addCol(self: *Blueprint, name: []const u8, sql_type: []const u8) !*Column {
        try self.columns.append(self.allocator, .{ .name = name, .sql_type = sql_type });
        return &self.columns.items[self.columns.items.len - 1];
    }

    pub fn uuid(self: *Blueprint, name: []const u8) !*Column {
        return self.addCol(name, "UUID");
    }
    pub fn string(self: *Blueprint, name: []const u8, max_len: u16) !*Column {
        return self.addCol(name, try std.fmt.allocPrint(self.allocator, "VARCHAR({d})", .{max_len}));
    }
    pub fn text(self: *Blueprint, name: []const u8) !*Column {
        return self.addCol(name, "TEXT");
    }
    pub fn integer(self: *Blueprint, name: []const u8) !*Column {
        return self.addCol(name, "INTEGER");
    }
    pub fn bigInt(self: *Blueprint, name: []const u8) !*Column {
        return self.addCol(name, "BIGINT");
    }
    pub fn boolean(self: *Blueprint, name: []const u8) !*Column {
        return self.addCol(name, "BOOLEAN");
    }
    pub fn timestamp(self: *Blueprint, name: []const u8) !*Column {
        return self.addCol(name, "TIMESTAMPTZ");
    }
    pub fn timestamps(self: *Blueprint) !void {
        _ = (try self.timestamp("created_at")).default("NOW()");
        _ = (try self.timestamp("updated_at")).default("NOW()");
    }
    pub fn foreign(self: *Blueprint, column: []const u8) !*ForeignKeyDef {
        try self.foreign_keys.append(self.allocator, .{ .column = column });
        return &self.foreign_keys.items[self.foreign_keys.items.len - 1];
    }

    /// Validates that a dynamic SQL identifier contains only `[a-zA-Z0-9_]` and does not start with a digit.
    pub fn validateIdentifier(ident: []const u8) !void {
        if (ident.len == 0 or ident.len > 63) return error.InvalidSqlIdentifier;
        if (std.ascii.isDigit(ident[0])) return error.InvalidSqlIdentifier;
        for (ident) |c| {
            if (!std.ascii.isAlphanumeric(c) and c != '_') return error.InvalidSqlIdentifier;
        }
    }

    pub fn toCreateSql(self: *const Blueprint) ![]u8 {
        try validateIdentifier(self.table_name);
        var buf: std.ArrayList(u8) = .empty;
        const a = self.allocator;
        errdefer buf.deinit(a);

        try buf.appendSlice(a, "CREATE TABLE ");
        try buf.appendSlice(a, self.table_name);
        try buf.appendSlice(a, " (\n");

        for (self.columns.items, 0..) |col, i| {
            try validateIdentifier(col.name);
            if (i > 0) try buf.appendSlice(a, ",\n");
            try buf.appendSlice(a, "    ");
            try buf.appendSlice(a, col.name);
            try buf.appendSlice(a, " ");
            try buf.appendSlice(a, col.sql_type);
            try appendColumnConstraints(&buf, a, col, true);
        }

        for (self.foreign_keys.items) |fk| {
            try validateIdentifier(fk.column);
            try validateIdentifier(fk.ref_table);
            try validateIdentifier(fk.ref_column);
            try buf.appendSlice(a, ",\n    FOREIGN KEY (");
            try buf.appendSlice(a, fk.column);
            try buf.appendSlice(a, ") REFERENCES ");
            try buf.appendSlice(a, fk.ref_table);
            try buf.appendSlice(a, "(");
            try buf.appendSlice(a, fk.ref_column);
            try buf.appendSlice(a, ")");
            if (fk.on_delete) |act| {
                try buf.appendSlice(a, " ON DELETE ");
                try buf.appendSlice(a, act.toSql());
            }
        }

        try buf.appendSlice(a, "\n);");
        return buf.toOwnedSlice(a);
    }
    /// Generates `ALTER TABLE <table> ADD COLUMN IF NOT EXISTS ...` SQL for every column in this Blueprint.
    pub fn toAlterAddSql(self: *const Blueprint) ![]u8 {
        try validateIdentifier(self.table_name);
        var buf: std.ArrayList(u8) = .empty;
        const a = self.allocator;
        errdefer buf.deinit(a);

        for (self.columns.items, 0..) |col, i| {
            try validateIdentifier(col.name);
            if (i > 0) try buf.append(a, '\n');
            try buf.appendSlice(a, "ALTER TABLE ");
            try buf.appendSlice(a, self.table_name);
            try buf.appendSlice(a, " ADD COLUMN IF NOT EXISTS ");
            try buf.appendSlice(a, col.name);
            try buf.append(a, ' ');
            try buf.appendSlice(a, col.sql_type);
            try appendColumnConstraints(&buf, a, col, false);
            try buf.append(a, ';');
        }
        return buf.toOwnedSlice(a);
    }

    /// Generates `CREATE [UNIQUE] INDEX IF NOT EXISTS <name> ON <table> (<cols>);`.
    pub fn buildIndexSql(
        allocator: std.mem.Allocator,
        table_name: []const u8,
        index_name: []const u8,
        columns: []const []const u8,
        unique_idx: bool,
    ) ![]u8 {
        try validateIdentifier(table_name);
        try validateIdentifier(index_name);
        if (columns.len == 0) return error.InvalidSqlIdentifier;

        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(allocator);
        try buf.appendSlice(allocator, if (unique_idx) "CREATE UNIQUE INDEX IF NOT EXISTS " else "CREATE INDEX IF NOT EXISTS ");
        try buf.appendSlice(allocator, index_name);
        try buf.appendSlice(allocator, " ON ");
        try buf.appendSlice(allocator, table_name);
        try buf.appendSlice(allocator, " (");
        for (columns, 0..) |col, i| {
            try validateIdentifier(col);
            if (i > 0) try buf.appendSlice(allocator, ", ");
            try buf.appendSlice(allocator, col);
        }
        try buf.appendSlice(allocator, ");");
        return buf.toOwnedSlice(allocator);
    }
};

pub const Schema = struct {
    db: Database,
    allocator: std.mem.Allocator,

    /// Django-style: auto-creates the table directly from a Zig Model struct at comptime.
    pub fn sync(self: *Schema, comptime ModelT: type) !void {
        const sql = comptime createTableSql(ModelT);
        _ = try self.db.exec(sql, &.{});

        const model_s = @typeInfo(ModelT).@"struct";
        inline for (model_s.field_names, model_s.field_types) |field_name, FieldT| {
            const BaseT = if (@typeInfo(FieldT) == .optional) @typeInfo(FieldT).optional.child else FieldT;
            if (@typeInfo(BaseT) == .@"struct" and @hasDecl(BaseT, "is_db_field")) {
                if (@hasDecl(BaseT, "is_indexed") and BaseT.is_indexed and !BaseT.is_unique and !BaseT.is_primary) {
                    const index_name = try std.fmt.allocPrint(self.allocator, "idx_{s}_{s}", .{ ModelT.table_name, field_name });
                    defer self.allocator.free(index_name);
                    try self.createIndex(ModelT.table_name, index_name, &.{field_name}, false);
                }
            }
        }

        if (@hasDecl(ModelT, "indexes")) {
            inline for (ModelT.indexes) |idx| {
                if (idx.columns.len == 0 and idx.expressions.len == 0) {
                    @compileError("Model " ++ @typeName(ModelT) ++ " has an index with neither columns nor expressions");
                }
                inline for (idx.columns) |col| {
                    if (!@hasField(ModelT, col)) {
                        @compileError("Index column '" ++ col ++ "' does not exist on model " ++ @typeName(ModelT));
                    }
                }
                const auto_name = comptime blk: {
                    if (idx.name) |n| break :blk n;
                    if (idx.columns.len == 0) {
                        @compileError("Functional/expression index on " ++ @typeName(ModelT) ++ " requires an explicit .name");
                    }
                    var nm: []const u8 = (if (idx.unique) "uq_" else "idx_") ++ ModelT.table_name;
                    for (idx.columns) |col| nm = nm ++ "_" ++ col;
                    break :blk nm;
                };
                try self.createIndexEx(ModelT.table_name, auto_name, idx.columns, idx.expressions, idx.unique, idx.where);
            }
        }
    }

    /// Eloquent-style: creates a table using an imperative Blueprint closure.
    pub fn create(
        self: *Schema,
        table_name: []const u8,
        comptime build_fn: *const fn (*Blueprint) anyerror!void,
    ) !void {
        var bp = Blueprint.init(self.allocator, table_name);
        try build_fn(&bp);
        const sql = try bp.toCreateSql();
        _ = try self.db.exec(sql, &.{});
    }

    /// Adds new columns to an existing table using a Blueprint closure.
    pub fn alter(
        self: *Schema,
        table_name: []const u8,
        comptime build_fn: *const fn (*Blueprint) anyerror!void,
    ) !void {
        var bp = Blueprint.init(self.allocator, table_name);
        try build_fn(&bp);
        const sql = try bp.toAlterAddSql();
        if (sql.len > 0) _ = try self.db.exec(sql, &.{});
    }

    /// Drops a single column if it exists.
    pub fn dropColumn(self: *Schema, table_name: []const u8, column_name: []const u8) !void {
        try Blueprint.validateIdentifier(table_name);
        try Blueprint.validateIdentifier(column_name);
        const sql = try std.fmt.allocPrint(self.allocator, "ALTER TABLE {s} DROP COLUMN IF EXISTS {s};", .{ table_name, column_name });
        _ = try self.db.exec(sql, &.{});
    }

    /// Creates an index (or unique index) on `table_name(columns...)`.
    pub fn createIndex(
        self: *Schema,
        table_name: []const u8,
        index_name: []const u8,
        columns: []const []const u8,
        unique_idx: bool,
    ) !void {
        const sql = try Blueprint.buildIndexSql(self.allocator, table_name, index_name, columns, unique_idx);
        defer self.allocator.free(sql);
        _ = try self.db.exec(sql, &.{});
    }

    /// Creates a composite, functional/expression, or partial (`WHERE ...`) index on `table_name`.
    pub fn createIndexEx(
        self: *Schema,
        table_name: []const u8,
        index_name: []const u8,
        columns: []const []const u8,
        expressions: []const []const u8,
        unique_idx: bool,
        where_clause: ?[]const u8,
    ) !void {
        try Blueprint.validateIdentifier(table_name);
        try Blueprint.validateIdentifier(index_name);
        if (columns.len == 0 and expressions.len == 0) return error.InvalidSqlIdentifier;

        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(self.allocator);
        try buf.appendSlice(self.allocator, if (unique_idx) "CREATE UNIQUE INDEX IF NOT EXISTS " else "CREATE INDEX IF NOT EXISTS ");
        try buf.appendSlice(self.allocator, index_name);
        try buf.appendSlice(self.allocator, " ON ");
        try buf.appendSlice(self.allocator, table_name);
        try buf.appendSlice(self.allocator, " (");

        var item_idx: usize = 0;
        for (columns) |col| {
            try Blueprint.validateIdentifier(col);
            if (item_idx > 0) try buf.appendSlice(self.allocator, ", ");
            try buf.appendSlice(self.allocator, col);
            item_idx += 1;
        }
        for (expressions) |expr| {
            if (item_idx > 0) try buf.appendSlice(self.allocator, ", ");
            try buf.appendSlice(self.allocator, expr);
            item_idx += 1;
        }
        try buf.append(self.allocator, ')');
        if (where_clause) |w| {
            try buf.appendSlice(self.allocator, " WHERE ");
            try buf.appendSlice(self.allocator, w);
        }
        try buf.append(self.allocator, ';');
        _ = try self.db.exec(buf.items, &.{});
    }

    /// Drops an index if it exists.
    pub fn dropIndex(self: *Schema, index_name: []const u8) !void {
        try Blueprint.validateIdentifier(index_name);
        const sql = try std.fmt.allocPrint(self.allocator, "DROP INDEX IF EXISTS {s};", .{index_name});
        _ = try self.db.exec(sql, &.{});
    }

    pub fn dropIfExists(self: *Schema, table_name: []const u8) !void {
        try Blueprint.validateIdentifier(table_name);
        const sql = if (self.db.dialect == .postgres)
            try std.fmt.allocPrint(self.allocator, "DROP TABLE IF EXISTS {s} CASCADE;", .{table_name})
        else
            try std.fmt.allocPrint(self.allocator, "DROP TABLE IF EXISTS {s};", .{table_name});
        _ = try self.db.exec(sql, &.{});
    }
};

// ============================================================================
// Schema-Diff Introspection & Migration Generator (`make:migration --diff`)
// ============================================================================

/// Comptime column descriptor extracted from a Korent model struct field.
pub const ColumnSpec = struct {
    name: []const u8,
    sql_type: []const u8,
    nullable: bool,
    primary_key: bool,
    unique: bool,
    default_sql: ?[]const u8,
};

/// Comptime model descriptor used by `diffModels` and `Config.models`.
pub const ModelSchema = struct {
    table_name: []const u8,
    create_sql: []const u8,
    columns: []const ColumnSpec,
};

/// Extracts a comptime `ModelSchema` descriptor from a model struct `T`.
pub fn modelSchema(comptime T: type) ModelSchema {
    return comptime blk: {
        @setEvalBranchQuota(500_000);
        const s = @typeInfo(T).@"struct";
        var cols: [s.field_names.len]ColumnSpec = undefined;
        for (s.field_names, s.field_types, 0..) |field_name, FieldT, i| {
            const is_nullable = @typeInfo(FieldT) == .optional;
            const BaseT = if (is_nullable) @typeInfo(FieldT).optional.child else FieldT;
            cols[i] = .{
                .name = field_name,
                .sql_type = inferSqlType(BaseT),
                .nullable = is_nullable,
                .primary_key = if (@typeInfo(BaseT) == .@"struct" and @hasDecl(BaseT, "is_db_field"))
                    BaseT.is_primary
                else
                    std.mem.eql(u8, field_name, "id"),
                .unique = if (@typeInfo(BaseT) == .@"struct" and @hasDecl(BaseT, "is_db_field"))
                    BaseT.is_unique
                else
                    false,
                .default_sql = if (@typeInfo(BaseT) == .@"struct" and @hasDecl(BaseT, "is_db_field"))
                    BaseT.default_sql
                else
                    null,
            };
        }
        const final_cols = cols;
        break :blk .{
            .table_name = T.table_name,
            .create_sql = createTableSql(T),
            .columns = &final_cols,
        };
    };
}

/// Converts a comptime tuple of model types into a `[]const ModelSchema` slice for `Config.models`
/// (enabling `zig build run -- make:migration <name> --diff`).
///
/// Example:
/// ```zig
/// .models = korent.Models(.{ User, Post }),
/// ```
pub fn Models(comptime model_types: anytype) []const ModelSchema {
    const tuple = switch (@typeInfo(@TypeOf(model_types))) {
        .@"struct" => |t| if (t.is_tuple) t else @compileError("Models() expects a tuple literal"),
        else => @compileError("Models() expects a tuple literal"),
    };
    const Storage = struct {
        const items: [tuple.field_names.len]ModelSchema = blk: {
            @setEvalBranchQuota(500_000);
            var out: [tuple.field_names.len]ModelSchema = undefined;
            for (tuple.field_names, 0..) |fname, i| {
                const M = @field(model_types, fname);
                out[i] = modelSchema(M);
            }
            break :blk out;
        };
    };
    return &Storage.items;
}

pub const AddedColumn = struct {
    table_name: []const u8,
    column: ColumnSpec,
};

pub const DroppedColumn = struct {
    table_name: []const u8,
    column_name: []u8,
};

/// Result of comparing registered `ModelSchema` definitions against the live database schema.
pub const SchemaDiff = struct {
    create_tables: []ModelSchema,
    add_columns: []AddedColumn,
    drop_columns: []DroppedColumn,

    pub fn isEmpty(self: SchemaDiff) bool {
        return self.create_tables.len == 0 and self.add_columns.len == 0 and self.drop_columns.len == 0;
    }

    pub fn deinit(self: SchemaDiff, allocator: std.mem.Allocator) void {
        allocator.free(self.create_tables);
        allocator.free(self.add_columns);
        for (self.drop_columns) |dc| allocator.free(dc.column_name);
        allocator.free(self.drop_columns);
    }
};

/// Introspects the column names of `table_name` in `db`. Returns `null` if the table does not exist.
pub fn inspectTableColumns(allocator: std.mem.Allocator, db: Database, table_name: []const u8) !?[][]u8 {
    try Blueprint.validateIdentifier(table_name);
    var query_arena = std.heap.ArenaAllocator.init(allocator);
    defer query_arena.deinit();
    const qalloc = query_arena.allocator();

    const rows = switch (db.dialect) {
        .postgres => try db.queryAll(
            qalloc,
            "SELECT column_name FROM information_schema.columns WHERE table_schema = 'public' AND table_name = $1 ORDER BY ordinal_position",
            &.{.{ .text = table_name }},
        ),
        .sqlite => blk: {
            const sql = try std.fmt.allocPrint(qalloc, "PRAGMA table_info({s})", .{table_name});
            break :blk try db.queryAll(qalloc, sql, &.{});
        },
        .mysql => try db.queryAll(
            qalloc,
            "SELECT column_name FROM information_schema.columns WHERE table_schema = DATABASE() AND table_name = ? ORDER BY ordinal_position",
            &.{.{ .text = table_name }},
        ),
    };

    if (rows.len == 0) return null;
    const col_idx: usize = if (db.dialect == .sqlite) 1 else 0;

    var cols = try allocator.alloc([]u8, rows.len);
    var filled: usize = 0;
    errdefer {
        for (cols[0..filled]) |c| allocator.free(c);
        allocator.free(cols);
    }
    for (rows, 0..) |row, i| {
        const name = try row.get([]const u8, col_idx, qalloc);
        cols[i] = try allocator.dupe(u8, name);
        filled += 1;
    }
    return cols;
}

/// Compares `models` against the live tables/columns in `db` and returns a `SchemaDiff`.
pub fn diffModels(allocator: std.mem.Allocator, db: Database, models: []const ModelSchema) !SchemaDiff {
    var create_tables: std.ArrayList(ModelSchema) = .empty;
    errdefer create_tables.deinit(allocator);
    var add_columns: std.ArrayList(AddedColumn) = .empty;
    errdefer add_columns.deinit(allocator);
    var drop_columns: std.ArrayList(DroppedColumn) = .empty;
    errdefer {
        for (drop_columns.items) |dc| allocator.free(dc.column_name);
        drop_columns.deinit(allocator);
    }

    for (models) |model| {
        const existing_opt = try inspectTableColumns(allocator, db, model.table_name);
        if (existing_opt == null) {
            try create_tables.append(allocator, model);
            continue;
        }
        const existing = existing_opt.?;
        defer {
            for (existing) |c| allocator.free(c);
            allocator.free(existing);
        }

        // Columns present in model but missing in DB -> ADD COLUMN
        for (model.columns) |col| {
            var found = false;
            for (existing) |db_col| {
                if (std.ascii.eqlIgnoreCase(db_col, col.name)) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                try add_columns.append(allocator, .{ .table_name = model.table_name, .column = col });
            }
        }

        // Columns present in DB but absent from model -> candidate DROP COLUMN
        for (existing) |db_col| {
            var found = false;
            for (model.columns) |col| {
                if (std.ascii.eqlIgnoreCase(db_col, col.name)) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                try drop_columns.append(allocator, .{
                    .table_name = model.table_name,
                    .column_name = try allocator.dupe(u8, db_col),
                });
            }
        }
    }

    return .{
        .create_tables = try create_tables.toOwnedSlice(allocator),
        .add_columns = try add_columns.toOwnedSlice(allocator),
        .drop_columns = try drop_columns.toOwnedSlice(allocator),
    };
}

/// Renders a ready-to-run Zig `korent.Migration` file from a computed `SchemaDiff`.
pub fn renderDiffMigration(
    allocator: std.mem.Allocator,
    version: i64,
    name: []const u8,
    diff: SchemaDiff,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    try out.appendSlice(allocator, "const korent = @import(\"korent\");\n\n");
    try out.appendSlice(allocator, "pub const migration: korent.Migration = .{\n");
    const ver_line = try std.fmt.allocPrint(allocator, "    .version = {d},\n    .name = \"{s}\",\n    .up = up,\n    .down = down,\n}};\n\n", .{ version, name });
    defer allocator.free(ver_line);
    try out.appendSlice(allocator, ver_line);

    try out.appendSlice(allocator, "fn up(s: *korent.Schema) !void {\n");
    for (diff.create_tables) |tbl| {
        const line = try std.fmt.allocPrint(allocator, "    _ = try s.db.exec(\n        \\\\{s}\n    , &.{{}});\n", .{tbl.create_sql});
        defer allocator.free(line);
        try out.appendSlice(allocator, line);
    }
    for (diff.add_columns) |ac| {
        const null_sql = if (ac.column.nullable or ac.column.default_sql != null) "" else " NOT NULL";
        const def_sql = if (ac.column.default_sql) |d| try std.fmt.allocPrint(allocator, " DEFAULT {s}", .{d}) else try allocator.dupe(u8, "");
        defer allocator.free(def_sql);
        const line = try std.fmt.allocPrint(
            allocator,
            "    _ = try s.db.exec(\"ALTER TABLE {s} ADD COLUMN {s} {s}{s}{s};\", &.{{}});\n",
            .{ ac.table_name, ac.column.name, ac.column.sql_type, null_sql, def_sql },
        );
        defer allocator.free(line);
        try out.appendSlice(allocator, line);
    }
    for (diff.drop_columns) |dc| {
        const line = try std.fmt.allocPrint(
            allocator,
            "    // Column removed from model (uncomment to drop):\n    // _ = try s.db.exec(\"ALTER TABLE {s} DROP COLUMN {s};\", &.{{}});\n",
            .{ dc.table_name, dc.column_name },
        );
        defer allocator.free(line);
        try out.appendSlice(allocator, line);
    }
    try out.appendSlice(allocator, "}\n\nfn down(s: *korent.Schema) !void {\n");
    var i = diff.add_columns.len;
    while (i > 0) {
        i -= 1;
        const ac = diff.add_columns[i];
        const line = try std.fmt.allocPrint(
            allocator,
            "    _ = try s.db.exec(\"ALTER TABLE {s} DROP COLUMN {s};\", &.{{}});\n",
            .{ ac.table_name, ac.column.name },
        );
        defer allocator.free(line);
        try out.appendSlice(allocator, line);
    }
    var t = diff.create_tables.len;
    while (t > 0) {
        t -= 1;
        const line = try std.fmt.allocPrint(allocator, "    try s.dropIfExists(\"{s}\");\n", .{diff.create_tables[t].table_name});
        defer allocator.free(line);
        try out.appendSlice(allocator, line);
    }
    try out.appendSlice(allocator, "}\n");

    return out.toOwnedSlice(allocator);
}

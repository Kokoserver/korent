//! Comptime ORM (`Model(T)`) generating SQL queries directly from Zig structs.
//! Database-agnostic: works with any `Database` driver (PostgreSQL, SQLite, MySQL, or mock).
//! Supports full CRUD (`create`, `update`, `findById`, `findBy`, `all`, `deleteById`, `count`),
//! comptime projections (`exclude`, `select`, `Omit`, `Pick` from `projection.zig`),
//! and relationships (`hasMany`, `hasOne`, `belongsTo`, `ModelRegistry`).
//!
//! Zig 0.17.0 learning references:
//! - Compile-time SQL generation (`comptime`): https://ziglang.org/documentation/0.17.0/#comptime
//! - `inline for` & `@typeInfo`: https://ziglang.org/documentation/0.17.0/#inline-for
//! - Pointer/alignment casts (`@ptrCast`, `@alignCast`): https://ziglang.org/documentation/0.17.0/#Type-Coercion
//!
//! Assumptions & invariants:
//! - **Primary key**: `findById`, `update`, `deleteById`, and `ModelRegistry` relations
//!   assume the model struct has a primary key column named `id`.
//! - **Hidden-field contract**: Read queries (`findById`, `findBy`, `all`, `hasMany`, `hasOne`,
//!   `belongsTo`) return `OmitHidden(T)` by default; mutating queries (`create`, `update`,
//!   `upsert`) return full `T` (which `ctx.ok`/`ctx.created` wrap in `PublicView` before JSON output).
//! - **Arena allocator assumption**: `WithAllocator` methods allocate hydrated slices/strings
//!   from `allocator` (typically `req.arena` via `RequestDatabase`) and do not expose `deinit`.
//! - **PostgreSQL clauses**: `insertSqlFor`, `updateSql`, and `upsertSql` emit `RETURNING` /
//!   `ON CONFLICT` syntax (valid on PostgreSQL and modern SQLite; MySQL drivers would need custom overrides).

const std = @import("std");
const db_iface = @import("database.zig");
const projection = @import("projection.zig");
const encoding = @import("../core/encoding.zig");
const Value = db_iface.Value;
const Row = db_iface.Row;
const BaseModel = Model;

pub const Omit = projection.Omit;
pub const Pick = projection.Pick;
pub const OmitHidden = projection.OmitHidden;
pub const OmitHiddenAnd = projection.OmitHiddenAnd;
pub const OmitHiddenExcept = projection.OmitHiddenExcept;
pub const includesAllHiddenFields = projection.includesAllHiddenFields;
pub const hidden_fields_marker = projection.hidden_fields_marker;

/// Read-only ORM projection for `Model(T).exclude()` and `Model(T).select(...)`.
pub fn ProjectedModel(comptime BaseT: type, comptime OutT: type) type {
    const cols = projection.columnList(OutT);
    const select_all_sql = "SELECT " ++ cols ++ " FROM " ++ BaseT.table_name;
    const select_by_id_sql = select_all_sql ++ " WHERE id = $1 LIMIT 1";

    return struct {
        pub const Output = OutT;
        pub const sql = struct {
            pub const select_all = select_all_sql;
            pub const select_by_id = select_by_id_sql;
        };

        pub fn findBySql(comptime col: std.meta.FieldEnum(BaseT)) []const u8 {
            return select_all_sql ++ " WHERE " ++ @tagName(col) ++ " = $1 LIMIT 1";
        }

        pub fn findById(source: anytype, id: anytype) !?OutT {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return findByIdWithAllocator(request_db.database, request_db.allocator, id);
        }

        pub fn findByIdWithAllocator(source: anytype, allocator: std.mem.Allocator, id: anytype) !?OutT {
            const db = try db_iface.resolveDatabase(source);
            const q = db_iface.sqlForDialect(select_by_id_sql, db.dialect);
            const row = (try db.queryOne(allocator, q, &.{Value.from(id)})) orelse return null;
            return try hydrateStruct(OutT, row, allocator);
        }

        pub fn findBy(source: anytype, comptime col: std.meta.FieldEnum(BaseT), value: anytype) !?OutT {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return findByWithAllocator(request_db.database, request_db.allocator, col, value);
        }

        pub fn findByWithAllocator(source: anytype, allocator: std.mem.Allocator, comptime col: std.meta.FieldEnum(BaseT), value: anytype) !?OutT {
            const db = try db_iface.resolveDatabase(source);
            const q = db_iface.sqlForDialect(comptime findBySql(col), db.dialect);
            const row = (try db.queryOne(allocator, q, &.{Value.from(value)})) orelse return null;
            return try hydrateStruct(OutT, row, allocator);
        }

        /// Explicitly opts into reading every field on the base model.
        pub fn includeAll() type {
            return ProjectedModel(BaseT, BaseT);
        }

        /// Excludes model-hidden fields by default, plus any explicitly listed fields.
        pub fn excludeFields(comptime excluded: []const std.meta.FieldEnum(BaseT)) type {
            if (comptime includesAllHiddenFields(BaseT, OutT)) {
                return ProjectedModel(BaseT, Omit(BaseT, excluded));
            }
            return ProjectedModel(BaseT, OmitHiddenAnd(BaseT, excluded));
        }

        /// Selects fields, rejecting hidden columns unless the query opted into `includeAll()`.
        pub fn select(comptime included: []const std.meta.FieldEnum(BaseT)) type {
            if (comptime !includesAllHiddenFields(BaseT, OutT) and @hasDecl(BaseT, "hidden")) {
                inline for (included) |field| {
                    inline for (BaseT.hidden) |hidden_name| {
                        if (std.mem.eql(u8, @tagName(field), hidden_name)) {
                            @compileError("Cannot select hidden field '" ++ hidden_name ++ "' by default; use includeAll().select(...)");
                        }
                    }
                }
            }
            return ProjectedModel(BaseT, Pick(BaseT, included));
        }

        pub fn all(source: anytype) ![]OutT {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return allWithAllocator(request_db.database, request_db.allocator);
        }

        pub fn allWithAllocator(source: anytype, allocator: std.mem.Allocator) ![]OutT {
            const db = try db_iface.resolveDatabase(source);
            const rows = try db.queryAll(allocator, select_all_sql, &.{});
            const items = try allocator.alloc(OutT, rows.len);
            for (rows, 0..) |row, i| {
                items[i] = try hydrateStruct(OutT, row, allocator);
            }
            return items;
        }
    };
}

/// Hydrates any Zig struct `OutT` from a driver-neutral `Row`.
pub fn hydrateStruct(comptime OutT: type, row: Row, allocator: std.mem.Allocator) !OutT {
    const out_s = @typeInfo(OutT).@"struct";
    var item: OutT = undefined;
    inline for (out_s.field_names, out_s.field_types, 0..) |field_name, FieldT, i| {
        @field(item, field_name) = try row.get(FieldT, i, allocator);
    }
    return item;
}

/// Pagination options for `hasManyPaginated` and relation queries.
pub const LoadOptions = struct {
    /// Maximum number of child rows to return (`LIMIT`).
    limit: ?usize = null,
    /// Number of child rows to skip (`OFFSET`).
    offset: ?usize = null,
};

fn foreignKeyModel(comptime FieldT: type) type {
    const BaseT = if (@typeInfo(FieldT) == .optional) @typeInfo(FieldT).optional.child else FieldT;
    if (@typeInfo(BaseT) == .@"struct" and @hasDecl(BaseT, "is_foreign_key")) {
        return BaseT.fk_model;
    }
    return void;
}

fn findForeignKeyField(comptime SourceT: type, comptime TargetT: type) ?[]const u8 {
    comptime var name: ?[]const u8 = null;
    const src_s = @typeInfo(SourceT).@"struct";
    inline for (src_s.field_names, src_s.field_types) |field_name, FieldT| {
        if (foreignKeyModel(FieldT) == TargetT) {
            if (name != null) {
                @compileError("Multiple foreign keys from " ++ @typeName(SourceT) ++ " to " ++ @typeName(TargetT) ++ "; specify a foreign-key field");
            }
            name = field_name;
        }
    }
    return name;
}

fn fieldValue(value: anytype) if (@typeInfo(@TypeOf(value)) == .@"struct" and @hasField(@TypeOf(value), "value")) @TypeOf(value.value) else @TypeOf(value) {
    if (@typeInfo(@TypeOf(value)) == .@"struct" and @hasField(@TypeOf(value), "value")) return value.value;
    return value;
}

fn sliceElementType(comptime SliceT: type) type {
    return switch (@typeInfo(SliceT)) {
        .pointer => |pointer| switch (pointer.size) {
            .slice, .many => pointer.child,
            .one => switch (@typeInfo(pointer.child)) {
                .array => |array| array.child,
                else => @compileError("Batch relation loading expects a slice of parent models"),
            },
            .c => @compileError("Batch relation loading expects a slice of parent models"),
        },
        else => @compileError("Batch relation loading expects a slice of parent models"),
    };
}

fn valuesEqual(left: Value, right: Value) bool {
    if (std.meta.activeTag(left) != std.meta.activeTag(right)) return false;
    return switch (left) {
        .null => true,
        .bool => |value| value == right.bool,
        .int => |value| value == right.int,
        .float => |value| value == right.float,
        .text => |value| std.mem.eql(u8, value, right.text),
        .blob => |value| std.mem.eql(u8, value, right.blob),
        .uuid => |value| std.mem.eql(u8, &value, &right.uuid),
    };
}

fn fetchByValues(comptime T: type, comptime OutT: type, db: db_iface.Database, allocator: std.mem.Allocator, comptime column: []const u8, values: []const Value) ![]OutT {
    if (values.len == 0) return try allocator.alloc(OutT, 0);

    const columns = projection.columnList(OutT);
    const prefix = "SELECT " ++ columns ++ " FROM " ++ T.table_name ++ " WHERE " ++ column ++ " IN (";

    var sql: std.ArrayList(u8) = .empty;
    defer sql.deinit(allocator);
    try sql.ensureTotalCapacity(allocator, prefix.len + values.len * 6 + 1);
    sql.appendSliceAssumeCapacity(prefix);
    for (values, 0..) |_, i| {
        if (i > 0) try sql.appendSlice(allocator, ", ");
        if (db.dialect == .postgres) {
            var num_buf: [20]u8 = undefined;
            const num_str = encoding.formatUintBuf(&num_buf, @intCast(i + 1));
            try sql.append(allocator, '$');
            try sql.appendSlice(allocator, num_str);
        } else {
            try sql.append(allocator, '?');
        }
    }
    try sql.append(allocator, ')');

    const rows = try db.queryAll(allocator, sql.items, values);
    const items = try allocator.alloc(OutT, rows.len);
    for (rows, 0..) |row, i| {
        items[i] = try hydrateStruct(OutT, row, allocator);
    }
    return items;
}

fn isRegisteredModel(comptime Models: anytype, comptime TargetT: type) bool {
    inline for (Models) |Candidate| {
        if (Candidate == TargetT) return true;
    }
    return false;
}

fn relationValueType(comptime ParentT: type, comptime RelatedT: type, comptime Models: anytype) type {
    if (!isRegisteredModel(Models, RelatedT)) {
        @compileError(@typeName(RelatedT) ++ " is not registered in ModelRegistry");
    }
    const belongs_to = findForeignKeyField(ParentT, RelatedT) != null;
    const has_many = findForeignKeyField(RelatedT, ParentT) != null;
    if (belongs_to and has_many) {
        @compileError("Cannot infer relation direction because both model types reference each other");
    }
    if (belongs_to) return ?OmitHidden(RelatedT);
    if (has_many) return []OmitHidden(RelatedT);
    @compileError("No ForeignKey relation between " ++ @typeName(ParentT) ++ " and " ++ @typeName(RelatedT));
}

fn relationFieldName(comptime ParentT: type, comptime RelatedT: type) []const u8 {
    if (findForeignKeyField(ParentT, RelatedT)) |field_name| {
        return if (std.mem.endsWith(u8, field_name, "_id"))
            field_name[0 .. field_name.len - "_id".len]
        else
            field_name;
    }
    return RelatedT.table_name;
}

fn nestedResultType(comptime ParentOutT: type, comptime ParentT: type, comptime RelatedT: type, comptime Models: anytype) type {
    const value_type = relationValueType(ParentT, RelatedT, Models);
    return projection.withFieldType(ParentOutT, relationFieldName(ParentT, RelatedT), value_type);
}

/// Compile-time registry for type-safe relation loading.
pub fn ModelRegistry(comptime Models: anytype) type {
    return struct {
        pub fn Model(comptime ParentT: type) type {
            return struct {
                /// Loads the related model inferred from ForeignKey metadata.
                pub fn load(
                    comptime RelatedT: type,
                    source: anytype,
                    parent: anytype,
                ) !nestedResultType(@TypeOf(parent), ParentT, RelatedT, Models) {
                    const OutT = nestedResultType(@TypeOf(parent), ParentT, RelatedT, Models);
                    const relation_name = comptime relationFieldName(ParentT, RelatedT);
                    const belongs_to_field = comptime findForeignKeyField(ParentT, RelatedT);
                    if (comptime belongs_to_field != null) {
                        const fk_name = belongs_to_field.?;
                        const related = try BaseModel(RelatedT).findById(source, fieldValue(@field(parent, fk_name)));
                        return projection.withFieldValue(OutT, parent, relation_name, related, projection.modelHiddenFields(ParentT));
                    }

                    const fk_name = comptime findForeignKeyField(RelatedT, ParentT) orelse unreachable;
                    const fk_col = @field(std.meta.FieldEnum(RelatedT), fk_name);
                    const related = try BaseModel(ParentT).hasMany(source, RelatedT, fk_col, fieldValue(parent.id));
                    return projection.withFieldValue(OutT, parent, relation_name, related, projection.modelHiddenFields(ParentT));
                }

                /// Loads a has-many relation with optional pagination.
                pub fn loadWithOptions(
                    comptime ChildT: type,
                    source: anytype,
                    parent: anytype,
                    options: LoadOptions,
                ) !nestedResultType(@TypeOf(parent), ParentT, ChildT, Models) {
                    if (comptime findForeignKeyField(ParentT, ChildT) != null) {
                        @compileError("loadWithOptions only supports has-many relations; use load for belongs-to");
                    }
                    const OutT = nestedResultType(@TypeOf(parent), ParentT, ChildT, Models);
                    const relation_name = comptime relationFieldName(ParentT, ChildT);
                    const fk_name = comptime findForeignKeyField(ChildT, ParentT) orelse unreachable;
                    const fk_col = @field(std.meta.FieldEnum(ChildT), fk_name);
                    const related = try BaseModel(ParentT).hasManyPaginated(source, ChildT, fk_col, fieldValue(parent.id), options);
                    return projection.withFieldValue(OutT, parent, relation_name, related, projection.modelHiddenFields(ParentT));
                }

                /// Batch-loads one relation for a slice of parents with one related-row query.
                /// Deduplicates non-null lookup IDs to minimize `IN ($1..$N)` parameter counts.
                pub fn loadMany(
                    comptime RelatedT: type,
                    source: anytype,
                    parents: anytype,
                ) ![]nestedResultType(sliceElementType(@TypeOf(parents)), ParentT, RelatedT, Models) {
                    const ParentOutT = sliceElementType(@TypeOf(parents));
                    const OutT = nestedResultType(ParentOutT, ParentT, RelatedT, Models);
                    const relation_name = comptime relationFieldName(ParentT, RelatedT);
                    const request_db = try db_iface.resolveRequestDatabase(source);

                    if (parents.len == 0) return try request_db.allocator.alloc(OutT, 0);

                    const belongs_to_field = comptime findForeignKeyField(ParentT, RelatedT);
                    const fk_name = if (comptime belongs_to_field != null)
                        belongs_to_field.?
                    else
                        comptime findForeignKeyField(RelatedT, ParentT) orelse unreachable;
                    const column = if (comptime belongs_to_field != null) "id" else fk_name;
                    const PublicRelatedT = OmitHidden(RelatedT);
                    const InternalRelatedT = if (comptime belongs_to_field != null)
                        OmitHiddenExcept(RelatedT, .id)
                    else
                        OmitHiddenExcept(RelatedT, @field(std.meta.FieldEnum(RelatedT), fk_name));

                    const ids = try request_db.allocator.alloc(Value, parents.len);
                    var unique_ids: std.ArrayList(Value) = .empty;
                    try unique_ids.ensureTotalCapacity(request_db.allocator, parents.len);

                    for (parents, 0..) |parent, i| {
                        const raw_id = if (comptime belongs_to_field != null)
                            @field(parent, fk_name)
                        else
                            parent.id;
                        const val = Value.from(fieldValue(raw_id));
                        ids[i] = val;
                        if (val != .null) {
                            var seen = false;
                            for (unique_ids.items) |prev| {
                                if (valuesEqual(prev, val)) {
                                    seen = true;
                                    break;
                                }
                            }
                            if (!seen) unique_ids.appendAssumeCapacity(val);
                        }
                    }

                    const related_items = try fetchByValues(
                        RelatedT,
                        InternalRelatedT,
                        request_db.database,
                        request_db.allocator,
                        column,
                        unique_ids.items,
                    );
                    const output = try request_db.allocator.alloc(OutT, parents.len);
                    for (parents, 0..) |parent, parent_index| {
                        if (comptime belongs_to_field != null) {
                            var related: ?PublicRelatedT = null;
                            for (related_items) |candidate| {
                                if (valuesEqual(ids[parent_index], Value.from(fieldValue(candidate.id)))) {
                                    related = projection.projectValue(PublicRelatedT, candidate);
                                    break;
                                }
                            }
                            output[parent_index] = projection.withFieldValue(
                                OutT,
                                parent,
                                relation_name,
                                related,
                                projection.modelHiddenFields(ParentT),
                            );
                        } else {
                            var related: std.ArrayList(PublicRelatedT) = .empty;
                            for (related_items) |candidate| {
                                const foreign_id = @field(candidate, fk_name);
                                if (valuesEqual(ids[parent_index], Value.from(fieldValue(foreign_id)))) {
                                    try related.append(request_db.allocator, projection.projectValue(PublicRelatedT, candidate));
                                }
                            }
                            output[parent_index] = projection.withFieldValue(
                                OutT,
                                parent,
                                relation_name,
                                try related.toOwnedSlice(request_db.allocator),
                                projection.modelHiddenFields(ParentT),
                            );
                        }
                    }
                    return output;
                }
            };
        }
    };
}

/// Comptime-typed ORM facade for a model struct `T` (which must declare `pub const table_name`).
///
/// Generates SQL at comptime, strips any `pub const hidden` columns on reads by default
/// (use `.includeAll()` when you explicitly need hidden fields like `password_hash`),
/// and supports partial `create`, `upsert`, `update`, `findById`, `findBy`, `all`, and relations.
///
/// Example:
/// ```zig
/// const user = try korent.Model(User).findById(ctx.db, user_id);
/// const created = try korent.Model(User).create(ctx.db, .{
///     .id = korent.Uuid.v4(ctx.io),
///     .username = .{ .value = "ada" },
///     .email = .{ .value = "ada@example.com" },
///     .password_hash = .{ .value = hash },
/// });
/// ```
pub fn Model(comptime T: type) type {
    @setEvalBranchQuota(500_000);
    const struct_info = @typeInfo(T).@"struct";
    const DefaultOutT = OmitHidden(T);

    // Build full write columns and safe default read columns at comptime.
    const cols = projection.columnList(T);
    const default_cols = projection.columnList(DefaultOutT);
    comptime var placeholders: []const u8 = "";
    inline for (struct_info.field_names, 0..) |_, i| {
        if (i > 0) placeholders = placeholders ++ ", ";
        placeholders = placeholders ++ std.fmt.comptimePrint("${d}", .{i + 1});
    }

    const select_all_sql = "SELECT " ++ default_cols ++ " FROM " ++ T.table_name;
    const select_by_id_sql = select_all_sql ++ " WHERE id = $1 LIMIT 1";
    const insert_sql = "INSERT INTO " ++ T.table_name ++ " (" ++ cols ++ ") VALUES (" ++ placeholders ++ ") RETURNING " ++ cols;
    const delete_by_id_sql = "DELETE FROM " ++ T.table_name ++ " WHERE id = $1";
    const count_sql = "SELECT COUNT(*) FROM " ++ T.table_name;

    return struct {
        pub const Output = DefaultOutT;
        pub const sql = struct {
            pub const select_all = select_all_sql;
            pub const select_by_id = select_by_id_sql;
            pub const insert = insert_sql;
            pub const delete_by_id = delete_by_id_sql;
            pub const count = count_sql;
        };

        /// Exclude the columns declared in `T.hidden` from the SQL `SELECT` and output type.
        pub fn exclude() type {
            return ProjectedModel(T, OmitHidden(T));
        }

        /// Explicitly opts into reading every field, including those declared in `T.hidden`.
        pub fn includeAll() type {
            return ProjectedModel(T, T);
        }

        /// Exclude explicit columns when a projection differs from `T.hidden`.
        pub fn excludeFields(comptime excluded: []const std.meta.FieldEnum(T)) type {
            return ProjectedModel(T, DefaultOutT).excludeFields(excluded);
        }

        /// Select ONLY specific columns in the SQL `SELECT` and returned struct at comptime.
        /// Example: `Model(User).select(&.{ .id, .username }).all(ctx.db)`
        pub fn select(comptime included: []const std.meta.FieldEnum(T)) type {
            return ProjectedModel(T, DefaultOutT).select(included);
        }

        pub fn findBySql(comptime col: std.meta.FieldEnum(T)) []const u8 {
            return select_all_sql ++ " WHERE " ++ @tagName(col) ++ " = $1 LIMIT 1";
        }

        pub fn updateSql(comptime PatchT: type) []const u8 {
            return comptime blk: {
                const p_names = @typeInfo(PatchT).@"struct".field_names;
                if (p_names.len == 0) @compileError("update() patch struct cannot be empty");

                var set_clause: []const u8 = "";
                for (p_names, 0..) |pf_name, i| {
                    if (!@hasField(T, pf_name)) {
                        @compileError("Field '" ++ pf_name ++ "' does not exist on model " ++ @typeName(T));
                    }
                    if (i > 0) set_clause = set_clause ++ ", ";
                    set_clause = set_clause ++ pf_name ++ " = " ++ std.fmt.comptimePrint("${d}", .{i + 1});
                }

                const id_placeholder = std.fmt.comptimePrint("${d}", .{p_names.len + 1});
                break :blk "UPDATE " ++ T.table_name ++ " SET " ++ set_clause ++ " WHERE id = " ++ id_placeholder ++ " RETURNING " ++ cols;
            };
        }

        fn fieldHasDbDefault(comptime FieldT: type) bool {
            const BaseT = if (@typeInfo(FieldT) == .optional) @typeInfo(FieldT).optional.child else FieldT;
            return @typeInfo(BaseT) == .@"struct" and @hasDecl(BaseT, "default_sql") and BaseT.default_sql != null;
        }

        fn fieldHasDefaultFn(comptime FieldT: type) bool {
            const BaseT = if (@typeInfo(FieldT) == .optional) @typeInfo(FieldT).optional.child else FieldT;
            return @typeInfo(BaseT) == .@"struct" and @hasDecl(BaseT, "default_fn") and @TypeOf(BaseT.default_fn) != @TypeOf(null);
        }

        fn invokeDefaultFn(comptime FieldT: type, allocator: std.mem.Allocator) !Value {
            const BaseT = if (@typeInfo(FieldT) == .optional) @typeInfo(FieldT).optional.child else FieldT;
            const func = BaseT.default_fn;
            const FnT = switch (@typeInfo(@TypeOf(func))) {
                .@"fn" => @TypeOf(func),
                .pointer => |p| p.child,
                else => @compileError("Model field .default function must be a function or function pointer"),
            };
            const fn_info = @typeInfo(FnT).@"fn";
            const RetT = fn_info.return_type orelse @compileError("Model field .default function must return a value");
            const is_err = @typeInfo(RetT) == .error_union;
            const io = std.Io.Threaded.global_single_threaded.io();

            const raw = switch (fn_info.param_types.len) {
                0 => if (is_err) try func() else func(),
                1 => blk: {
                    const P0 = fn_info.param_types[0];
                    if (P0 == std.Io) {
                        break :blk if (is_err) try func(io) else func(io);
                    } else if (P0 == std.mem.Allocator) {
                        break :blk if (is_err) try func(allocator) else func(allocator);
                    } else {
                        @compileError("Unsupported .default function parameter type: " ++ @typeName(P0) ++ " (expected std.Io or std.mem.Allocator)");
                    }
                },
                2 => blk: {
                    const P0 = fn_info.param_types[0];
                    const P1 = fn_info.param_types[1];
                    if (P0 == std.Io and P1 == std.mem.Allocator) {
                        break :blk if (is_err) try func(io, allocator) else func(io, allocator);
                    } else if (P0 == std.mem.Allocator and P1 == std.Io) {
                        break :blk if (is_err) try func(allocator, io) else func(allocator, io);
                    } else {
                        @compileError("Unsupported 2-parameter .default function signature (expected (std.Io, std.mem.Allocator))");
                    }
                },
                else => @compileError("Model field .default function accepts 0, 1 (std.Io or std.mem.Allocator), or 2 (std.Io, std.mem.Allocator) parameters"),
            };
            return Value.from(raw);
        }

        fn fieldIncludedInInsert(
            comptime ItemT: type,
            comptime field_name: []const u8,
            comptime FieldT: type,
            comptime attr: std.lang.Type.Struct.FieldAttributes,
        ) bool {
            if (@hasField(ItemT, field_name)) return true;
            if (fieldHasDefaultFn(FieldT)) return true;
            if (fieldHasDbDefault(FieldT)) return false;
            if (@typeInfo(FieldT) == .optional) return false;
            if (attr.default_value_ptr != null) return true;
            @compileError("Model.create() missing required field '" ++ field_name ++ "' on " ++ @typeName(T));
        }

        /// Generates the `INSERT INTO ... RETURNING ...` SQL at comptime for a full or partial input struct.
        /// Nullable (`?T`), Zig-defaulted, and DB-defaulted (`.default = ...`, `auto_now_add = true`) fields may be omitted.
        pub fn insertSqlFor(comptime ItemT: type) []const u8 {
            return comptime blk: {
                @setEvalBranchQuota(500_000);
                if (@typeInfo(ItemT) != .@"struct") {
                    @compileError("Model.create() expects a struct of field values");
                }
                for (@typeInfo(ItemT).@"struct".field_names) |field_name| {
                    if (!@hasField(T, field_name)) {
                        @compileError("Field '" ++ field_name ++ "' does not exist on model " ++ @typeName(T));
                    }
                }

                var col_list: []const u8 = "";
                var ph_list: []const u8 = "";
                var param_idx: usize = 0;
                for (struct_info.field_names, struct_info.field_types, struct_info.field_attrs) |field_name, FieldT, attr| {
                    if (fieldIncludedInInsert(ItemT, field_name, FieldT, attr)) {
                        if (param_idx > 0) {
                            col_list = col_list ++ ", ";
                            ph_list = ph_list ++ ", ";
                        }
                        col_list = col_list ++ field_name;
                        ph_list = ph_list ++ std.fmt.comptimePrint("${d}", .{param_idx + 1});
                        param_idx += 1;
                    }
                }
                if (param_idx == 0) {
                    break :blk "INSERT INTO " ++ T.table_name ++ " DEFAULT VALUES RETURNING " ++ cols;
                }
                break :blk "INSERT INTO " ++ T.table_name ++ " (" ++ col_list ++ ") VALUES (" ++ ph_list ++ ") RETURNING " ++ cols;
            };
        }

        /// INSERT a new record using the request-bound allocator.
        /// Nullable (`?T`), Zig-defaulted, and DB-defaulted (`.default = ...`, `auto_now_add = true`) fields may be omitted.
        pub fn create(source: anytype, item: anytype) !T {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return createWithAllocator(request_db.database, request_db.allocator, item);
        }

        /// INSERT a new record with an explicit allocator.
        /// Nullable (`?T`), Zig-defaulted, and DB-defaulted (`.default = ...`, `auto_now_add = true`) fields may be omitted.
        pub fn createWithAllocator(source: anytype, allocator: std.mem.Allocator, item: anytype) !T {
            const db = try db_iface.resolveDatabase(source);
            const ItemT = @TypeOf(item);
            const sql_tpl = comptime insertSqlFor(ItemT);
            const param_count = comptime blk: {
                @setEvalBranchQuota(500_000);
                var n: usize = 0;
                for (struct_info.field_names, struct_info.field_types, struct_info.field_attrs) |field_name, FieldT, attr| {
                    if (fieldIncludedInInsert(ItemT, field_name, FieldT, attr)) n += 1;
                }
                break :blk n;
            };
            var params: [param_count]Value = undefined;
            comptime var idx: usize = 0;
            inline for (struct_info.field_names, struct_info.field_types, struct_info.field_attrs) |field_name, FieldT, attr| {
                if (comptime fieldIncludedInInsert(ItemT, field_name, FieldT, attr)) {
                    if (comptime @hasField(ItemT, field_name)) {
                        params[idx] = Value.from(@field(item, field_name));
                    } else if (comptime fieldHasDefaultFn(FieldT)) {
                        params[idx] = try invokeDefaultFn(FieldT, allocator);
                    } else {
                        const default_val = @as(*const FieldT, @ptrCast(@alignCast(attr.default_value_ptr.?))).*;
                        params[idx] = Value.from(default_val);
                    }
                    idx += 1;
                }
            }
            const q = db_iface.sqlForDialect(sql_tpl, db.dialect);
            const row = (try db.queryOne(allocator, q, &params)) orelse return error.InsertFailed;
            return try hydrate(row, allocator);
        }

        /// Generates `INSERT INTO ... ON CONFLICT (<conflict_cols>) DO UPDATE SET ... RETURNING ...` at comptime.
        pub fn upsertSql(comptime conflict_cols: []const std.meta.FieldEnum(T)) []const u8 {
            return comptime blk: {
                @setEvalBranchQuota(500_000);
                if (conflict_cols.len == 0) @compileError("upsert() requires at least one conflict column");

                var conflict_list: []const u8 = "";
                for (conflict_cols, 0..) |cc, i| {
                    if (i > 0) conflict_list = conflict_list ++ ", ";
                    conflict_list = conflict_list ++ @tagName(cc);
                }

                var update_set: []const u8 = "";
                var set_count: usize = 0;
                for (struct_info.field_names) |field_name| {
                    var is_conflict = false;
                    for (conflict_cols) |cc| {
                        if (std.mem.eql(u8, field_name, @tagName(cc))) {
                            is_conflict = true;
                            break;
                        }
                    }
                    if (!is_conflict) {
                        if (set_count > 0) update_set = update_set ++ ", ";
                        update_set = update_set ++ field_name ++ " = EXCLUDED." ++ field_name;
                        set_count += 1;
                    }
                }

                const action = if (set_count > 0) "DO UPDATE SET " ++ update_set else "DO NOTHING";
                break :blk "INSERT INTO " ++ T.table_name ++ " (" ++ cols ++ ") VALUES (" ++ placeholders ++ ") ON CONFLICT (" ++ conflict_list ++ ") " ++ action ++ " RETURNING " ++ cols;
            };
        }

        /// INSERT or UPDATE on conflict using the request-bound allocator.
        pub fn upsert(source: anytype, item: anytype, comptime conflict_cols: []const std.meta.FieldEnum(T)) !T {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return upsertWithAllocator(request_db.database, request_db.allocator, item, conflict_cols);
        }

        /// INSERT or UPDATE on conflict with an explicit allocator.
        pub fn upsertWithAllocator(source: anytype, allocator: std.mem.Allocator, item: anytype, comptime conflict_cols: []const std.meta.FieldEnum(T)) !T {
            const db = try db_iface.resolveDatabase(source);
            var params: [struct_info.field_names.len]Value = undefined;
            inline for (struct_info.field_names, 0..) |field_name, i| {
                params[i] = Value.from(@field(item, field_name));
            }
            const q = db_iface.sqlForDialect(comptime upsertSql(conflict_cols), db.dialect);
            const row = (try db.queryOne(allocator, q, &params)) orelse return error.InsertFailed;
            return try hydrate(row, allocator);
        }

        /// Partial or full UPDATE by ID using the request-bound allocator.
        pub fn update(source: anytype, id: anytype, patch: anytype) !?T {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return updateWithAllocator(request_db.database, request_db.allocator, id, patch);
        }

        /// Partial or full UPDATE by ID using any struct whose fields are a subset of T.
        pub fn updateWithAllocator(source: anytype, allocator: std.mem.Allocator, id: anytype, patch: anytype) !?T {
            const db = try db_iface.resolveDatabase(source);
            const PatchT = @TypeOf(patch);
            const p_names = @typeInfo(PatchT).@"struct".field_names;
            const q = db_iface.sqlForDialect(comptime updateSql(PatchT), db.dialect);

            var params: [p_names.len + 1]Value = undefined;
            inline for (p_names, 0..) |pf_name, i| {
                params[i] = Value.from(@field(patch, pf_name));
            }
            params[p_names.len] = Value.from(id);

            const row = (try db.queryOne(allocator, q, &params)) orelse return null;
            return try hydrate(row, allocator);
        }

        /// SELECT by primary key `id` using the request-bound allocator.
        pub fn findById(source: anytype, id: anytype) !?DefaultOutT {
            return ProjectedModel(T, DefaultOutT).findById(source, id);
        }

        /// SELECT by primary key `id` with an explicit allocator.
        pub fn findByIdWithAllocator(source: anytype, allocator: std.mem.Allocator, id: anytype) !?DefaultOutT {
            return ProjectedModel(T, DefaultOutT).findByIdWithAllocator(source, allocator, id);
        }

        /// Comptime-checked single-column lookup using the request-bound allocator.
        pub fn findBy(source: anytype, comptime col: std.meta.FieldEnum(T), value: anytype) !?DefaultOutT {
            return ProjectedModel(T, DefaultOutT).findBy(source, col, value);
        }

        /// Comptime-checked single-column lookup with an explicit allocator.
        pub fn findByWithAllocator(source: anytype, allocator: std.mem.Allocator, comptime col: std.meta.FieldEnum(T), value: anytype) !?DefaultOutT {
            return ProjectedModel(T, DefaultOutT).findByWithAllocator(source, allocator, col, value);
        }

        /// SELECT all rows using the request-bound allocator.
        pub fn all(source: anytype) ![]DefaultOutT {
            return ProjectedModel(T, DefaultOutT).all(source);
        }

        /// SELECT all rows with an explicit allocator.
        pub fn allWithAllocator(source: anytype, allocator: std.mem.Allocator) ![]DefaultOutT {
            return ProjectedModel(T, DefaultOutT).allWithAllocator(source, allocator);
        }

        /// DELETE by primary key `id`.
        pub fn deleteById(source: anytype, id: anytype) !bool {
            const db = try db_iface.resolveDatabase(source);
            const q = db_iface.sqlForDialect(delete_by_id_sql, db.dialect);
            const affected = try db.exec(q, &.{Value.from(id)});
            return affected > 0;
        }

        /// COUNT(*) rows in table.
        pub fn count(source: anytype) !i64 {
            const db = try db_iface.resolveDatabase(source);
            var buf: [1024]u8 = undefined;
            var fba = std.heap.FixedBufferAllocator.init(&buf);
            const row = (try db.queryOne(fba.allocator(), count_sql, &.{})) orelse return 0;
            return try row.get(i64, 0, fba.allocator());
        }

        /// One-to-Many using the request-bound allocator.
        pub fn hasMany(
            source: anytype,
            comptime Child: type,
            comptime fk_col: std.meta.FieldEnum(Child),
            parent_id: anytype,
        ) ![]OmitHidden(Child) {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return hasManyWithAllocator(request_db.database, request_db.allocator, Child, fk_col, parent_id);
        }

        /// One-to-Many: e.g. `Model(User).hasManyWithAllocator(db, allocator, Post, .user_id, user.id)`
        pub fn hasManyWithAllocator(
            source: anytype,
            allocator: std.mem.Allocator,
            comptime Child: type,
            comptime fk_col: std.meta.FieldEnum(Child),
            parent_id: anytype,
        ) ![]OmitHidden(Child) {
            return hasManyPaginatedWithAllocator(source, allocator, Child, fk_col, parent_id, .{});
        }

        pub fn hasManyPaginated(
            source: anytype,
            comptime Child: type,
            comptime fk_col: std.meta.FieldEnum(Child),
            parent_id: anytype,
            options: LoadOptions,
        ) ![]OmitHidden(Child) {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return hasManyPaginatedWithAllocator(request_db.database, request_db.allocator, Child, fk_col, parent_id, options);
        }

        pub fn hasManyPaginatedWithAllocator(
            source: anytype,
            allocator: std.mem.Allocator,
            comptime Child: type,
            comptime fk_col: std.meta.FieldEnum(Child),
            parent_id: anytype,
            options: LoadOptions,
        ) ![]OmitHidden(Child) {
            const db = try db_iface.resolveDatabase(source);
            const PublicChild = OmitHidden(Child);
            const child_cols = comptime projection.columnList(PublicChild);
            const base_pg_sql = "SELECT " ++ child_cols ++ " FROM " ++ Child.table_name ++ " WHERE " ++ @tagName(fk_col) ++ " = $1";

            const rows = if (options.limit == null and options.offset == null) blk: {
                const q = db_iface.sqlForDialect(base_pg_sql, db.dialect);
                break :blk try db.queryAll(allocator, q, &.{Value.from(parent_id)});
            } else blk: {
                const base_sql = db_iface.sqlForDialect(base_pg_sql, db.dialect);
                var sql_buf: std.ArrayList(u8) = .empty;
                defer sql_buf.deinit(allocator);
                try sql_buf.ensureTotalCapacity(allocator, base_sql.len + 64);
                sql_buf.appendSliceAssumeCapacity(base_sql);
                if (options.limit) |limit| {
                    var num_buf: [20]u8 = undefined;
                    try sql_buf.appendSlice(allocator, " LIMIT ");
                    try sql_buf.appendSlice(allocator, encoding.formatUintBuf(&num_buf, @intCast(limit)));
                }
                if (options.offset) |offset| {
                    var num_buf: [20]u8 = undefined;
                    try sql_buf.appendSlice(allocator, " OFFSET ");
                    try sql_buf.appendSlice(allocator, encoding.formatUintBuf(&num_buf, @intCast(offset)));
                }
                break :blk try db.queryAll(allocator, sql_buf.items, &.{Value.from(parent_id)});
            };

            const output = try allocator.alloc(PublicChild, rows.len);
            for (rows, 0..) |row, i| {
                output[i] = try hydrateStruct(PublicChild, row, allocator);
            }
            return output;
        }

        /// One-to-One using the request-bound allocator.
        pub fn hasOne(
            source: anytype,
            comptime Child: type,
            comptime fk_col: std.meta.FieldEnum(Child),
            parent_id: anytype,
        ) !?OmitHidden(Child) {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return hasOneWithAllocator(request_db.database, request_db.allocator, Child, fk_col, parent_id);
        }

        pub fn hasOneWithAllocator(
            source: anytype,
            allocator: std.mem.Allocator,
            comptime Child: type,
            comptime fk_col: std.meta.FieldEnum(Child),
            parent_id: anytype,
        ) !?OmitHidden(Child) {
            return Model(Child).findByWithAllocator(source, allocator, fk_col, parent_id);
        }

        /// Inverse (Many-to-One) using the request-bound allocator.
        pub fn belongsTo(
            source: anytype,
            comptime Parent: type,
            fk_value: anytype,
        ) !?OmitHidden(Parent) {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return belongsToWithAllocator(request_db.database, request_db.allocator, Parent, fk_value);
        }

        pub fn belongsToWithAllocator(
            source: anytype,
            allocator: std.mem.Allocator,
            comptime Parent: type,
            fk_value: anytype,
        ) !?OmitHidden(Parent) {
            return Model(Parent).findByIdWithAllocator(source, allocator, fk_value);
        }

        pub fn hydrate(row: Row, allocator: std.mem.Allocator) !T {
            return hydrateStruct(T, row, allocator);
        }
    };
}

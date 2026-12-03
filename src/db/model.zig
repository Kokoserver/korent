//! Comptime ORM (`Model(T)`) generating SQL queries directly from Zig structs.
//! Database-agnostic: works with any `Database` driver (PostgreSQL, SQLite, MySQL, or mock).
//! Supports full CRUD (`create`, `update`, `findById`, `findBy`, `all`, `deleteById`, `count`),
//! comptime projections (`exclude`, `select`, `Omit`, `Pick`), and relationships (`hasMany`, `hasOne`, `belongsTo`).

const std = @import("std");
const db_iface = @import("database.zig");
const Value = db_iface.Value;
const Row = db_iface.Row;
const BaseModel = Model;

/// Creates a projected struct type containing all fields of `T` EXCEPT those listed in `excluded`.
pub fn Omit(comptime T: type, comptime excluded: []const std.meta.FieldEnum(T)) type {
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

fn hiddenFieldEnums(comptime T: type) []const std.meta.FieldEnum(T) {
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

/// Creates a projected struct type containing ONLY the fields of `T` listed in `included`.
pub fn Pick(comptime T: type, comptime included: []const std.meta.FieldEnum(T)) type {
    if (included.len == 0) @compileError("Pick() must select at least one field of " ++ @typeName(T));
    const all_fields = @typeInfo(T).@"struct".fields;

    comptime var names: [included.len][]const u8 = undefined;
    _ = all_fields;
    inline for (included, 0..) |inc, idx| {
        names[idx] = @tagName(inc);
    }
    return projectStruct(T, &names);
}

fn projectStruct(comptime T: type, comptime names: []const []const u8) type {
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

/// Read-only ORM projection for `Model(T).exclude()` and `Model(T).select(...)`.
pub fn ProjectedModel(comptime BaseT: type, comptime OutT: type) type {
    const out_fields = @typeInfo(OutT).@"struct".fields;
    comptime var cols: []const u8 = "";
    inline for (out_fields, 0..) |f, i| {
        if (i > 0) cols = cols ++ ", ";
        cols = cols ++ f.name;
    }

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
    const out_fields = @typeInfo(OutT).@"struct".fields;
    var item: OutT = undefined;
    inline for (out_fields, 0..) |f, i| {
        @field(item, f.name) = try row.get(f.type, i, allocator);
    }
    return item;
}

pub const LoadOptions = struct {
    limit: ?usize = null,
    offset: ?usize = null,
};

fn foreignKeyModel(comptime FieldT: type) type {
    const BaseT = if (@typeInfo(FieldT) == .optional) @typeInfo(FieldT).optional.child else FieldT;
    if (@typeInfo(BaseT) == .@"struct" and @hasDecl(BaseT, "is_foreign_key")) {
        return BaseT.fk_model;
    }
    return void;
}

fn belongsToFieldForModel(comptime ParentT: type, comptime RelatedT: type) ?[]const u8 {
    comptime var name: ?[]const u8 = null;
    inline for (@typeInfo(ParentT).@"struct".fields) |field| {
        if (foreignKeyModel(field.type) == RelatedT) {
            if (name != null) {
                @compileError("Multiple foreign keys from " ++ @typeName(ParentT) ++ " to " ++ @typeName(RelatedT) ++ "; specify a foreign-key field");
            }
            name = field.name;
        }
    }
    return name;
}

fn fieldValue(value: anytype) if (@typeInfo(@TypeOf(value)) == .@"struct" and @hasField(@TypeOf(value), "value")) @TypeOf(value.value) else @TypeOf(value) {
    if (@typeInfo(@TypeOf(value)) == .@"struct" and @hasField(@TypeOf(value), "value")) return value.value;
    return value;
}

const hidden_fields_marker = "__korent_hidden_fields";

fn withFieldType(comptime T: type, comptime field_name: []const u8, comptime FieldT: type) type {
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

fn modelHiddenFields(comptime ModelT: type) []const []const u8 {
    if (@hasDecl(ModelT, "hidden")) return ModelT.hidden;
    return &.{};
}

fn withFieldValue(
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

fn fetchByValues(comptime T: type, db: db_iface.Database, allocator: std.mem.Allocator, comptime column: []const u8, values: []const Value) ![]T {
    if (values.len == 0) return try allocator.alloc(T, 0);

    comptime var columns: []const u8 = "";
    inline for (@typeInfo(T).@"struct".fields, 0..) |field, i| {
        if (i > 0) columns = columns ++ ", ";
        columns = columns ++ field.name;
    }

    var sql: std.ArrayList(u8) = .empty;
    defer sql.deinit(allocator);
    try sql.appendSlice(allocator, "SELECT " ++ columns ++ " FROM " ++ T.table_name ++ " WHERE " ++ column ++ " IN (");
    for (values, 0..) |_, i| {
        if (i > 0) try sql.appendSlice(allocator, ", ");
        var placeholder: [32]u8 = undefined;
        try sql.appendSlice(allocator, try std.fmt.bufPrint(&placeholder, "${d}", .{i + 1}));
    }
    try sql.append(allocator, ')');

    const raw_sql = try sql.toOwnedSlice(allocator);
    defer allocator.free(raw_sql);
    const formatted = try db_iface.formatSql(allocator, db.dialect, raw_sql);
    defer if (formatted.owned) allocator.free(formatted.sql);

    const rows = try db.queryAll(allocator, formatted.sql, values);
    const items = try allocator.alloc(T, rows.len);
    for (rows, 0..) |row, i| {
        items[i] = try Model(T).hydrate(row, allocator);
    }
    return items;
}

fn hasManyForeignKeyForModel(comptime ParentT: type, comptime ChildT: type) ?[]const u8 {
    comptime var name: ?[]const u8 = null;
    inline for (@typeInfo(ChildT).@"struct".fields) |field| {
        if (foreignKeyModel(field.type) == ParentT) {
            if (name != null) {
                @compileError("Multiple foreign keys from " ++ @typeName(ChildT) ++ " to " ++ @typeName(ParentT) ++ "; specify a foreign-key field");
            }
            name = field.name;
        }
    }
    return name;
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
    const belongs_to = belongsToFieldForModel(ParentT, RelatedT) != null;
    const has_many = hasManyForeignKeyForModel(ParentT, RelatedT) != null;
    if (belongs_to and has_many) {
        @compileError("Cannot infer relation direction because both model types reference each other");
    }
    if (belongs_to) return ?RelatedT;
    if (has_many) return []RelatedT;
    @compileError("No ForeignKey relation between " ++ @typeName(ParentT) ++ " and " ++ @typeName(RelatedT));
}

fn relationFieldName(comptime ParentT: type, comptime RelatedT: type) []const u8 {
    if (belongsToFieldForModel(ParentT, RelatedT)) |field_name| {
        return if (std.mem.endsWith(u8, field_name, "_id"))
            field_name[0 .. field_name.len - "_id".len]
        else
            field_name;
    }
    return RelatedT.table_name;
}

fn nestedResultType(comptime ParentOutT: type, comptime ParentT: type, comptime RelatedT: type, comptime Models: anytype) type {
    const value_type = relationValueType(ParentT, RelatedT, Models);
    return withFieldType(ParentOutT, relationFieldName(ParentT, RelatedT), value_type);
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
                    const belongs_to_field = comptime belongsToFieldForModel(ParentT, RelatedT);
                    if (comptime belongs_to_field != null) {
                        const fk_name = belongs_to_field.?;
                        const related = try BaseModel(RelatedT).findById(source, fieldValue(@field(parent, fk_name)));
                        return withFieldValue(OutT, parent, relation_name, related, modelHiddenFields(ParentT));
                    }

                    const fk_name = comptime hasManyForeignKeyForModel(ParentT, RelatedT) orelse unreachable;
                    const fk_col = @field(std.meta.FieldEnum(RelatedT), fk_name);
                    const related = try BaseModel(ParentT).hasMany(source, RelatedT, fk_col, fieldValue(parent.id));
                    return withFieldValue(OutT, parent, relation_name, related, modelHiddenFields(ParentT));
                }

                /// Loads a has-many relation with optional pagination.
                pub fn loadWithOptions(
                    comptime ChildT: type,
                    source: anytype,
                    parent: anytype,
                    options: LoadOptions,
                ) !nestedResultType(@TypeOf(parent), ParentT, ChildT, Models) {
                    if (comptime belongsToFieldForModel(ParentT, ChildT) != null) {
                        @compileError("loadWithOptions only supports has-many relations; use load for belongs-to");
                    }
                    const OutT = nestedResultType(@TypeOf(parent), ParentT, ChildT, Models);
                    const relation_name = comptime relationFieldName(ParentT, ChildT);
                    const fk_name = comptime hasManyForeignKeyForModel(ParentT, ChildT) orelse unreachable;
                    const fk_col = @field(std.meta.FieldEnum(ChildT), fk_name);
                    const related = try BaseModel(ParentT).hasManyPaginated(source, ChildT, fk_col, fieldValue(parent.id), options);
                    return withFieldValue(OutT, parent, relation_name, related, modelHiddenFields(ParentT));
                }

                /// Batch-loads one relation for a slice of parents with one related-row query.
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

                    const belongs_to_field = comptime belongsToFieldForModel(ParentT, RelatedT);
                    const fk_name = if (comptime belongs_to_field != null)
                        belongs_to_field.?
                    else
                        comptime hasManyForeignKeyForModel(ParentT, RelatedT) orelse unreachable;
                    const column = if (comptime belongs_to_field != null) "id" else fk_name;
                    const ids = try request_db.allocator.alloc(Value, parents.len);
                    for (parents, 0..) |parent, i| {
                        const raw_id = if (comptime belongs_to_field != null)
                            @field(parent, fk_name)
                        else
                            parent.id;
                        ids[i] = Value.from(fieldValue(raw_id));
                    }

                    const related_items = try fetchByValues(
                        RelatedT,
                        request_db.database,
                        request_db.allocator,
                        column,
                        ids,
                    );
                    const output = try request_db.allocator.alloc(OutT, parents.len);
                    for (parents, 0..) |parent, parent_index| {
                        if (comptime belongs_to_field != null) {
                            var related: ?RelatedT = null;
                            for (related_items) |candidate| {
                                if (valuesEqual(ids[parent_index], Value.from(fieldValue(candidate.id)))) {
                                    related = candidate;
                                    break;
                                }
                            }
                            output[parent_index] = withFieldValue(
                                OutT,
                                parent,
                                relation_name,
                                related,
                                modelHiddenFields(ParentT),
                            );
                        } else {
                            var related: std.ArrayList(RelatedT) = .empty;
                            for (related_items) |candidate| {
                                const foreign_id = @field(candidate, fk_name);
                                if (valuesEqual(ids[parent_index], Value.from(fieldValue(foreign_id)))) {
                                    try related.append(request_db.allocator, candidate);
                                }
                            }
                            output[parent_index] = withFieldValue(
                                OutT,
                                parent,
                                relation_name,
                                try related.toOwnedSlice(request_db.allocator),
                                modelHiddenFields(ParentT),
                            );
                        }
                    }
                    return output;
                }
            };
        }
    };
}

pub fn Model(comptime T: type) type {
    const fields = @typeInfo(T).@"struct".fields;

    // Build column list & $1, $2, ... placeholders at comptime
    comptime var cols: []const u8 = "";
    comptime var placeholders: []const u8 = "";
    inline for (fields, 0..) |f, i| {
        if (i > 0) {
            cols = cols ++ ", ";
            placeholders = placeholders ++ ", ";
        }
        cols = cols ++ f.name;
        placeholders = placeholders ++ std.fmt.comptimePrint("${d}", .{i + 1});
    }

    const select_all_sql = "SELECT " ++ cols ++ " FROM " ++ T.table_name;
    const select_by_id_sql = select_all_sql ++ " WHERE id = $1 LIMIT 1";
    const insert_sql = "INSERT INTO " ++ T.table_name ++ " (" ++ cols ++ ") VALUES (" ++ placeholders ++ ") RETURNING " ++ cols;
    const delete_by_id_sql = "DELETE FROM " ++ T.table_name ++ " WHERE id = $1";
    const count_sql = "SELECT COUNT(*) FROM " ++ T.table_name;

    return struct {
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

        /// Exclude explicit columns when a projection differs from `T.hidden`.
        pub fn excludeFields(comptime excluded: []const std.meta.FieldEnum(T)) type {
            return ProjectedModel(T, Omit(T, excluded));
        }

        /// Select ONLY specific columns in the SQL `SELECT` and returned struct at comptime.
        /// Example: `Model(User).select(&.{ .id, .username }).all(ctx.db)`
        pub fn select(comptime included: []const std.meta.FieldEnum(T)) type {
            return ProjectedModel(T, Pick(T, included));
        }

        pub fn findBySql(comptime col: std.meta.FieldEnum(T)) []const u8 {
            return select_all_sql ++ " WHERE " ++ @tagName(col) ++ " = $1 LIMIT 1";
        }

        pub fn updateSql(comptime PatchT: type) []const u8 {
            return comptime blk: {
                const p_fields = @typeInfo(PatchT).@"struct".fields;
                if (p_fields.len == 0) @compileError("update() patch struct cannot be empty");

                var set_clause: []const u8 = "";
                for (p_fields, 0..) |pf, i| {
                    if (!@hasField(T, pf.name)) {
                        @compileError("Field '" ++ pf.name ++ "' does not exist on model " ++ @typeName(T));
                    }
                    if (i > 0) set_clause = set_clause ++ ", ";
                    set_clause = set_clause ++ pf.name ++ " = " ++ std.fmt.comptimePrint("${d}", .{i + 1});
                }

                const id_placeholder = std.fmt.comptimePrint("${d}", .{p_fields.len + 1});
                break :blk "UPDATE " ++ T.table_name ++ " SET " ++ set_clause ++ " WHERE id = " ++ id_placeholder ++ " RETURNING " ++ cols;
            };
        }

        /// INSERT a new record using the request-bound allocator.
        pub fn create(source: anytype, item: anytype) !T {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return createWithAllocator(request_db.database, request_db.allocator, item);
        }

        /// INSERT a new record with an explicit allocator.
        pub fn createWithAllocator(source: anytype, allocator: std.mem.Allocator, item: anytype) !T {
            const db = try db_iface.resolveDatabase(source);
            const ItemT = @TypeOf(item);
            if (@typeInfo(ItemT) != .@"struct") {
                @compileError("Model.create() expects a struct of field values");
            }
            const item_fields = @typeInfo(ItemT).@"struct".fields;
            if (item_fields.len != fields.len) {
                @compileError("Model.create() expects all fields of " ++ @typeName(T));
            }
            inline for (item_fields) |f| {
                if (!@hasField(T, f.name)) {
                    @compileError("Field '" ++ f.name ++ "' does not exist on model " ++ @typeName(T));
                }
            }
            var params: [fields.len]Value = undefined;
            inline for (fields, 0..) |f, i| {
                params[i] = Value.from(@field(item, f.name));
            }
            const q = db_iface.sqlForDialect(insert_sql, db.dialect);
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
            const p_fields = @typeInfo(PatchT).@"struct".fields;
            const q = db_iface.sqlForDialect(comptime updateSql(PatchT), db.dialect);

            var params: [p_fields.len + 1]Value = undefined;
            inline for (p_fields, 0..) |pf, i| {
                params[i] = Value.from(@field(patch, pf.name));
            }
            params[p_fields.len] = Value.from(id);

            const row = (try db.queryOne(allocator, q, &params)) orelse return null;
            return try hydrate(row, allocator);
        }

        /// SELECT by primary key `id` using the request-bound allocator.
        pub fn findById(source: anytype, id: anytype) !?T {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return findByIdWithAllocator(request_db.database, request_db.allocator, id);
        }

        /// SELECT by primary key `id` with an explicit allocator.
        pub fn findByIdWithAllocator(source: anytype, allocator: std.mem.Allocator, id: anytype) !?T {
            const db = try db_iface.resolveDatabase(source);
            const q = db_iface.sqlForDialect(select_by_id_sql, db.dialect);
            const row = (try db.queryOne(allocator, q, &.{Value.from(id)})) orelse return null;
            return try hydrate(row, allocator);
        }

        /// Comptime-checked single-column lookup using the request-bound allocator.
        pub fn findBy(source: anytype, comptime col: std.meta.FieldEnum(T), value: anytype) !?T {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return findByWithAllocator(request_db.database, request_db.allocator, col, value);
        }

        /// Comptime-checked single-column lookup with an explicit allocator.
        pub fn findByWithAllocator(source: anytype, allocator: std.mem.Allocator, comptime col: std.meta.FieldEnum(T), value: anytype) !?T {
            const db = try db_iface.resolveDatabase(source);
            const q = db_iface.sqlForDialect(comptime findBySql(col), db.dialect);
            const row = (try db.queryOne(allocator, q, &.{Value.from(value)})) orelse return null;
            return try hydrate(row, allocator);
        }

        /// SELECT all rows using the request-bound allocator.
        pub fn all(source: anytype) ![]T {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return allWithAllocator(request_db.database, request_db.allocator);
        }

        /// SELECT all rows with an explicit allocator.
        pub fn allWithAllocator(source: anytype, allocator: std.mem.Allocator) ![]T {
            const db = try db_iface.resolveDatabase(source);
            const rows = try db.queryAll(allocator, select_all_sql, &.{});
            const items = try allocator.alloc(T, rows.len);
            for (rows, 0..) |row, i| {
                items[i] = try hydrate(row, allocator);
            }
            return items;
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
            var buf: [128]u8 = undefined;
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
        ) ![]Child {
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
        ) ![]Child {
            return hasManyPaginatedWithAllocator(source, allocator, Child, fk_col, parent_id, .{});
        }

        pub fn hasManyPaginated(
            source: anytype,
            comptime Child: type,
            comptime fk_col: std.meta.FieldEnum(Child),
            parent_id: anytype,
            options: LoadOptions,
        ) ![]Child {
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
        ) ![]Child {
            const db = try db_iface.resolveDatabase(source);
            const child_fields = @typeInfo(Child).@"struct".fields;
            comptime var child_cols: []const u8 = "";
            inline for (child_fields, 0..) |f, i| {
                if (i > 0) child_cols = child_cols ++ ", ";
                child_cols = child_cols ++ f.name;
            }
            var sql_buf: std.ArrayList(u8) = .empty;
            defer sql_buf.deinit(allocator);
            try sql_buf.appendSlice(allocator, "SELECT " ++ child_cols ++ " FROM " ++ Child.table_name ++ " WHERE " ++ @tagName(fk_col) ++ " = $1");
            if (options.limit) |limit| {
                var buf: [32]u8 = undefined;
                try sql_buf.appendSlice(allocator, try std.fmt.bufPrint(&buf, " LIMIT {d}", .{limit}));
            }
            if (options.offset) |offset| {
                var buf: [32]u8 = undefined;
                try sql_buf.appendSlice(allocator, try std.fmt.bufPrint(&buf, " OFFSET {d}", .{offset}));
            }
            const pg_sql = try sql_buf.toOwnedSlice(allocator);
            defer allocator.free(pg_sql);
            const formatted = try db_iface.formatSql(allocator, db.dialect, pg_sql);
            defer if (formatted.owned) allocator.free(formatted.sql);

            const rows = try db.queryAll(allocator, formatted.sql, &.{Value.from(parent_id)});
            const items = try allocator.alloc(Child, rows.len);
            for (rows, 0..) |row, i| {
                items[i] = try Model(Child).hydrate(row, allocator);
            }
            return items;
        }

        /// One-to-One using the request-bound allocator.
        pub fn hasOne(
            source: anytype,
            comptime Child: type,
            comptime fk_col: std.meta.FieldEnum(Child),
            parent_id: anytype,
        ) !?Child {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return hasOneWithAllocator(request_db.database, request_db.allocator, Child, fk_col, parent_id);
        }

        pub fn hasOneWithAllocator(
            source: anytype,
            allocator: std.mem.Allocator,
            comptime Child: type,
            comptime fk_col: std.meta.FieldEnum(Child),
            parent_id: anytype,
        ) !?Child {
            return Model(Child).findByWithAllocator(source, allocator, fk_col, parent_id);
        }

        /// Inverse (Many-to-One) using the request-bound allocator.
        pub fn belongsTo(
            source: anytype,
            comptime Parent: type,
            fk_value: anytype,
        ) !?Parent {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return belongsToWithAllocator(request_db.database, request_db.allocator, Parent, fk_value);
        }

        pub fn belongsToWithAllocator(
            source: anytype,
            allocator: std.mem.Allocator,
            comptime Parent: type,
            fk_value: anytype,
        ) !?Parent {
            return Model(Parent).findByIdWithAllocator(source, allocator, fk_value);
        }

        pub fn hydrate(row: Row, allocator: std.mem.Allocator) !T {
            return hydrateStruct(T, row, allocator);
        }
    };
}

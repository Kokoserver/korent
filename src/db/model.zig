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

/// Read-only ORM projection for `Model(T).exclude(...)` and `Model(T).select(...)`.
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

fn belongsToTarget(comptime ParentT: type, comptime relation_name: []const u8) type {
    const fields = @typeInfo(ParentT).@"struct".fields;
    comptime var Target: type = void;
    inline for (fields) |field| {
        const RelatedT = foreignKeyModel(field.type);
        const alias = if (std.mem.endsWith(u8, field.name, "_id"))
            field.name[0 .. field.name.len - "_id".len]
        else
            field.name;
        if (RelatedT != void and std.mem.eql(u8, alias, relation_name)) {
            if (Target != void) @compileError("Ambiguous belongs-to relation '" ++ relation_name ++ "' on " ++ @typeName(ParentT));
            Target = RelatedT;
        }
    }
    return Target;
}

fn belongsToFieldName(comptime ParentT: type, comptime relation_name: []const u8) []const u8 {
    inline for (@typeInfo(ParentT).@"struct".fields) |field| {
        const RelatedT = foreignKeyModel(field.type);
        const alias = if (std.mem.endsWith(u8, field.name, "_id"))
            field.name[0 .. field.name.len - "_id".len]
        else
            field.name;
        if (RelatedT != void and std.mem.eql(u8, alias, relation_name)) return field.name;
    }
    unreachable;
}

fn fieldValue(value: anytype) if (@typeInfo(@TypeOf(value)) == .@"struct" and @hasField(@TypeOf(value), "value")) @TypeOf(value.value) else @TypeOf(value) {
    if (@typeInfo(@TypeOf(value)) == .@"struct" and @hasField(@TypeOf(value), "value")) return value.value;
    return value;
}

fn hasManyTarget(comptime ParentT: type, comptime relation_name: []const u8, comptime Models: anytype) type {
    comptime var ChildT: type = void;
    inline for (Models) |Candidate| {
        if (Candidate != ParentT and @hasDecl(Candidate, "table_name") and
            std.mem.eql(u8, Candidate.table_name, relation_name))
        {
            inline for (@typeInfo(Candidate).@"struct".fields) |field| {
                if (foreignKeyModel(field.type) == ParentT) {
                    if (ChildT != void) @compileError("Ambiguous has-many relation '" ++ relation_name ++ "' on " ++ @typeName(ParentT));
                    ChildT = Candidate;
                }
            }
        }
    }
    return ChildT;
}

fn hasManyForeignKeyName(comptime ParentT: type, comptime ChildT: type) []const u8 {
    comptime var name: ?[]const u8 = null;
    inline for (@typeInfo(ChildT).@"struct".fields) |field| {
        if (foreignKeyModel(field.type) == ParentT) {
            if (name != null) @compileError("Multiple foreign keys from " ++ @typeName(ChildT) ++ " to " ++ @typeName(ParentT));
            name = field.name;
        }
    }
    return name orelse @compileError("No foreign key from " ++ @typeName(ChildT) ++ " to " ++ @typeName(ParentT));
}

/// Compile-time registry used to resolve has-many relations from a child's table name.
pub fn ModelRegistry(comptime Models: anytype) type {
    return struct {
        pub fn Model(comptime ParentT: type) type {
            return struct {
                fn resultType(comptime relation_name: []const u8) type {
                    const RelatedT = belongsToTarget(ParentT, relation_name);
                    if (RelatedT != void) return ?RelatedT;

                    const ChildT = hasManyTarget(ParentT, relation_name, Models);
                    if (ChildT == void) {
                        @compileError("Unknown relation '" ++ relation_name ++ "' on " ++ @typeName(ParentT));
                    }
                    return []ChildT;
                }

                /// Loads a belongs-to relation by its foreign key or a has-many relation by child table name.
                pub fn load(
                    comptime relation_name: []const u8,
                    source: anytype,
                    parent: ParentT,
                ) !resultType(relation_name) {
                    const RelatedT = belongsToTarget(ParentT, relation_name);
                    if (comptime RelatedT != void) {
                        const fk_name = comptime belongsToFieldName(ParentT, relation_name);
                        return BaseModel(RelatedT).findById(source, fieldValue(@field(parent, fk_name)));
                    }

                    const ChildT = hasManyTarget(ParentT, relation_name, Models);
                    if (comptime ChildT == void) {
                        @compileError("Unknown relation '" ++ relation_name ++ "' on " ++ @typeName(ParentT));
                    }
                    const fk_name = comptime hasManyForeignKeyName(ParentT, ChildT);
                    const fk_col = @field(std.meta.FieldEnum(ChildT), fk_name);
                    return BaseModel(ParentT).hasMany(source, ChildT, fk_col, fieldValue(parent.id));
                }

                /// Loads a has-many relation with optional pagination.
                pub fn loadWithOptions(
                    comptime relation_name: []const u8,
                    source: anytype,
                    parent: ParentT,
                    options: LoadOptions,
                ) !resultType(relation_name) {
                    const RelatedT = belongsToTarget(ParentT, relation_name);
                    if (comptime RelatedT != void) {
                        if (options.limit != null or options.offset != null) return error.InvalidLoadOptions;
                        const fk_name = comptime belongsToFieldName(ParentT, relation_name);
                        return BaseModel(RelatedT).findById(source, fieldValue(@field(parent, fk_name)));
                    }

                    const ChildT = hasManyTarget(ParentT, relation_name, Models);
                    if (comptime ChildT == void) {
                        @compileError("Unknown relation '" ++ relation_name ++ "' on " ++ @typeName(ParentT));
                    }
                    const fk_name = comptime hasManyForeignKeyName(ParentT, ChildT);
                    const fk_col = @field(std.meta.FieldEnum(ChildT), fk_name);
                    return BaseModel(ParentT).hasManyPaginated(source, ChildT, fk_col, fieldValue(parent.id), options);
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

        /// Exclude specific columns from the SQL `SELECT` and returned struct at comptime.
        /// Example: `Model(User).exclude(&.{ .password_hash }).findById(ctx.db, id)`
        pub fn exclude(comptime excluded: []const std.meta.FieldEnum(T)) type {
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

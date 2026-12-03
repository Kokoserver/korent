//! Comptime ORM (`Model(T)`) generating SQL queries directly from Zig structs.
//! Database-agnostic: works with any `Database` driver (PostgreSQL, SQLite, MySQL, or mock).
//! Supports full CRUD (`create`, `update`, `findById`, `findBy`, `all`, `deleteById`, `count`),
//! comptime projections (`exclude`, `select`, `Omit`, `Pick`), and relationships (`hasMany`, `hasOne`, `belongsTo`).

const std = @import("std");
const db_iface = @import("database.zig");
const Database = db_iface.Database;
const Value = db_iface.Value;
const Row = db_iface.Row;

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
    comptime var types: [keep_count]type = undefined;
    comptime var attrs: [keep_count]std.builtin.Type.StructField.Attributes = undefined;
    comptime var idx: usize = 0;
    inline for (all_fields) |f| {
        comptime var skip = false;
        inline for (excluded) |ex| {
            if (comptime std.mem.eql(u8, f.name, @tagName(ex))) skip = true;
        }
        if (!skip) {
            names[idx] = f.name;
            types[idx] = f.type;
            attrs[idx] = .{
                .@"comptime" = f.is_comptime,
                .@"align" = f.alignment,
                .default_value_ptr = f.default_value_ptr,
            };
            idx += 1;
        }
    }
    return @Struct(.auto, null, &names, &types, &attrs);
}

/// Creates a projected struct type containing ONLY the fields of `T` listed in `included`.
pub fn Pick(comptime T: type, comptime included: []const std.meta.FieldEnum(T)) type {
    if (included.len == 0) @compileError("Pick() must select at least one field of " ++ @typeName(T));
    const all_fields = @typeInfo(T).@"struct".fields;

    comptime var names: [included.len][]const u8 = undefined;
    comptime var types: [included.len]type = undefined;
    comptime var attrs: [included.len]std.builtin.Type.StructField.Attributes = undefined;
    inline for (included, 0..) |inc, idx| {
        const target_name = @tagName(inc);
        inline for (all_fields) |f| {
            if (comptime std.mem.eql(u8, f.name, target_name)) {
                names[idx] = f.name;
                types[idx] = f.type;
                attrs[idx] = .{
                    .@"comptime" = f.is_comptime,
                    .@"align" = f.alignment,
                    .default_value_ptr = f.default_value_ptr,
                };
            }
        }
    }
    return @Struct(.auto, null, &names, &types, &attrs);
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

        pub fn findById(db: Database, allocator: std.mem.Allocator, id: anytype) !?OutT {
            const q = db_iface.sqlForDialect(select_by_id_sql, db.dialect);
            const row = (try db.queryOne(allocator, q, &.{Value.from(id)})) orelse return null;
            return try hydrateStruct(OutT, row, allocator);
        }

        pub fn findBy(db: Database, allocator: std.mem.Allocator, comptime col: std.meta.FieldEnum(BaseT), value: anytype) !?OutT {
            const q = db_iface.sqlForDialect(comptime findBySql(col), db.dialect);
            const row = (try db.queryOne(allocator, q, &.{Value.from(value)})) orelse return null;
            return try hydrateStruct(OutT, row, allocator);
        }

        pub fn all(db: Database, allocator: std.mem.Allocator) ![]OutT {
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
        /// Example: `Model(User).exclude(&.{ .password_hash }).findById(db, ctx.arena, id)`
        pub fn exclude(comptime excluded: []const std.meta.FieldEnum(T)) type {
            return ProjectedModel(T, Omit(T, excluded));
        }

        /// Select ONLY specific columns in the SQL `SELECT` and returned struct at comptime.
        /// Example: `Model(User).select(&.{ .id, .username }).all(db, ctx.arena)`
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

        /// INSERT a new record and return the saved row.
        pub fn create(db: Database, allocator: std.mem.Allocator, item: T) !T {
            var params: [fields.len]Value = undefined;
            inline for (fields, 0..) |f, i| {
                params[i] = Value.from(@field(item, f.name));
            }
            const q = db_iface.sqlForDialect(insert_sql, db.dialect);
            const row = (try db.queryOne(allocator, q, &params)) orelse return error.InsertFailed;
            return try hydrate(row, allocator);
        }

        /// Partial or full UPDATE by ID using any struct whose fields are a subset of T.
        pub fn update(db: Database, allocator: std.mem.Allocator, id: anytype, patch: anytype) !?T {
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

        /// SELECT by primary key `id`.
        pub fn findById(db: Database, allocator: std.mem.Allocator, id: anytype) !?T {
            const q = db_iface.sqlForDialect(select_by_id_sql, db.dialect);
            const row = (try db.queryOne(allocator, q, &.{Value.from(id)})) orelse return null;
            return try hydrate(row, allocator);
        }

        /// Comptime-checked single-column lookup (e.g. `Model(User).findBy(db, ctx.arena, .email, "a@b.com")`).
        pub fn findBy(db: Database, allocator: std.mem.Allocator, comptime col: std.meta.FieldEnum(T), value: anytype) !?T {
            const q = db_iface.sqlForDialect(comptime findBySql(col), db.dialect);
            const row = (try db.queryOne(allocator, q, &.{Value.from(value)})) orelse return null;
            return try hydrate(row, allocator);
        }

        /// SELECT all rows.
        pub fn all(db: Database, allocator: std.mem.Allocator) ![]T {
            const rows = try db.queryAll(allocator, select_all_sql, &.{});
            const items = try allocator.alloc(T, rows.len);
            for (rows, 0..) |row, i| {
                items[i] = try hydrate(row, allocator);
            }
            return items;
        }

        /// DELETE by primary key `id`.
        pub fn deleteById(db: Database, id: anytype) !bool {
            const q = db_iface.sqlForDialect(delete_by_id_sql, db.dialect);
            const affected = try db.exec(q, &.{Value.from(id)});
            return affected > 0;
        }

        /// COUNT(*) rows in table.
        pub fn count(db: Database) !i64 {
            var buf: [128]u8 = undefined;
            var fba = std.heap.FixedBufferAllocator.init(&buf);
            const row = (try db.queryOne(fba.allocator(), count_sql, &.{})) orelse return 0;
            return try row.get(i64, 0, fba.allocator());
        }

        /// One-to-Many: e.g. `Model(User).hasMany(db, ctx.arena, Post, .user_id, user.id)`
        pub fn hasMany(
            db: Database,
            allocator: std.mem.Allocator,
            comptime Child: type,
            comptime fk_col: std.meta.FieldEnum(Child),
            parent_id: anytype,
        ) ![]Child {
            const child_fields = @typeInfo(Child).@"struct".fields;
            comptime var child_cols: []const u8 = "";
            inline for (child_fields, 0..) |f, i| {
                if (i > 0) child_cols = child_cols ++ ", ";
                child_cols = child_cols ++ f.name;
            }
            const pg_sql = "SELECT " ++ child_cols ++ " FROM " ++ Child.table_name ++ " WHERE " ++ @tagName(fk_col) ++ " = $1";
            const q = db_iface.sqlForDialect(pg_sql, db.dialect);

            const rows = try db.queryAll(allocator, q, &.{Value.from(parent_id)});
            const items = try allocator.alloc(Child, rows.len);
            for (rows, 0..) |row, i| {
                items[i] = try Model(Child).hydrate(row, allocator);
            }
            return items;
        }

        /// One-to-One: e.g. `Model(User).hasOne(db, ctx.arena, Profile, .user_id, user.id)`
        pub fn hasOne(
            db: Database,
            allocator: std.mem.Allocator,
            comptime Child: type,
            comptime fk_col: std.meta.FieldEnum(Child),
            parent_id: anytype,
        ) !?Child {
            return Model(Child).findBy(db, allocator, fk_col, parent_id);
        }

        /// Inverse (Many-to-One): e.g. `Model(Post).belongsTo(db, ctx.arena, User, post.user_id)`
        pub fn belongsTo(
            db: Database,
            allocator: std.mem.Allocator,
            comptime Parent: type,
            fk_value: anytype,
        ) !?Parent {
            return Model(Parent).findById(db, allocator, fk_value);
        }

        pub fn hydrate(row: Row, allocator: std.mem.Allocator) !T {
            return hydrateStruct(T, row, allocator);
        }
    };
}

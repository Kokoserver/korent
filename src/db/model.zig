//! Comptime ORM (`Model(T)`) generating SQL queries directly from Zig structs.
//! Supports full CRUD (`create`, `update`, `findById`, `findBy`, `all`, `deleteById`, `count`),
//! comptime projections (`exclude`, `select`, `Omit`, `Pick`), and relationships (`hasMany`, `hasOne`, `belongsTo`).

const std = @import("std");
const pg = @import("pg");
const Uuid = @import("../types/uuid.zig").Uuid;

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

        pub fn findById(pool: *pg.Pool, allocator: std.mem.Allocator, id: anytype) !?OutT {
            var row = (try pool.rowOpts(select_by_id_sql, .{unwrapValue(id)}, .{ .allocator = allocator })) orelse return null;
            defer row.deinit() catch {};
            return try hydrateStruct(OutT, row, allocator);
        }

        pub fn findBy(pool: *pg.Pool, allocator: std.mem.Allocator, comptime col: std.meta.FieldEnum(BaseT), value: anytype) !?OutT {
            const query_sql = comptime findBySql(col);
            var row = (try pool.rowOpts(query_sql, .{unwrapValue(value)}, .{ .allocator = allocator })) orelse return null;
            defer row.deinit() catch {};
            return try hydrateStruct(OutT, row, allocator);
        }

        pub fn all(pool: *pg.Pool, allocator: std.mem.Allocator) ![]OutT {
            var result = try pool.queryOpts(select_all_sql, .{}, .{ .allocator = allocator });
            defer result.deinit();

            var list: std.ArrayList(OutT) = .empty;
            while (try result.next()) |row| {
                try list.append(allocator, try hydrateStruct(OutT, row, allocator));
            }
            return list.toOwnedSlice(allocator);
        }
    };
}

pub fn hydrateStruct(comptime OutT: type, row: anytype, allocator: std.mem.Allocator) !OutT {
    const out_fields = @typeInfo(OutT).@"struct".fields;
    var item: OutT = undefined;
    inline for (out_fields, 0..) |f, i| {
        @field(item, f.name) = try hydrateFieldValue(f.type, row, i, allocator);
    }
    return item;
}

fn hydrateFieldValue(comptime FT: type, row: anytype, col_idx: usize, allocator: std.mem.Allocator) !FT {
    if (@typeInfo(FT) == .optional) {
        const ChildT = @typeInfo(FT).optional.child;
        if (@typeInfo(ChildT) == .@"struct" and @hasDecl(ChildT, "is_db_field")) {
            const Inner = ChildT.ValueType;
            if (Inner == Uuid) {
                const raw = (try row.get(?[]const u8, col_idx)) orelse return null;
                return .{ .value = .{ .bytes = raw[0..16].* } };
            } else if (Inner == []const u8) {
                const raw = (try row.get(?[]const u8, col_idx)) orelse return null;
                return .{ .value = try allocator.dupe(u8, raw) };
            } else {
                const val = (try row.get(?Inner, col_idx)) orelse return null;
                return .{ .value = val };
            }
        } else if (ChildT == []const u8) {
            const raw = (try row.get(?[]const u8, col_idx)) orelse return null;
            return try allocator.dupe(u8, raw);
        } else {
            return try row.get(FT, col_idx);
        }
    }
    if (FT == Uuid) {
        const raw = try row.get([]const u8, col_idx);
        return .{ .bytes = raw[0..16].* };
    }
    if (@typeInfo(FT) == .@"struct" and @hasDecl(FT, "is_db_field")) {
        const Inner = FT.ValueType;
        if (Inner == Uuid) {
            const raw = try row.get([]const u8, col_idx);
            return .{ .value = .{ .bytes = raw[0..16].* } };
        } else if (Inner == []const u8) {
            const raw = try row.get([]const u8, col_idx);
            return .{ .value = try allocator.dupe(u8, raw) };
        } else {
            return .{ .value = try row.get(Inner, col_idx) };
        }
    }
    if (@typeInfo(FT) == .@"struct" and @hasDecl(FT, "is_validated_field")) {
        const raw = try row.get([]const u8, col_idx);
        return .{ .value = try allocator.dupe(u8, raw) };
    }
    if (FT == []const u8) {
        return try allocator.dupe(u8, try row.get([]const u8, col_idx));
    }
    return try row.get(FT, col_idx);
}

fn UnwrappedParamType(comptime FT: type) type {
    if (@typeInfo(FT) == .optional) {
        return ?UnwrappedParamType(@typeInfo(FT).optional.child);
    }
    if (FT == Uuid) return []const u8;
    if (@typeInfo(FT) == .@"struct" and @hasDecl(FT, "is_db_field")) {
        return UnwrappedParamType(FT.ValueType);
    }
    if (@typeInfo(FT) == .@"struct" and @hasDecl(FT, "is_validated_field")) return []const u8;
    return FT;
}

fn unwrapValue(val: anytype) UnwrappedParamType(@TypeOf(val)) {
    const VT = @TypeOf(val);
    if (@typeInfo(VT) == .optional) {
        return if (val) |v| unwrapValue(v) else null;
    }
    if (VT == Uuid) return &val.bytes;
    if (@typeInfo(VT) == .@"struct" and @hasDecl(VT, "is_db_field")) {
        return unwrapValue(val.value);
    }
    if (@typeInfo(VT) == .@"struct" and @hasDecl(VT, "is_validated_field")) return val.value;
    return val;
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
        pub fn create(pool: *pg.Pool, allocator: std.mem.Allocator, item: T) !T {
            const args = structToTuple(item);
            var row = (try pool.rowOpts(insert_sql, args, .{ .allocator = allocator })) orelse {
                return error.InsertFailed;
            };
            defer row.deinit() catch {};
            return try hydrate(row, allocator);
        }

        /// Partial or full UPDATE by ID using any struct whose fields are a subset of T.
        pub fn update(pool: *pg.Pool, allocator: std.mem.Allocator, id: anytype, patch: anytype) !?T {
            const PatchT = @TypeOf(patch);
            const update_sql = comptime updateSql(PatchT);

            const args = patchWithIdTuple(patch, id);
            var row = (try pool.rowOpts(update_sql, args, .{ .allocator = allocator })) orelse return null;
            defer row.deinit() catch {};
            return try hydrate(row, allocator);
        }

        /// SELECT by primary key `id`.
        pub fn findById(pool: *pg.Pool, allocator: std.mem.Allocator, id: anytype) !?T {
            var row = (try pool.rowOpts(select_by_id_sql, .{unwrapParam(id)}, .{ .allocator = allocator })) orelse return null;
            defer row.deinit() catch {};
            return try hydrate(row, allocator);
        }

        /// Comptime-checked single-column lookup (e.g. `Model(User).findBy(db, ctx.arena, .email, "a@b.com")`).
        pub fn findBy(pool: *pg.Pool, allocator: std.mem.Allocator, comptime col: std.meta.FieldEnum(T), value: anytype) !?T {
            const query_sql = comptime findBySql(col);
            var row = (try pool.rowOpts(query_sql, .{unwrapParam(value)}, .{ .allocator = allocator })) orelse return null;
            defer row.deinit() catch {};
            return try hydrate(row, allocator);
        }

        /// SELECT all rows.
        pub fn all(pool: *pg.Pool, allocator: std.mem.Allocator) ![]T {
            var result = try pool.queryOpts(select_all_sql, .{}, .{ .allocator = allocator });
            defer result.deinit();

            var list: std.ArrayList(T) = .empty;
            while (try result.next()) |row| {
                try list.append(allocator, try hydrate(row, allocator));
            }
            return list.toOwnedSlice(allocator);
        }

        /// DELETE by primary key `id`.
        pub fn deleteById(pool: *pg.Pool, id: anytype) !bool {
            const affected = (try pool.exec(delete_by_id_sql, .{unwrapParam(id)})) orelse 0;
            return affected > 0;
        }

        /// COUNT(*) rows in table.
        pub fn count(pool: *pg.Pool) !i64 {
            var row = (try pool.row(count_sql, .{})) orelse return 0;
            defer row.deinit() catch {};
            return try row.get(i64, 0);
        }

        /// One-to-Many: e.g. `Model(User).hasMany(db, ctx.arena, Post, .user_id, user.id)`
        pub fn hasMany(
            pool: *pg.Pool,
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

            const query_sql = "SELECT " ++ child_cols ++ " FROM " ++ Child.table_name ++ " WHERE " ++ @tagName(fk_col) ++ " = $1";
            var result = try pool.queryOpts(query_sql, .{unwrapParam(parent_id)}, .{ .allocator = allocator });
            defer result.deinit();

            var list: std.ArrayList(Child) = .empty;
            while (try result.next()) |row| {
                try list.append(allocator, try Model(Child).hydrate(row, allocator));
            }
            return list.toOwnedSlice(allocator);
        }

        /// One-to-One: e.g. `Model(User).hasOne(db, ctx.arena, Profile, .user_id, user.id)`
        pub fn hasOne(
            pool: *pg.Pool,
            allocator: std.mem.Allocator,
            comptime Child: type,
            comptime fk_col: std.meta.FieldEnum(Child),
            parent_id: anytype,
        ) !?Child {
            return Model(Child).findBy(pool, allocator, fk_col, parent_id);
        }

        /// Inverse (Many-to-One): e.g. `Model(Post).belongsTo(db, ctx.arena, User, post.user_id)`
        pub fn belongsTo(
            pool: *pg.Pool,
            allocator: std.mem.Allocator,
            comptime Parent: type,
            fk_value: anytype,
        ) !?Parent {
            return Model(Parent).findById(pool, allocator, fk_value);
        }

        pub fn hydrate(row: anytype, allocator: std.mem.Allocator) !T {
            return hydrateStruct(T, row, allocator);
        }

        fn UnwrappedType(comptime FT: type) type {
            if (@typeInfo(FT) == .optional) {
                return ?UnwrappedType(@typeInfo(FT).optional.child);
            }
            if (FT == Uuid) return []const u8;
            if (@typeInfo(FT) == .@"struct" and @hasDecl(FT, "is_db_field")) {
                return UnwrappedType(FT.ValueType);
            }
            if (@typeInfo(FT) == .@"struct" and @hasDecl(FT, "is_validated_field")) return []const u8;
            return FT;
        }

        fn unwrapParam(val: anytype) UnwrappedType(@TypeOf(val)) {
            const VT = @TypeOf(val);
            if (@typeInfo(VT) == .optional) {
                return if (val) |v| unwrapParam(v) else null;
            }
            if (VT == Uuid) return &val.bytes;
            if (@typeInfo(VT) == .@"struct" and @hasDecl(VT, "is_db_field")) {
                return unwrapParam(val.value);
            }
            if (@typeInfo(VT) == .@"struct" and @hasDecl(VT, "is_validated_field")) return val.value;
            return val;
        }

        fn structToTuple(item: T) std.meta.Tuple(&blk: {
            var types: [fields.len]type = undefined;
            for (fields, 0..) |f, i| types[i] = UnwrappedType(f.type);
            break :blk types;
        }) {
            var out: std.meta.Tuple(&blk: {
                var types: [fields.len]type = undefined;
                for (fields, 0..) |f, i| types[i] = UnwrappedType(f.type);
                break :blk types;
            }) = undefined;
            inline for (fields, 0..) |f, i| {
                out[i] = unwrapParam(@field(item, f.name));
            }
            return out;
        }

        fn patchWithIdTuple(patch: anytype, id: anytype) std.meta.Tuple(&blk: {
            const p_fields = @typeInfo(@TypeOf(patch)).@"struct".fields;
            var types: [p_fields.len + 1]type = undefined;
            for (p_fields, 0..) |pf, i| types[i] = UnwrappedType(pf.type);
            types[p_fields.len] = UnwrappedType(@TypeOf(id));
            break :blk types;
        }) {
            const p_fields = @typeInfo(@TypeOf(patch)).@"struct".fields;
            var out: std.meta.Tuple(&blk: {
                var types: [p_fields.len + 1]type = undefined;
                for (p_fields, 0..) |pf, i| types[i] = UnwrappedType(pf.type);
                types[p_fields.len] = UnwrappedType(@TypeOf(id));
                break :blk types;
            }) = undefined;
            inline for (p_fields, 0..) |pf, i| {
                out[i] = unwrapParam(@field(patch, pf.name));
            }
            out[p_fields.len] = unwrapParam(id);
            return out;
        }
    };
}

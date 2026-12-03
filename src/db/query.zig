//! Chainable SQL query builder (`Query(T)`), pagination (`Page(T)`),
//! column projections (`exclude`, `select`), and atomic `transaction` helper.
//! Database-agnostic: works with any `Database` driver (PostgreSQL, SQLite, MySQL, or mock).

const std = @import("std");
const db_iface = @import("database.zig");
const Database = db_iface.Database;
const model_mod = @import("model.zig");
const Omit = model_mod.Omit;
const Pick = model_mod.Pick;

pub const OrderDir = enum { asc, desc };

/// Standard paginated response envelope returned by `Query(T).paginate(...)`.
pub fn Page(comptime T: type) type {
    return struct {
        items: []T,
        total: i64,
        page: usize,
        per_page: usize,
        total_pages: usize,
    };
}

/// Chainable SQL query builder with optional projection (`OutT` defaults to `BaseT`).
pub fn ProjectedQuery(comptime BaseT: type, comptime OutT: type) type {
    const out_fields = @typeInfo(OutT).@"struct".fields;
    comptime var cols: []const u8 = "";
    inline for (out_fields, 0..) |f, i| {
        if (i > 0) cols = cols ++ ", ";
        cols = cols ++ f.name;
    }

    return struct {
        const Self = @This();
        pub const Output = OutT;

        db: ?Database = null,
        allocator: std.mem.Allocator,
        order_col: ?[]const u8 = null,
        order_dir: OrderDir = .asc,
        limit_val: ?usize = null,
        offset_val: ?usize = null,

        pub fn init(db: Database, allocator: std.mem.Allocator) Self {
            return .{ .db = db, .allocator = allocator };
        }

        pub fn fromDatabase(source: anytype) !Self {
            const request_db = try db_iface.resolveRequestDatabase(source);
            return .{ .db = request_db.database, .allocator = request_db.allocator };
        }

        pub fn fromDatabaseWithAllocator(source: anytype, allocator: std.mem.Allocator) !Self {
            return .{ .db = try db_iface.resolveDatabase(source), .allocator = allocator };
        }

        /// Exclude the columns declared in `BaseT.hidden` from the SQL `SELECT` and output type.
        pub fn exclude() type {
            return ProjectedQuery(BaseT, model_mod.OmitHidden(BaseT));
        }

        /// Explicitly opts into reading every field, including those declared in `BaseT.hidden`.
        pub fn includeAll() type {
            return ProjectedQuery(BaseT, BaseT);
        }

        /// Exclude explicit columns when a projection differs from `BaseT.hidden`.
        pub fn excludeFields(comptime excluded: []const std.meta.FieldEnum(BaseT)) type {
            if (comptime model_mod.includesAllHiddenFields(BaseT, OutT)) {
                return ProjectedQuery(BaseT, Omit(BaseT, excluded));
            }
            return ProjectedQuery(BaseT, model_mod.OmitHiddenAnd(BaseT, excluded));
        }

        /// Select ONLY specific columns in the SQL `SELECT` and returned struct at comptime.
        pub fn select(comptime included: []const std.meta.FieldEnum(BaseT)) type {
            if (comptime !model_mod.includesAllHiddenFields(BaseT, OutT) and @hasDecl(BaseT, "hidden")) {
                inline for (included) |field| {
                    inline for (BaseT.hidden) |hidden_name| {
                        if (std.mem.eql(u8, @tagName(field), hidden_name)) {
                            @compileError("Cannot select hidden field '" ++ hidden_name ++ "' by default; use includeAll().select(...)");
                        }
                    }
                }
            }
            return ProjectedQuery(BaseT, Pick(BaseT, included));
        }

        pub fn orderBy(self: Self, comptime col: std.meta.FieldEnum(BaseT), dir: OrderDir) Self {
            var next = self;
            next.order_col = @tagName(col);
            next.order_dir = dir;
            return next;
        }

        pub fn limit(self: Self, n: usize) Self {
            var next = self;
            next.limit_val = n;
            return next;
        }

        pub fn offset(self: Self, n: usize) Self {
            var next = self;
            next.offset_val = n;
            return next;
        }

        pub fn buildSql(self: Self, where_sql: ?[]const u8) ![]u8 {
            var sql: std.ArrayList(u8) = .empty;
            errdefer sql.deinit(self.allocator);

            try sql.appendSlice(self.allocator, "SELECT " ++ cols ++ " FROM " ++ BaseT.table_name);

            if (where_sql) |w| {
                try sql.appendSlice(self.allocator, " WHERE ");
                try sql.appendSlice(self.allocator, w);
            }
            if (self.order_col) |col| {
                try sql.appendSlice(self.allocator, " ORDER BY ");
                try sql.appendSlice(self.allocator, col);
                try sql.appendSlice(self.allocator, if (self.order_dir == .desc) " DESC" else " ASC");
            }
            if (self.limit_val) |l| {
                var buf: [32]u8 = undefined;
                const s = std.fmt.bufPrint(&buf, " LIMIT {d}", .{l}) catch unreachable;
                try sql.appendSlice(self.allocator, s);
            }
            if (self.offset_val) |o| {
                var buf: [32]u8 = undefined;
                const s = std.fmt.bufPrint(&buf, " OFFSET {d}", .{o}) catch unreachable;
                try sql.appendSlice(self.allocator, s);
            }
            return sql.toOwnedSlice(self.allocator);
        }

        pub fn buildCountSql(self: Self, where_sql: ?[]const u8) ![]u8 {
            var sql: std.ArrayList(u8) = .empty;
            errdefer sql.deinit(self.allocator);

            try sql.appendSlice(self.allocator, "SELECT COUNT(*) FROM " ++ BaseT.table_name);
            if (where_sql) |w| {
                try sql.appendSlice(self.allocator, " WHERE ");
                try sql.appendSlice(self.allocator, w);
            }
            return sql.toOwnedSlice(self.allocator);
        }

        /// Executes the query with optional WHERE clause + parameterized args.
        pub fn fetch(self: Self, where_sql: ?[]const u8, args: anytype) ![]OutT {
            const db = self.db orelse return error.DatabaseNotConfigured;
            const raw_sql = try self.buildSql(where_sql);
            defer self.allocator.free(raw_sql);

            const formatted = try db_iface.formatSql(self.allocator, db.dialect, raw_sql);
            defer if (formatted.owned) self.allocator.free(formatted.sql);

            const params = db_iface.tupleToValues(args);
            const rows = try db.queryAll(self.allocator, formatted.sql, &params);
            const items = try self.allocator.alloc(OutT, rows.len);
            for (rows, 0..) |row, i| {
                items[i] = try model_mod.hydrateStruct(OutT, row, self.allocator);
            }
            return items;
        }

        /// Fetches a 1-indexed page of results along with `total` and `total_pages`.
        pub fn paginate(self: Self, where_sql: ?[]const u8, args: anytype, page_num: usize, per_page: usize) !Page(OutT) {
            const db = self.db orelse return error.DatabaseNotConfigured;
            const safe_page = if (page_num == 0) 1 else page_num;
            const safe_per_page = if (per_page == 0) 20 else per_page;

            const raw_count_sql = try self.buildCountSql(where_sql);
            defer self.allocator.free(raw_count_sql);

            const formatted = try db_iface.formatSql(self.allocator, db.dialect, raw_count_sql);
            defer if (formatted.owned) self.allocator.free(formatted.sql);

            const params = db_iface.tupleToValues(args);
            const count_row = try db.queryOne(self.allocator, formatted.sql, &params);
            const total: i64 = if (count_row) |r| try r.get(i64, 0, self.allocator) else 0;

            const paged = self.limit(safe_per_page).offset((safe_page - 1) * safe_per_page);
            const items = try paged.fetch(where_sql, args);

            const total_u: usize = if (total > 0) @intCast(total) else 0;
            const total_pages = (total_u + safe_per_page - 1) / safe_per_page;

            return .{
                .items = items,
                .total = total,
                .page = safe_page,
                .per_page = safe_per_page,
                .total_pages = total_pages,
            };
        }
    };
}

pub fn Query(comptime T: type) type {
    @setEvalBranchQuota(10000);
    return ProjectedQuery(T, model_mod.OmitHidden(T));
}

/// Runs a callback inside a database transaction; rolls back automatically on any error.
pub fn transaction(db: Database, ctx: anytype, comptime func: anytype) !void {
    const tx = try db.begin();
    defer tx.release();
    errdefer tx.rollback() catch {};

    try func(tx, ctx);
    try tx.commit();
}

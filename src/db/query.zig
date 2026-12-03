//! Chainable SQL query builder (`Query(T)`), pagination (`Page(T)`),
//! column projections (`exclude`, `select`), and atomic `transaction` helper.

const std = @import("std");
const pg = @import("pg");
const model_mod = @import("model.zig");
const Model = model_mod.Model;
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

        pool: ?*pg.Pool = null,
        allocator: std.mem.Allocator,
        order_col: ?[]const u8 = null,
        order_dir: OrderDir = .asc,
        limit_val: ?usize = null,
        offset_val: ?usize = null,

        pub fn init(pool: *pg.Pool, allocator: std.mem.Allocator) Self {
            return .{ .pool = pool, .allocator = allocator };
        }

        /// Exclude specific columns from the SQL `SELECT` and returned struct at comptime.
        pub fn exclude(comptime excluded: []const std.meta.FieldEnum(BaseT)) type {
            return ProjectedQuery(BaseT, Omit(BaseT, excluded));
        }

        /// Select ONLY specific columns in the SQL `SELECT` and returned struct at comptime.
        pub fn select(comptime included: []const std.meta.FieldEnum(BaseT)) type {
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
            const pool = self.pool orelse return error.DatabaseNotConfigured;
            const query_sql = try self.buildSql(where_sql);
            defer self.allocator.free(query_sql);

            var result = try pool.queryOpts(query_sql, args, .{ .allocator = self.allocator });
            defer result.deinit();

            var list: std.ArrayList(OutT) = .empty;
            while (try result.next()) |row| {
                try list.append(self.allocator, try model_mod.hydrateStruct(OutT, row, self.allocator));
            }
            return list.toOwnedSlice(self.allocator);
        }

        /// Fetches a 1-indexed page of results along with `total` and `total_pages`.
        pub fn paginate(self: Self, where_sql: ?[]const u8, args: anytype, page_num: usize, per_page: usize) !Page(OutT) {
            const pool = self.pool orelse return error.DatabaseNotConfigured;
            const safe_page = if (page_num == 0) 1 else page_num;
            const safe_per_page = if (per_page == 0) 20 else per_page;

            const count_sql = try self.buildCountSql(where_sql);
            defer self.allocator.free(count_sql);

            var count_row = try pool.row(count_sql, args);
            const total: i64 = if (count_row) |*r| blk: {
                defer r.deinit() catch {};
                break :blk try r.get(i64, 0);
            } else 0;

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
    return ProjectedQuery(T, T);
}

/// Runs a callback inside a PostgreSQL transaction; rolls back automatically on any error.
pub fn transaction(pool: *pg.Pool, ctx: anytype, comptime func: anytype) !void {
    var conn = try pool.acquire();
    defer conn.release();

    try conn.begin();
    errdefer conn.rollback() catch {};

    try func(conn, ctx);
    try conn.commit();
}

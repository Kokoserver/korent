const std = @import("std");
const pg = @import("pg");
const Model = @import("model.zig").Model;

pub const OrderDir = enum { asc, desc };

pub fn Query(comptime T: type) type {
    const fields = @typeInfo(T).@"struct".fields;
    comptime var cols: []const u8 = "";
    inline for (fields, 0..) |f, i| {
        if (i > 0) cols = cols ++ ", ";
        cols = cols ++ f.name;
    }

    return struct {
        const Self = @This();

        pool: ?*pg.Pool = null,
        allocator: std.mem.Allocator,
        order_col: ?[]const u8 = null,
        order_dir: OrderDir = .asc,
        limit_val: ?usize = null,
        offset_val: ?usize = null,

        pub fn init(pool: *pg.Pool, allocator: std.mem.Allocator) Self {
            return .{ .pool = pool, .allocator = allocator };
        }

        pub fn orderBy(self: Self, comptime col: std.meta.FieldEnum(T), dir: OrderDir) Self {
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

            try sql.appendSlice(self.allocator, "SELECT " ++ cols ++ " FROM " ++ T.table_name);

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

        /// Executes the query with optional WHERE clause + parameterized args.
        pub fn fetch(self: Self, where_sql: ?[]const u8, args: anytype) ![]T {
            const pool = self.pool orelse return error.DatabaseNotConfigured;
            const query_sql = try self.buildSql(where_sql);
            defer self.allocator.free(query_sql);

            var result = try pool.queryOpts(query_sql, args, .{ .allocator = self.allocator });
            defer result.deinit();

            var list: std.ArrayList(T) = .empty;
            while (try result.next()) |row| {
                try list.append(self.allocator, try Model(T).hydrate(row, self.allocator));
            }
            return list.toOwnedSlice(self.allocator);
        }
    };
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

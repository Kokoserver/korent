//! Chainable SQL query builder (`Query(T)`), pagination (`Page(T)`),
//! column projections (`exclude`, `select`), and atomic `transaction` helper.
//! Database-agnostic: works with any `Database` driver (PostgreSQL, SQLite, MySQL, or mock).
//!
//! Contributor notes:
//! - **Comptime column lists**: `ProjectedQuery(BaseT, OutT)` constructs the `SELECT col1, col2`
//!   column list entirely at comptime from `@typeInfo(OutT).@"struct".fields`, so queries never
//!   use `SELECT *` and hidden fields (`pub const hidden`) are excluded from SQL by default.
//! - **Single-allocation SQL assembly**: `buildSql` and `buildCountSql` precompute exact output
//!   lengths so each query string is built in one allocation without `ArrayList` growth reallocs.
//! - **Dialect rewriting**: All builders emit PostgreSQL-style `$1, $2, ...` placeholders and
//!   delegate to `db_iface.formatSql` so SQLite/MySQL drivers receive `?` placeholders.

const std = @import("std");
const db_iface = @import("database.zig");
const Database = db_iface.Database;
const model_mod = @import("model.zig");
const Omit = model_mod.Omit;
const Pick = model_mod.Pick;

pub const OrderDir = enum { asc, desc };

/// Comparison operators supported by typed `Query(T).where*` builders.
pub const FilterOp = enum {
    eq,
    ne,
    gt,
    gte,
    lt,
    lte,
    like,

    pub fn sql(self: FilterOp) []const u8 {
        return switch (self) {
            .eq => "=",
            .ne => "!=",
            .gt => ">",
            .gte => ">=",
            .lt => "<",
            .lte => "<=",
            .like => "LIKE",
        };
    }
};

pub const Filter = struct {
    col: []const u8,
    op: FilterOp,
    value: db_iface.Value,
};

pub const max_query_filters: usize = 16;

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
        filters: [max_query_filters]Filter = undefined,
        filter_count: usize = 0,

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

        fn addFilter(self: Self, comptime col: std.meta.FieldEnum(BaseT), op: FilterOp, val: anytype) Self {
            var next = self;
            if (next.filter_count < max_query_filters) {
                next.filters[next.filter_count] = .{
                    .col = @tagName(col),
                    .op = op,
                    .value = db_iface.Value.from(val),
                };
                next.filter_count += 1;
            }
            return next;
        }

        /// Adds a comptime-checked `WHERE col = $N` filter (chained with `AND`).
        pub fn whereEq(self: Self, comptime col: std.meta.FieldEnum(BaseT), val: anytype) Self {
            return self.addFilter(col, .eq, val);
        }

        /// Adds a comptime-checked `WHERE col != $N` filter.
        pub fn whereNe(self: Self, comptime col: std.meta.FieldEnum(BaseT), val: anytype) Self {
            return self.addFilter(col, .ne, val);
        }

        /// Adds a comptime-checked `WHERE col > $N` filter.
        pub fn whereGt(self: Self, comptime col: std.meta.FieldEnum(BaseT), val: anytype) Self {
            return self.addFilter(col, .gt, val);
        }

        /// Adds a comptime-checked `WHERE col >= $N` filter.
        pub fn whereGte(self: Self, comptime col: std.meta.FieldEnum(BaseT), val: anytype) Self {
            return self.addFilter(col, .gte, val);
        }

        /// Adds a comptime-checked `WHERE col < $N` filter.
        pub fn whereLt(self: Self, comptime col: std.meta.FieldEnum(BaseT), val: anytype) Self {
            return self.addFilter(col, .lt, val);
        }

        /// Adds a comptime-checked `WHERE col <= $N` filter.
        pub fn whereLte(self: Self, comptime col: std.meta.FieldEnum(BaseT), val: anytype) Self {
            return self.addFilter(col, .lte, val);
        }

        /// Adds a comptime-checked `WHERE col LIKE $N` filter.
        pub fn whereLike(self: Self, comptime col: std.meta.FieldEnum(BaseT), pattern: []const u8) Self {
            return self.addFilter(col, .like, pattern);
        }

        fn buildFilterWhereClause(self: Self) !?[]u8 {
            if (self.filter_count == 0) return null;
            var buf: std.ArrayList(u8) = .empty;
            errdefer buf.deinit(self.allocator);
            for (self.filters[0..self.filter_count], 0..) |flt, i| {
                if (i > 0) try buf.appendSlice(self.allocator, " AND ");
                try buf.appendSlice(self.allocator, flt.col);
                try buf.append(self.allocator, ' ');
                try buf.appendSlice(self.allocator, flt.op.sql());
                var pbuf: [24]u8 = undefined;
                const ph = std.fmt.bufPrint(&pbuf, " ${d}", .{i + 1}) catch unreachable;
                try buf.appendSlice(self.allocator, ph);
            }
            return try buf.toOwnedSlice(self.allocator);
        }

        /// Builds the full `SELECT` SQL for chained `.where*()` filters.
        pub fn buildFilteredSql(self: Self) ![]u8 {
            const where_clause = try self.buildFilterWhereClause();
            defer if (where_clause) |w| self.allocator.free(w);
            return self.buildSql(where_clause);
        }

        /// Executes the query using chained `.where*()` filters and returns all matching rows.
        pub fn all(self: Self) ![]OutT {
            const db = self.db orelse return error.DatabaseNotConfigured;
            const raw_sql = try self.buildFilteredSql();
            defer self.allocator.free(raw_sql);

            const formatted = try db_iface.formatSql(self.allocator, db.dialect, raw_sql);
            defer if (formatted.owned) self.allocator.free(formatted.sql);

            var params: [max_query_filters]db_iface.Value = undefined;
            for (self.filters[0..self.filter_count], 0..) |flt, i| {
                params[i] = flt.value;
            }
            const rows = try db.queryAll(self.allocator, formatted.sql, params[0..self.filter_count]);
            const items = try self.allocator.alloc(OutT, rows.len);
            for (rows, 0..) |row, i| {
                items[i] = try model_mod.hydrateStruct(OutT, row, self.allocator);
            }
            return items;
        }

        /// Executes the query using chained `.where*()` filters with `LIMIT 1` and returns the first row or `null`.
        pub fn first(self: Self) !?OutT {
            const items = try self.limit(1).all();
            if (items.len == 0) return null;
            return items[0];
        }

        /// Counts rows matching the chained `.where*()` filters.
        pub fn countFiltered(self: Self) !i64 {
            const db = self.db orelse return error.DatabaseNotConfigured;
            const where_clause = try self.buildFilterWhereClause();
            defer if (where_clause) |w| self.allocator.free(w);

            const raw_sql = try self.buildCountSql(where_clause);
            defer self.allocator.free(raw_sql);

            const formatted = try db_iface.formatSql(self.allocator, db.dialect, raw_sql);
            defer if (formatted.owned) self.allocator.free(formatted.sql);

            var params: [max_query_filters]db_iface.Value = undefined;
            for (self.filters[0..self.filter_count], 0..) |flt, i| {
                params[i] = flt.value;
            }
            const row = try db.queryOne(self.allocator, formatted.sql, params[0..self.filter_count]);
            return if (row) |r| try r.get(i64, 0, self.allocator) else 0;
        }

        /// Builds the `SELECT <cols> FROM <table> [WHERE ...] [ORDER BY ...] [LIMIT ...] [OFFSET ...]`
        /// SQL string in a single exact allocation.
        pub fn buildSql(self: Self, where_sql: ?[]const u8) ![]u8 {
            const base = "SELECT " ++ cols ++ " FROM " ++ BaseT.table_name;
            var limit_buf: [32]u8 = undefined;
            const limit_part: []const u8 = if (self.limit_val) |l|
                std.fmt.bufPrint(&limit_buf, " LIMIT {d}", .{l}) catch unreachable
            else
                "";
            var offset_buf: [32]u8 = undefined;
            const offset_part: []const u8 = if (self.offset_val) |o|
                std.fmt.bufPrint(&offset_buf, " OFFSET {d}", .{o}) catch unreachable
            else
                "";
            const order_dir_part: []const u8 = if (self.order_dir == .desc) " DESC" else " ASC";

            var total_len: usize = base.len + limit_part.len + offset_part.len;
            if (where_sql) |w| total_len += " WHERE ".len + w.len;
            if (self.order_col) |col| total_len += " ORDER BY ".len + col.len + order_dir_part.len;

            const out = try self.allocator.alloc(u8, total_len);
            var pos: usize = 0;

            @memcpy(out[pos .. pos + base.len], base);
            pos += base.len;

            if (where_sql) |w| {
                @memcpy(out[pos .. pos + " WHERE ".len], " WHERE ");
                pos += " WHERE ".len;
                @memcpy(out[pos .. pos + w.len], w);
                pos += w.len;
            }
            if (self.order_col) |col| {
                @memcpy(out[pos .. pos + " ORDER BY ".len], " ORDER BY ");
                pos += " ORDER BY ".len;
                @memcpy(out[pos .. pos + col.len], col);
                pos += col.len;
                @memcpy(out[pos .. pos + order_dir_part.len], order_dir_part);
                pos += order_dir_part.len;
            }
            if (limit_part.len > 0) {
                @memcpy(out[pos .. pos + limit_part.len], limit_part);
                pos += limit_part.len;
            }
            if (offset_part.len > 0) {
                @memcpy(out[pos .. pos + offset_part.len], offset_part);
                pos += offset_part.len;
            }
            return out;
        }

        /// Builds the `SELECT COUNT(*) FROM <table> [WHERE ...]` SQL string in a single exact allocation.
        pub fn buildCountSql(self: Self, where_sql: ?[]const u8) ![]u8 {
            const base = "SELECT COUNT(*) FROM " ++ BaseT.table_name;
            if (where_sql) |w| {
                const out = try self.allocator.alloc(u8, base.len + " WHERE ".len + w.len);
                @memcpy(out[0..base.len], base);
                @memcpy(out[base.len .. base.len + " WHERE ".len], " WHERE ");
                @memcpy(out[base.len + " WHERE ".len ..], w);
                return out;
            }
            return self.allocator.dupe(u8, base);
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

        /// Counts rows matching an optional `WHERE` clause + parameterized `args`.
        pub fn count(self: Self, where_sql: ?[]const u8, args: anytype) !i64 {
            const db = self.db orelse return error.DatabaseNotConfigured;
            const raw_count_sql = try self.buildCountSql(where_sql);
            defer self.allocator.free(raw_count_sql);

            const formatted = try db_iface.formatSql(self.allocator, db.dialect, raw_count_sql);
            defer if (formatted.owned) self.allocator.free(formatted.sql);

            const params = db_iface.tupleToValues(args);
            const count_row = try db.queryOne(self.allocator, formatted.sql, &params);
            return if (count_row) |r| try r.get(i64, 0, self.allocator) else 0;
        }

        /// Bulk `DELETE FROM <table> WHERE ...` returning the number of deleted rows.
        pub fn deleteWhere(self: Self, where_sql: []const u8, args: anytype) !usize {
            const db = self.db orelse return error.DatabaseNotConfigured;
            const raw_sql = try std.fmt.allocPrint(self.allocator, "DELETE FROM " ++ BaseT.table_name ++ " WHERE {s}", .{where_sql});
            defer self.allocator.free(raw_sql);

            const formatted = try db_iface.formatSql(self.allocator, db.dialect, raw_sql);
            defer if (formatted.owned) self.allocator.free(formatted.sql);

            const params = db_iface.tupleToValues(args);
            return try db.exec(formatted.sql, &params);
        }

        /// Bulk `UPDATE <table> SET ... WHERE ...` with comptime-checked `patch` fields and automatic `$N` placeholder shifting.
        pub fn updateWhere(self: Self, patch: anytype, where_sql: []const u8, where_args: anytype) !usize {
            const db = self.db orelse return error.DatabaseNotConfigured;
            const PatchT = @TypeOf(patch);
            const p_fields = @typeInfo(PatchT).@"struct".fields;
            if (p_fields.len == 0) @compileError("updateWhere() patch struct cannot be empty");

            const set_clause = comptime blk: {
                @setEvalBranchQuota(500_000);
                var s: []const u8 = "";
                for (p_fields, 0..) |pf, i| {
                    if (!@hasField(BaseT, pf.name)) {
                        @compileError("Field '" ++ pf.name ++ "' does not exist on model " ++ @typeName(BaseT));
                    }
                    if (i > 0) s = s ++ ", ";
                    s = s ++ pf.name ++ " = " ++ std.fmt.comptimePrint("${d}", .{i + 1});
                }
                break :blk s;
            };

            // Shift `$1, $2, ...` inside `where_sql` by `p_fields.len` so params align seamlessly.
            const shifted_where = try shiftPlaceholders(self.allocator, where_sql, p_fields.len);
            defer self.allocator.free(shifted_where);

            const raw_sql = try std.fmt.allocPrint(self.allocator, "UPDATE " ++ BaseT.table_name ++ " SET " ++ set_clause ++ " WHERE {s}", .{shifted_where});
            defer self.allocator.free(raw_sql);

            const formatted = try db_iface.formatSql(self.allocator, db.dialect, raw_sql);
            defer if (formatted.owned) self.allocator.free(formatted.sql);

            const w_params = db_iface.tupleToValues(where_args);
            var all_params: [p_fields.len + w_params.len]db_iface.Value = undefined;
            inline for (p_fields, 0..) |pf, i| {
                all_params[i] = db_iface.Value.from(@field(patch, pf.name));
            }
            for (w_params, 0..) |wp, i| {
                all_params[p_fields.len + i] = wp;
            }
            return try db.exec(formatted.sql, &all_params);
        }
    };
}

/// Shifts every unquoted `$N` positional parameter in `sql` by `+offset`
/// so `WHERE` parameters align after `UPDATE ... SET` parameters.
/// Uses chunked slice copies instead of byte-by-byte appends.
fn shiftPlaceholders(allocator: std.mem.Allocator, sql: []const u8, offset: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, sql.len + 16);

    var in_quote = false;
    var chunk_start: usize = 0;
    var i: usize = 0;
    while (i < sql.len) {
        const c = sql[i];
        if (c == '\'') {
            in_quote = !in_quote;
            i += 1;
            continue;
        }
        if (!in_quote and c == '$' and i + 1 < sql.len and std.ascii.isDigit(sql[i + 1])) {
            var j = i + 1;
            while (j < sql.len and std.ascii.isDigit(sql[j])) : (j += 1) {}
            if (std.fmt.parseInt(usize, sql[i + 1 .. j], 10)) |n| {
                if (i > chunk_start) {
                    try out.appendSlice(allocator, sql[chunk_start..i]);
                }
                var num_buf: [24]u8 = undefined;
                const shifted = std.fmt.bufPrint(&num_buf, "${d}", .{n + offset}) catch unreachable;
                try out.appendSlice(allocator, shifted);
                i = j;
                chunk_start = j;
                continue;
            } else |_| {
                i = j;
                continue;
            }
        }
        i += 1;
    }
    if (chunk_start < sql.len) {
        try out.appendSlice(allocator, sql[chunk_start..]);
    }
    return out.toOwnedSlice(allocator);
}

pub fn Query(comptime T: type) type {
    @setEvalBranchQuota(500_000);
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

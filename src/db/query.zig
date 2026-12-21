//! Chainable SQL query builder (`Query(T)`), pagination (`Page(T)`),
//! column projections (`exclude`, `select`), and atomic `transaction` helper.
//! Database-agnostic: works with any `Database` driver (PostgreSQL, SQLite, MySQL, or mock).
//!
//! Zig 0.17.0 learning references:
//! - Compile-time SQL projection (`comptime`): https://ziglang.org/documentation/0.17.0/#comptime
//! - Checked integer arithmetic (`std.math.mul`, `std.math.divCeil`):
//!   https://ziglang.org/documentation/0.17.0/#Integer-Overflow
//! - Stack buffers (`encoding.formatUintBuf`) vs `std.fmt`
//!
//! Assumptions & invariants:
//! - **Comptime column lists**: `ProjectedQuery(BaseT, OutT)` constructs the `SELECT col1, col2`
//!   column list once at comptime via `projection.columnList(OutT)`, so queries never
//!   use `SELECT *` and hidden fields (`pub const hidden`) are excluded by default.
//! - **Single-allocation SQL assembly**: `buildSql`, `buildCountSql`, `buildFilteredSql`,
//!   and `countFiltered` compute exact output lengths or pre-reserve capacity so SQL is
//!   assembled in one allocation.
//! - **Filter limit**: Up to `max_query_filters` (16) `.where*()` predicates can be chained.
//!   Exceeding 16 predicates records `filter_overflow = true` and fails loudly with
//!   `error.TooManyQueryFilters` on execution/build (never silently dropped).
//! - **Raw `where_sql` vs chained `.where*()`**: `fetch`, `paginate`, `count`, `deleteWhere`,
//!   and `updateWhere` accept explicit parameterized `where_sql` (with `$1..$N` placeholders;
//!   never interpolate untrusted user input!) and ignore chained `.where*()` filters.

const std = @import("std");
const db_iface = @import("database.zig");
const Database = db_iface.Database;
const model_mod = @import("model.zig");
const projection = @import("projection.zig");
const encoding = @import("../core/encoding.zig");
const Omit = projection.Omit;
const Pick = projection.Pick;

/// Sort direction for `Query(T).orderBy(...)`.
pub const OrderDir = enum {
    /// Ascending order (`ASC`).
    asc,
    /// Descending order (`DESC`).
    desc,
};

/// Comparison operators supported by typed `Query(T).where*` builders.
pub const FilterOp = enum {
    eq,
    ne,
    gt,
    gte,
    lt,
    lte,
    like,
    is_not_null,

    pub fn sql(self: FilterOp) []const u8 {
        return switch (self) {
            .eq => "=",
            .ne => "!=",
            .gt => ">",
            .gte => ">=",
            .lt => "<",
            .lte => "<=",
            .like => "LIKE",
            .is_not_null => "IS NOT NULL",
        };
    }
};

fn validateJsonPath(path: []const u8) !void {
    if (path.len == 0) return error.InvalidJsonPath;
    var it = std.mem.splitScalar(u8, path, '.');
    while (it.next()) |seg| {
        if (seg.len == 0) return error.InvalidJsonPath;
        for (seg) |c| {
            if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') {
                return error.InvalidJsonPath;
            }
        }
    }
}

fn isAllDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (!std.ascii.isDigit(c)) return false;
    }
    return true;
}

fn appendJsonPathDollar(out: *std.ArrayList(u8), allocator: std.mem.Allocator, path: []const u8) !void {
    try out.append(allocator, '$');
    var it = std.mem.splitScalar(u8, path, '.');
    while (it.next()) |seg| {
        if (isAllDigits(seg)) {
            try out.append(allocator, '[');
            try out.appendSlice(allocator, seg);
            try out.append(allocator, ']');
        } else {
            try out.append(allocator, '.');
            try out.appendSlice(allocator, seg);
        }
    }
}

fn appendJsonExtractExpr(
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    dialect: db_iface.Dialect,
    col: []const u8,
    path: []const u8,
    op: FilterOp,
    val: db_iface.Value,
) !void {
    try validateJsonPath(path);
    switch (dialect) {
        .postgres => {
            const cast_type: ?[]const u8 = if (op == .is_not_null) null else switch (val) {
                .int => "BIGINT",
                .float => "DOUBLE PRECISION",
                .bool => "BOOLEAN",
                else => null,
            };
            if (cast_type != null) try out.appendSlice(allocator, "CAST(");
            try out.appendSlice(allocator, col);
            if (std.mem.indexOfScalar(u8, path, '.') == null) {
                try out.appendSlice(allocator, "->>'");
                try out.appendSlice(allocator, path);
                try out.append(allocator, '\'');
            } else {
                try out.appendSlice(allocator, "#>>'{");
                var it = std.mem.splitScalar(u8, path, '.');
                var first = true;
                while (it.next()) |seg| {
                    if (!first) try out.append(allocator, ',');
                    first = false;
                    try out.appendSlice(allocator, seg);
                }
                try out.appendSlice(allocator, "}'");
            }
            if (cast_type) |ct| {
                try out.appendSlice(allocator, " AS ");
                try out.appendSlice(allocator, ct);
                try out.append(allocator, ')');
            }
        },
        .sqlite => {
            try out.appendSlice(allocator, "json_extract(");
            try out.appendSlice(allocator, col);
            try out.appendSlice(allocator, ", '");
            try appendJsonPathDollar(out, allocator, path);
            try out.appendSlice(allocator, "')");
        },
        .mysql => {
            const unquote = op != .is_not_null and switch (val) {
                .int, .float, .bool => false,
                else => true,
            };
            if (unquote) try out.appendSlice(allocator, "JSON_UNQUOTE(");
            try out.appendSlice(allocator, "JSON_EXTRACT(");
            try out.appendSlice(allocator, col);
            try out.appendSlice(allocator, ", '");
            try appendJsonPathDollar(out, allocator, path);
            try out.appendSlice(allocator, "')");
            if (unquote) try out.append(allocator, ')');
        },
    }
}

pub const max_query_filters: usize = 16;

/// Standard paginated response envelope returned by `Query(T).paginate(...)`.
pub fn Page(comptime T: type) type {
    return struct {
        /// Rows on the current page.
        items: []T,
        /// Total number of matching rows across all pages.
        total: i64,
        /// 1-based current page number.
        page: usize,
        /// Requested page size.
        per_page: usize,
        /// Total number of pages (`ceil(total / per_page)`).
        total_pages: usize,
    };
}

/// Keyset pagination response returned by `Query(T).paginateAfter(...)`.
pub fn CursorPage(comptime T: type, comptime Key: type) type {
    return struct {
        /// Rows on the current page.
        items: []T,
        /// Cursor value to pass to the next request, or `null` when no more rows exist.
        next_cursor: ?Key,
    };
}

/// Chainable SQL query builder with optional projection (`OutT` defaults to `BaseT`).
pub fn ProjectedQuery(comptime BaseT: type, comptime OutT: type) type {
    const cols = projection.columnList(OutT);

    return struct {
        const Self = @This();
        pub const Output = OutT;

        db: ?Database = null,
        allocator: std.mem.Allocator,
        order_col: ?[]const u8 = null,
        order_dir: OrderDir = .asc,
        limit_val: ?usize = null,
        offset_val: ?usize = null,
        filter_cols: [max_query_filters][]const u8 = undefined,
        filter_json_paths: [max_query_filters]?[]const u8 = undefined,
        filter_ops: [max_query_filters]FilterOp = undefined,
        filter_values: [max_query_filters]db_iface.Value = undefined,
        filter_count: usize = 0,
        filter_overflow: bool = false,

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
            return ProjectedQuery(BaseT, projection.OmitHidden(BaseT));
        }

        /// Explicitly opts into reading every field, including those declared in `BaseT.hidden`.
        pub fn includeAll() type {
            return ProjectedQuery(BaseT, BaseT);
        }

        /// Exclude explicit columns when a projection differs from `BaseT.hidden`.
        pub fn excludeFields(comptime excluded: []const std.meta.FieldEnum(BaseT)) type {
            if (comptime projection.includesAllHiddenFields(BaseT, OutT)) {
                return ProjectedQuery(BaseT, Omit(BaseT, excluded));
            }
            return ProjectedQuery(BaseT, projection.OmitHiddenAnd(BaseT, excluded));
        }

        /// Select ONLY specific columns in the SQL `SELECT` and returned struct at comptime.
        pub fn select(comptime included: []const std.meta.FieldEnum(BaseT)) type {
            if (comptime !projection.includesAllHiddenFields(BaseT, OutT) and @hasDecl(BaseT, "hidden")) {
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
                next.filter_cols[next.filter_count] = @tagName(col);
                next.filter_json_paths[next.filter_count] = null;
                next.filter_ops[next.filter_count] = op;
                next.filter_values[next.filter_count] = db_iface.Value.from(val);
                next.filter_count += 1;
            } else {
                next.filter_overflow = true;
            }
            return next;
        }

        fn addJsonFilter(self: Self, comptime col: std.meta.FieldEnum(BaseT), path: []const u8, op: FilterOp, val: anytype) Self {
            var next = self;
            if (next.filter_count < max_query_filters) {
                next.filter_cols[next.filter_count] = @tagName(col);
                next.filter_json_paths[next.filter_count] = path;
                next.filter_ops[next.filter_count] = op;
                next.filter_values[next.filter_count] = db_iface.Value.from(val);
                next.filter_count += 1;
            } else {
                next.filter_overflow = true;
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

        /// Filters a JSON/JSONB column by dot-separated key/index path (`"tier"`, `"address.city"`, `"items.0.id"`).
        /// Adapts SQL automatically across PostgreSQL, SQLite, and MySQL.
        pub fn whereJsonEq(self: Self, comptime col: std.meta.FieldEnum(BaseT), path: []const u8, val: anytype) Self {
            return self.addJsonFilter(col, path, .eq, val);
        }

        /// Filters a JSON/JSONB column where the value at `path` does not equal `val`.
        pub fn whereJsonNe(self: Self, comptime col: std.meta.FieldEnum(BaseT), path: []const u8, val: anytype) Self {
            return self.addJsonFilter(col, path, .ne, val);
        }

        /// Filters a JSON/JSONB column where the value at `path` is greater than `val`.
        pub fn whereJsonGt(self: Self, comptime col: std.meta.FieldEnum(BaseT), path: []const u8, val: anytype) Self {
            return self.addJsonFilter(col, path, .gt, val);
        }

        /// Filters a JSON/JSONB column where the value at `path` is greater than or equal to `val`.
        pub fn whereJsonGte(self: Self, comptime col: std.meta.FieldEnum(BaseT), path: []const u8, val: anytype) Self {
            return self.addJsonFilter(col, path, .gte, val);
        }

        /// Filters a JSON/JSONB column where the value at `path` is less than `val`.
        pub fn whereJsonLt(self: Self, comptime col: std.meta.FieldEnum(BaseT), path: []const u8, val: anytype) Self {
            return self.addJsonFilter(col, path, .lt, val);
        }

        /// Filters a JSON/JSONB column where the value at `path` is less than or equal to `val`.
        pub fn whereJsonLte(self: Self, comptime col: std.meta.FieldEnum(BaseT), path: []const u8, val: anytype) Self {
            return self.addJsonFilter(col, path, .lte, val);
        }

        /// Filters a JSON/JSONB column where the string value at `path` matches SQL `LIKE` `pattern`.
        pub fn whereJsonLike(self: Self, comptime col: std.meta.FieldEnum(BaseT), path: []const u8, pattern: []const u8) Self {
            return self.addJsonFilter(col, path, .like, pattern);
        }

        /// Filters rows where the JSON/JSONB column has a non-null value at `path`.
        pub fn whereJsonExists(self: Self, comptime col: std.meta.FieldEnum(BaseT), path: []const u8) Self {
            return self.addJsonFilter(col, path, .is_not_null, null);
        }

        fn appendFilterClauses(self: *const Self, out: *std.ArrayList(u8), dialect: db_iface.Dialect) !void {
            return self.appendFilterClausesWithOffset(out, dialect, 0);
        }

        fn appendFilterClausesWithOffset(self: *const Self, out: *std.ArrayList(u8), dialect: db_iface.Dialect, param_offset: usize) !void {
            var param_idx: usize = param_offset;
            for (0..self.filter_count) |i| {
                if (i > 0) try out.appendSlice(self.allocator, " AND ");
                if (self.filter_json_paths[i]) |jpath| {
                    try appendJsonExtractExpr(out, self.allocator, dialect, self.filter_cols[i], jpath, self.filter_ops[i], self.filter_values[i]);
                } else {
                    try out.appendSlice(self.allocator, self.filter_cols[i]);
                }
                if (self.filter_ops[i] == .is_not_null) {
                    try out.appendSlice(self.allocator, " IS NOT NULL");
                } else {
                    try out.append(self.allocator, ' ');
                    try out.appendSlice(self.allocator, self.filter_ops[i].sql());
                    param_idx += 1;
                    if (dialect == .postgres) {
                        var ph_buf: [20]u8 = undefined;
                        const ph = encoding.formatUintBuf(&ph_buf, @intCast(param_idx));
                        try out.appendSlice(self.allocator, " $");
                        try out.appendSlice(self.allocator, ph);
                    } else {
                        try out.appendSlice(self.allocator, " ?");
                    }
                }
            }
        }

        fn collectFilterParams(self: *const Self, buf: *[max_query_filters]db_iface.Value) []const db_iface.Value {
            var n: usize = 0;
            for (0..self.filter_count) |i| {
                if (self.filter_ops[i] != .is_not_null) {
                    buf[n] = self.filter_values[i];
                    n += 1;
                }
            }
            return buf[0..n];
        }

        fn buildFilteredSelectForDialect(self: *const Self, dialect: db_iface.Dialect) ![]u8 {
            if (self.filter_overflow) return error.TooManyQueryFilters;
            if (self.filter_count == 0) return self.buildSql(null);

            const base = "SELECT " ++ cols ++ " FROM " ++ BaseT.table_name ++ " WHERE ";
            var limit_num_buf: [20]u8 = undefined;
            const limit_digits: []const u8 = if (self.limit_val) |l| encoding.formatUintBuf(&limit_num_buf, @intCast(l)) else "";
            var offset_num_buf: [20]u8 = undefined;
            const offset_digits: []const u8 = if (self.offset_val) |o| encoding.formatUintBuf(&offset_num_buf, @intCast(o)) else "";
            const order_dir_part: []const u8 = if (self.order_dir == .desc) " DESC" else " ASC";

            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(self.allocator);
            try out.ensureTotalCapacity(self.allocator, base.len + self.filter_count * 40 + 64);

            out.appendSliceAssumeCapacity(base);
            try self.appendFilterClauses(&out, dialect);
            if (self.order_col) |col| {
                try out.appendSlice(self.allocator, " ORDER BY ");
                try out.appendSlice(self.allocator, col);
                try out.appendSlice(self.allocator, order_dir_part);
            }
            if (self.limit_val != null) {
                try out.appendSlice(self.allocator, " LIMIT ");
                try out.appendSlice(self.allocator, limit_digits);
            }
            if (self.offset_val != null) {
                try out.appendSlice(self.allocator, " OFFSET ");
                try out.appendSlice(self.allocator, offset_digits);
            }
            return out.toOwnedSlice(self.allocator);
        }

        fn buildFilteredCountForDialect(self: *const Self, dialect: db_iface.Dialect) ![]u8 {
            if (self.filter_overflow) return error.TooManyQueryFilters;
            if (self.filter_count == 0) return self.buildCountSql(null);

            const base = "SELECT COUNT(*) FROM " ++ BaseT.table_name ++ " WHERE ";
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(self.allocator);
            try out.ensureTotalCapacity(self.allocator, base.len + self.filter_count * 40);

            out.appendSliceAssumeCapacity(base);
            try self.appendFilterClauses(&out, dialect);
            return out.toOwnedSlice(self.allocator);
        }

        /// Builds the full SQL for chained `.where*()` filters for the given SQL dialect.
        pub fn buildFilteredSqlForDialect(self: Self, dialect: db_iface.Dialect) ![]u8 {
            return self.buildFilteredSelectForDialect(dialect);
        }

        /// Builds the full PostgreSQL-style `SELECT` SQL for chained `.where*()` filters.
        pub fn buildFilteredSql(self: Self) ![]u8 {
            return self.buildFilteredSelectForDialect(.postgres);
        }

        /// Executes the query using chained `.where*()` filters and returns all matching rows.
        pub fn all(self: Self) ![]OutT {
            return self.hydrateRows(try self.filteredRows());
        }

        fn filteredRows(self: Self) ![]db_iface.Row {
            const db = self.db orelse return error.DatabaseNotConfigured;
            const sql = try self.buildFilteredSelectForDialect(db.dialect);
            defer self.allocator.free(sql);

            var params_buf: [max_query_filters]db_iface.Value = undefined;
            const params = self.collectFilterParams(&params_buf);
            return db.queryAll(self.allocator, sql, params);
        }

        fn hydrateRows(self: Self, rows: []const db_iface.Row) ![]OutT {
            const items = try self.allocator.alloc(OutT, rows.len);
            errdefer self.allocator.free(items);
            for (rows, 0..) |row, i| {
                items[i] = try model_mod.hydrateStruct(OutT, row, self.allocator);
            }
            return items;
        }

        /// Executes the query using chained `.where*()` filters with `LIMIT 1` and returns the first row or `null`.
        pub fn first(self: Self) !?OutT {
            const db = self.db orelse return error.DatabaseNotConfigured;
            const limited = self.limit(1);
            const sql = try limited.buildFilteredSelectForDialect(db.dialect);
            defer self.allocator.free(sql);

            var params_buf: [max_query_filters]db_iface.Value = undefined;
            const params = limited.collectFilterParams(&params_buf);
            const row = (try db.queryOne(self.allocator, sql, params)) orelse return null;
            return try model_mod.hydrateStruct(OutT, row, self.allocator);
        }

        /// Counts rows matching the chained `.where*()` filters.
        pub fn countFiltered(self: Self) !i64 {
            const db = self.db orelse return error.DatabaseNotConfigured;
            const sql = try self.buildFilteredCountForDialect(db.dialect);
            defer self.allocator.free(sql);

            var params_buf: [max_query_filters]db_iface.Value = undefined;
            const params = self.collectFilterParams(&params_buf);
            const row = try db.queryOne(self.allocator, sql, params);
            return if (row) |r| try r.get(i64, 0, self.allocator) else 0;
        }

        /// Builds the `SELECT <cols> FROM <table> [WHERE ...] [ORDER BY ...] [LIMIT ...] [OFFSET ...]`
        /// SQL string in a single exact allocation.
        pub fn buildSql(self: Self, where_sql: ?[]const u8) ![]u8 {
            const base = "SELECT " ++ cols ++ " FROM " ++ BaseT.table_name;
            var limit_num_buf: [20]u8 = undefined;
            const limit_digits: []const u8 = if (self.limit_val) |l| encoding.formatUintBuf(&limit_num_buf, @intCast(l)) else "";
            const limit_prefix_len: usize = if (self.limit_val != null) " LIMIT ".len else 0;

            var offset_num_buf: [20]u8 = undefined;
            const offset_digits: []const u8 = if (self.offset_val) |o| encoding.formatUintBuf(&offset_num_buf, @intCast(o)) else "";
            const offset_prefix_len: usize = if (self.offset_val != null) " OFFSET ".len else 0;

            const order_dir_part: []const u8 = if (self.order_dir == .desc) " DESC" else " ASC";

            var total_len: usize = base.len + limit_prefix_len + limit_digits.len + offset_prefix_len + offset_digits.len;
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
            if (self.limit_val != null) {
                @memcpy(out[pos .. pos + " LIMIT ".len], " LIMIT ");
                pos += " LIMIT ".len;
                @memcpy(out[pos .. pos + limit_digits.len], limit_digits);
                pos += limit_digits.len;
            }
            if (self.offset_val != null) {
                @memcpy(out[pos .. pos + " OFFSET ".len], " OFFSET ");
                pos += " OFFSET ".len;
                @memcpy(out[pos .. pos + offset_digits.len], offset_digits);
                pos += offset_digits.len;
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
            const params = db_iface.tupleToValues(args);
            return self.fetchWithParams(db, where_sql, &params);
        }

        fn fetchWithParams(self: Self, db: Database, where_sql: ?[]const u8, params: []const db_iface.Value) ![]OutT {
            const raw_sql = try self.buildSql(where_sql);
            defer self.allocator.free(raw_sql);

            const formatted = try db_iface.formatSql(self.allocator, db.dialect, raw_sql);
            defer if (formatted.owned) self.allocator.free(formatted.sql);

            const rows = try db.queryAll(self.allocator, formatted.sql, params);
            return self.hydrateRows(rows);
        }

        /// Reads one page using a unique, non-null key included in the projection.
        /// Pass null for the first page and keep the same filters, key and direction
        /// for subsequent pages. This controls the query's ordering and limit.
        pub fn paginateAfter(
            self: Self,
            comptime column: std.meta.FieldEnum(BaseT),
            direction: OrderDir,
            after: ?cursorKey(column),
            per_page: usize,
        ) !CursorPage(OutT, cursorKey(column)) {
            const page_size = if (per_page == 0) 20 else per_page;
            var query = self.orderBy(column, direction).limit(try std.math.add(usize, page_size, 1));
            query.offset_val = null;
            if (after) |key| {
                const value = if (comptime isFieldWrapper(cursorKey(column))) key.value else key;
                if (comptime @typeInfo(@TypeOf(value)) == .int) {
                    if (std.math.cast(i64, value) == null) return error.IntegerOutOfRange;
                }
                query = query.addFilter(column, if (direction == .asc) .gt else .lt, key);
            }
            const rows = try query.filteredRows();
            const items = try self.hydrateRows(rows[0..@min(rows.len, page_size)]);
            return .{
                .items = items,
                .next_cursor = if (rows.len > page_size) @field(items[items.len - 1], @tagName(column)) else null,
            };
        }

        fn cursorKey(comptime column: std.meta.FieldEnum(BaseT)) type {
            const name = @tagName(column);
            if (!@hasField(OutT, name)) @compileError("The cursor column must be selected: " ++ name);
            const Key = @FieldType(OutT, name);
            const ValueType = if (isFieldWrapper(Key)) Key.ValueType else Key;
            if (@typeInfo(ValueType) == .optional) @compileError("The cursor column must be non-null: " ++ name);
            return Key;
        }

        fn isFieldWrapper(comptime T: type) bool {
            return @typeInfo(T) == .@"struct" and (@hasDecl(T, "is_db_field") or @hasDecl(T, "is_validated_field"));
        }

        /// Fetches a 1-indexed page of results using the chained `.where*()` / `.whereJson*()` filters
        /// and `.orderBy()` — no raw SQL required.
        pub fn page(self: Self, page_num: usize, per_page: usize) !Page(OutT) {
            if (self.filter_overflow) return error.TooManyQueryFilters;
            const safe_page = if (page_num == 0) 1 else page_num;
            const safe_per_page = if (per_page == 0) 20 else per_page;

            const total = try self.countFiltered();
            const total_u: usize = if (total > 0) @intCast(total) else 0;
            const total_pages = std.math.divCeil(usize, total_u, safe_per_page) catch unreachable;
            if (total_u == 0) {
                return .{
                    .items = try self.allocator.alloc(OutT, 0),
                    .total = total,
                    .page = safe_page,
                    .per_page = safe_per_page,
                    .total_pages = 0,
                };
            }

            const off = try std.math.mul(usize, safe_page - 1, safe_per_page);
            const items = try self.limit(safe_per_page).offset(off).all();
            return .{
                .items = items,
                .total = total,
                .page = safe_page,
                .per_page = safe_per_page,
                .total_pages = total_pages,
            };
        }

        /// Bulk `UPDATE <table> SET ... [WHERE ...]` using chained `.where*()` / `.whereJson*()` filters.
        /// No raw SQL required; `patch` fields are comptime-checked against `BaseT`.
        pub fn update(self: Self, patch: anytype) !usize {
            if (self.filter_overflow) return error.TooManyQueryFilters;
            const db = self.db orelse return error.DatabaseNotConfigured;
            const PatchT = @TypeOf(patch);
            const p_names = @typeInfo(PatchT).@"struct".field_names;
            if (p_names.len == 0) @compileError("update() patch struct cannot be empty");

            inline for (p_names) |pf_name| {
                if (!@hasField(BaseT, pf_name)) {
                    @compileError("Field '" ++ pf_name ++ "' does not exist on model " ++ @typeName(BaseT));
                }
            }

            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(self.allocator);
            try out.appendSlice(self.allocator, "UPDATE " ++ BaseT.table_name ++ " SET ");
            inline for (p_names, 0..) |pf_name, i| {
                if (i > 0) try out.appendSlice(self.allocator, ", ");
                try out.appendSlice(self.allocator, pf_name);
                if (db.dialect == .postgres) {
                    var ph_buf: [20]u8 = undefined;
                    const ph = encoding.formatUintBuf(&ph_buf, @intCast(i + 1));
                    try out.appendSlice(self.allocator, " = $");
                    try out.appendSlice(self.allocator, ph);
                } else {
                    try out.appendSlice(self.allocator, " = ?");
                }
            }
            if (self.filter_count > 0) {
                try out.appendSlice(self.allocator, " WHERE ");
                try self.appendFilterClausesWithOffset(&out, db.dialect, p_names.len);
            }

            var filter_params_buf: [max_query_filters]db_iface.Value = undefined;
            const filter_params = self.collectFilterParams(&filter_params_buf);
            var all_params: [p_names.len + max_query_filters]db_iface.Value = undefined;
            inline for (p_names, 0..) |pf_name, i| {
                all_params[i] = db_iface.Value.from(@field(patch, pf_name));
            }
            for (filter_params, 0..) |fp, i| {
                all_params[p_names.len + i] = fp;
            }
            return try db.exec(out.items, all_params[0 .. p_names.len + filter_params.len]);
        }

        /// Bulk `DELETE FROM <table> [WHERE ...]` using chained `.where*()` / `.whereJson*()` filters.
        /// No raw SQL required; returns the number of deleted rows.
        pub fn delete(self: Self) !usize {
            if (self.filter_overflow) return error.TooManyQueryFilters;
            const db = self.db orelse return error.DatabaseNotConfigured;

            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(self.allocator);
            try out.appendSlice(self.allocator, "DELETE FROM " ++ BaseT.table_name);
            if (self.filter_count > 0) {
                try out.appendSlice(self.allocator, " WHERE ");
                try self.appendFilterClauses(&out, db.dialect);
            }

            var filter_params_buf: [max_query_filters]db_iface.Value = undefined;
            const filter_params = self.collectFilterParams(&filter_params_buf);
            return try db.exec(out.items, filter_params);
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

            const total_u: usize = if (total > 0) @intCast(total) else 0;
            const total_pages = std.math.divCeil(usize, total_u, safe_per_page) catch unreachable;
            if (total_u == 0) {
                return .{
                    .items = try self.allocator.alloc(OutT, 0),
                    .total = total,
                    .page = safe_page,
                    .per_page = safe_per_page,
                    .total_pages = 0,
                };
            }

            const off = try std.math.mul(usize, safe_page - 1, safe_per_page);
            const paged = self.limit(safe_per_page).offset(off);
            const items = try paged.fetchWithParams(db, where_sql, &params);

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
            const p_names = @typeInfo(PatchT).@"struct".field_names;
            if (p_names.len == 0) @compileError("updateWhere() patch struct cannot be empty");

            const set_clause = comptime blk: {
                @setEvalBranchQuota(500_000);
                var s: []const u8 = "";
                for (p_names, 0..) |pf_name, i| {
                    if (!@hasField(BaseT, pf_name)) {
                        @compileError("Field '" ++ pf_name ++ "' does not exist on model " ++ @typeName(BaseT));
                    }
                    if (i > 0) s = s ++ ", ";
                    s = s ++ pf_name ++ " = " ++ std.fmt.comptimePrint("${d}", .{i + 1});
                }
                break :blk s;
            };

            // On SQLite/MySQL (`?`), placeholders are positional so shifting `$N` is unnecessary.
            const raw_sql = if (db.dialect == .postgres) blk: {
                const shifted_where = try shiftPlaceholders(self.allocator, where_sql, p_names.len);
                defer self.allocator.free(shifted_where);
                break :blk try std.fmt.allocPrint(self.allocator, "UPDATE " ++ BaseT.table_name ++ " SET " ++ set_clause ++ " WHERE {s}", .{shifted_where});
            } else try std.fmt.allocPrint(self.allocator, "UPDATE " ++ BaseT.table_name ++ " SET " ++ set_clause ++ " WHERE {s}", .{where_sql});
            defer self.allocator.free(raw_sql);

            const formatted = try db_iface.formatSql(self.allocator, db.dialect, raw_sql);
            defer if (formatted.owned) self.allocator.free(formatted.sql);

            const w_params = db_iface.tupleToValues(where_args);
            var all_params: [p_names.len + w_params.len]db_iface.Value = undefined;
            inline for (p_names, 0..) |pf_name, i| {
                all_params[i] = db_iface.Value.from(@field(patch, pf_name));
            }
            for (w_params, 0..) |wp, i| {
                all_params[p_names.len + i] = wp;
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
                var num_buf: [20]u8 = undefined;
                const num_str = encoding.formatUintBuf(&num_buf, @intCast(n + offset));
                try out.append(allocator, '$');
                try out.appendSlice(allocator, num_str);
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

/// Chainable, comptime-checked SQL query builder for model `T` (omitting `T.hidden` columns by default).
///
/// Supports `.whereEq`, `.whereGte`, `.whereLike`, `.orderBy`, `.limit`, `.offset`,
/// `.fetch`, `.paginate`, `.count`, `.updateWhere`, `.deleteWhere`, and column projections (`.select` / `.excludeFields`).
///
/// Example:
/// ```zig
/// const page = try korent.Query(Post).fromDatabase(ctx.db)
///     .whereEq(.published, true)
///     .orderBy(.created_at, .desc)
///     .paginate(1, 20);
/// ```
pub fn Query(comptime T: type) type {
    @setEvalBranchQuota(500_000);
    return ProjectedQuery(T, projection.OmitHidden(T));
}

/// Runs `func(tx, ctx)` inside a database transaction, committing on success and rolling back on any error.
///
/// Example:
/// ```zig
/// try korent.transaction(db, .{ .user_id = id }, struct {
///     fn run(tx: korent.Db, state: anytype) !void {
///         _ = try korent.Model(User).deleteById(tx, state.user_id);
///     }
/// }.run);
/// ```
pub fn transaction(db: Database, ctx: anytype, comptime func: anytype) !void {
    const tx = try db.begin();
    defer tx.release();
    errdefer tx.rollback() catch {};

    try func(tx, ctx);
    try tx.commit();
}

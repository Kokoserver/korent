//! Database-agnostic runtime driver interface (`Database`), typed `Value` / `Row`
//! abstractions, and SQL `Dialect` helpers (PostgreSQL, SQLite, MySQL, or mock drivers).
//!
//! Zig 0.17.0 learning references:
//! - Type-erased vtables via `*anyopaque` + function pointers:
//!   https://ziglang.org/documentation/0.17.0/#Pointers
//! - Tagged unions (`Value`): https://ziglang.org/documentation/0.17.0/#Tagged-union
//! - Compile-time SQL rewriting (`comptime`): https://ziglang.org/documentation/0.17.0/#comptime
//!
//! Assumptions & invariants:
//! - **Arena lifetime for query results**: `Row` and `[]Row` returned by `queryOne` / `queryAll`
//!   have no `deinit()` method; callers are expected to pass a request-scoped arena (`req.arena`
//!   via `RequestDatabase`) or an explicit `ArenaAllocator`.
//! - **Placeholder rewriting**: `sqlForDialect` and `formatSql` assume PostgreSQL `$1, $2, ...`
//!   placeholders appear once each in ascending positional order when targeting SQLite/MySQL (`?`),
//!   and only track standard single-quoted `'...'` SQL string literals.
//! - **Integer range**: `Value.from` maps signed/unsigned Zig ints to `i64`; values exceeding
//!   `std.math.maxInt(i64)` will trap in safe modes.

const std = @import("std");
const Uuid = @import("../types/uuid.zig").Uuid;

/// Target SQL dialect used by `Model(T)`, `Query(T)`, `Schema`, and `migrate`.
pub const Dialect = enum {
    postgres,
    sqlite,
    mysql,
};

/// Resolves a raw or request-scoped database handle.
pub fn resolveDatabase(source: anytype) !Database {
    const T = @TypeOf(source);
    if (T == Database) return source;
    if (T == RequestDatabase) return source.database;

    if (@typeInfo(T) == .optional) {
        const Child = @typeInfo(T).optional.child;
        if (Child == Database) return source orelse error.DatabaseNotConfigured;
        if (Child == RequestDatabase) return (source orelse return error.DatabaseNotConfigured).database;
    }
    @compileError("Expected a Database or request-scoped Database, got " ++ @typeName(T));
}

/// Resolves a request-scoped database and its request-lifetime allocator.
pub fn resolveRequestDatabase(source: anytype) !RequestDatabase {
    const T = @TypeOf(source);
    if (T == RequestDatabase) return source;
    if (@typeInfo(T) == .optional) {
        if (@typeInfo(T).optional.child == RequestDatabase) {
            return source orelse error.DatabaseNotConfigured;
        }
    }
    @compileError("Expected a request-scoped Database, got " ++ @typeName(T));
}

/// Driver-neutral parameter and column value representation.
pub const Value = union(enum) {
    null,
    bool: bool,
    int: i64,
    float: f64,
    text: []const u8,
    blob: []const u8,
    uuid: [16]u8,

    /// Converts any Zig scalar, optional, `Uuid`, or Korent model/validation field into a `Value`.
    pub fn from(val: anytype) Value {
        const T = @TypeOf(val);
        if (T == Value) return val;
        if (@typeInfo(T) == .optional) {
            return if (val) |inner| from(inner) else .null;
        }
        if (T == @TypeOf(null)) return .null;
        if (T == Uuid) return .{ .uuid = val.bytes };
        if (@typeInfo(T) == .@"struct" and (@hasDecl(T, "is_db_field") or @hasDecl(T, "is_validated_field"))) {
            return from(val.value);
        }
        if (T == bool) return .{ .bool = val };
        if (T == []const u8 or T == []u8) return .{ .text = val };
        switch (@typeInfo(T)) {
            .int, .comptime_int => return .{ .int = @intCast(val) },
            .float, .comptime_float => return .{ .float = @floatCast(val) },
            .pointer => |p| {
                if (p.size == .one and @typeInfo(p.child) == .array and @typeInfo(p.child).array.child == u8) {
                    return .{ .text = val[0..] };
                }
            },
            else => {},
        }
        @compileError("Unsupported database parameter type: " ++ @typeName(T));
    }
};

/// Converts a Zig tuple of query arguments (e.g. `.{ id, true }`) into a stack-allocated `[N]Value`.
pub fn tupleToValues(args: anytype) [@typeInfo(@TypeOf(args)).@"struct".field_names.len]Value {
    const field_names = @typeInfo(@TypeOf(args)).@"struct".field_names;
    var out: [field_names.len]Value = undefined;
    inline for (field_names, 0..) |name, i| {
        out[i] = Value.from(@field(args, name));
    }
    return out;
}

/// A single driver-neutral result row returned by `Database.queryOne` or `Database.queryAll`.
pub const Row = struct {
    values: []const Value,

    /// Decodes column `col_idx` into `T` (supports optionals, `Uuid`, arbitrary ints like `u6`, and Korent fields).
    pub fn get(self: Row, comptime T: type, col_idx: usize, allocator: std.mem.Allocator) !T {
        if (col_idx >= self.values.len) return error.ColumnIndexOutOfBounds;
        const val = self.values[col_idx];
        return decodeValue(T, val, allocator);
    }
};

fn decodeValue(comptime T: type, val: Value, allocator: std.mem.Allocator) !T {
    if (@typeInfo(T) == .optional) {
        if (val == .null) return null;
        return try decodeValue(@typeInfo(T).optional.child, val, allocator);
    }
    if (val == .null) return error.UnexpectedNull;

    if (T == Uuid) {
        return switch (val) {
            .uuid => |b| .{ .bytes = b },
            .blob => |b| if (b.len == 16) .{ .bytes = b[0..16].* } else error.InvalidUuid,
            .text => |s| try Uuid.parse(s),
            else => error.TypeMismatch,
        };
    }
    if (@typeInfo(T) == .@"struct" and (@hasDecl(T, "is_db_field") or @hasDecl(T, "is_validated_field"))) {
        return .{ .value = try decodeValue(T.ValueType, val, allocator) };
    }
    if (T == []const u8) {
        return switch (val) {
            .text => |s| try allocator.dupe(u8, s),
            .blob => |b| try allocator.dupe(u8, b),
            .int => |n| try std.fmt.allocPrint(allocator, "{d}", .{n}),
            .float => |f| try std.fmt.allocPrint(allocator, "{d}", .{f}),
            else => error.TypeMismatch,
        };
    }
    if (T == bool) {
        return switch (val) {
            .bool => |b| b,
            .int => |n| n != 0,
            else => error.TypeMismatch,
        };
    }
    switch (@typeInfo(T)) {
        .int => {
            return switch (val) {
                .int => |n| std.math.cast(T, n) orelse error.IntegerOutOfRange,
                else => error.TypeMismatch,
            };
        },
        .float => {
            return switch (val) {
                .float => |f| @floatCast(f),
                .int => |n| @floatFromInt(n),
                else => error.TypeMismatch,
            };
        },
        else => @compileError("Unsupported column decode type: " ++ @typeName(T)),
    }
}

/// Runtime vtable database interface implemented by `PgDriver` and any custom SQLite/MySQL/mock driver.
pub const Database = struct {
    ptr: *anyopaque,
    vtable: *const VTable,
    dialect: Dialect = .postgres,

    pub fn forRequest(self: Database, allocator: std.mem.Allocator) RequestDatabase {
        return .{ .database = self, .allocator = allocator };
    }

    pub const Acquired = struct {
        db: Database,
        owned: bool,

        pub fn release(self: Acquired) void {
            if (self.owned) self.db.release();
        }
    };

    pub const VTable = struct {
        exec: *const fn (ptr: *anyopaque, sql: []const u8, params: []const Value) anyerror!usize,
        queryOne: *const fn (ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror!?Row,
        queryAll: *const fn (ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror![]Row,
        begin: *const fn (ptr: *anyopaque) anyerror!Database,
        commit: *const fn (ptr: *anyopaque) anyerror!void,
        rollback: *const fn (ptr: *anyopaque) anyerror!void,
        release: *const fn (ptr: *anyopaque) void,
        deinit: *const fn (ptr: *anyopaque) void,
        /// Optional hook to pin a single pooled connection for session-scoped operations
        /// (such as PostgreSQL `pg_advisory_lock`). When null, `acquire()` borrows `self`.
        acquire: ?*const fn (ptr: *anyopaque) anyerror!Database = null,
    };

    /// Pins a dedicated session connection when backed by a pool (call `defer session.release()`).
    pub fn acquire(self: Database) !Acquired {
        if (self.vtable.acquire) |acq| {
            return .{ .db = try acq(self.ptr), .owned = true };
        }
        return .{ .db = self, .owned = false };
    }

    /// Executes a statement and returns the number of affected rows.
    pub fn exec(self: Database, sql: []const u8, params: []const Value) !usize {
        return self.vtable.exec(self.ptr, sql, params);
    }

    /// Executes a query and returns the first row (if any), allocated in `allocator`.
    pub fn queryOne(self: Database, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) !?Row {
        return self.vtable.queryOne(self.ptr, allocator, sql, params);
    }

    /// Executes a query and returns all rows, allocated in `allocator`.
    pub fn queryAll(self: Database, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) ![]Row {
        return self.vtable.queryAll(self.ptr, allocator, sql, params);
    }

    /// Starts a transaction and returns a transaction-scoped `Database` handle.
    pub fn begin(self: Database) !Database {
        return self.vtable.begin(self.ptr);
    }

    /// Commits a transaction started via `begin()`.
    pub fn commit(self: Database) !void {
        return self.vtable.commit(self.ptr);
    }

    /// Rolls back a transaction started via `begin()`.
    pub fn rollback(self: Database) !void {
        return self.vtable.rollback(self.ptr);
    }

    /// Releases a transaction-scoped connection back to its pool (no-op on pool handles).
    pub fn release(self: Database) void {
        self.vtable.release(self.ptr);
    }

    /// Closes the underlying connection pool or driver.
    pub fn deinit(self: Database) void {
        self.vtable.deinit(self.ptr);
    }

    /// Liveness check (`SELECT 1`).
    pub fn ping(self: Database, allocator: std.mem.Allocator) bool {
        _ = self.queryOne(allocator, "SELECT 1", &.{}) catch return false;
        return true;
    }
};

/// A database handle bound to one request's allocator and lifetime.
pub const RequestDatabase = struct {
    database: Database,
    allocator: std.mem.Allocator,
};

/// Comptime placeholder converter: returns `pg_sql` for PostgreSQL or `?`-style SQL for SQLite/MySQL with zero allocations.
/// Uses an O(N) comptime byte buffer instead of O(N^2) string concatenation.
pub fn sqlForDialect(comptime pg_sql: []const u8, dialect: Dialect) []const u8 {
    return switch (dialect) {
        .postgres => pg_sql,
        .sqlite, .mysql => comptime blk: {
            var buf: [pg_sql.len]u8 = undefined;
            var out_len: usize = 0;
            var in_quote = false;
            var i: usize = 0;
            while (i < pg_sql.len) {
                const c = pg_sql[i];
                if (c == '\'') {
                    in_quote = !in_quote;
                    buf[out_len] = c;
                    out_len += 1;
                    i += 1;
                    continue;
                }
                if (!in_quote and c == '$' and i + 1 < pg_sql.len and std.ascii.isDigit(pg_sql[i + 1])) {
                    buf[out_len] = '?';
                    out_len += 1;
                    i += 1;
                    while (i < pg_sql.len and std.ascii.isDigit(pg_sql[i])) : (i += 1) {}
                    continue;
                }
                buf[out_len] = c;
                out_len += 1;
                i += 1;
            }
            const final = buf[0..out_len].*;
            break :blk &final;
        },
    };
}

/// Rewrites PostgreSQL `$1, $2, ...` placeholders to `?` for SQLite/MySQL dialects.
/// Fast-paths when `dialect == .postgres` or when no `'$'` byte appears in `sql` (0 allocations),
/// and copies non-placeholder spans in bulk via `appendSlice`.
pub fn formatSql(allocator: std.mem.Allocator, dialect: Dialect, sql: []const u8) !struct { sql: []const u8, owned: bool } {
    if (dialect == .postgres or std.mem.indexOfScalar(u8, sql, '$') == null) {
        return .{ .sql = sql, .owned = false };
    }

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, sql.len);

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
            if (i > chunk_start) {
                out.appendSliceAssumeCapacity(sql[chunk_start..i]);
            }
            out.appendAssumeCapacity('?');
            i += 1;
            while (i < sql.len and std.ascii.isDigit(sql[i])) : (i += 1) {}
            chunk_start = i;
            continue;
        }
        i += 1;
    }
    if (chunk_start < sql.len) {
        out.appendSliceAssumeCapacity(sql[chunk_start..]);
    }
    return .{ .sql = try out.toOwnedSlice(allocator), .owned = true };
}

//! PostgreSQL driver (`PgDriver`) implementing the database-agnostic `Database` interface
//! on top of `pg.zig`.

const std = @import("std");
const pg = @import("pg");
const DatabaseConfig = @import("../core/config.zig").DatabaseConfig;
const db_iface = @import("database.zig");

pub const Database = db_iface.Database;
pub const Dialect = db_iface.Dialect;
pub const Value = db_iface.Value;
pub const Row = db_iface.Row;
pub const Pool = pg.Pool;

/// Connects a PostgreSQL pool and returns it as a `Database` interface handle.
pub fn connect(io: std.Io, allocator: std.mem.Allocator, cfg: DatabaseConfig) !Database {
    const pool = try connectPool(io, allocator, cfg);
    return fromPool(pool);
}

/// Connects a raw `pg.Pool` (use `fromPool(pool)` to wrap it as a `Database`).
pub fn connectPool(io: std.Io, allocator: std.mem.Allocator, cfg: DatabaseConfig) !*pg.Pool {
    return pg.Pool.init(io, allocator, .{
        .size = cfg.pool_size,
        .connect = .{
            .port = cfg.port,
            .host = cfg.host,
        },
        .auth = .{
            .username = cfg.username,
            .password = cfg.password,
            .database = cfg.database,
            .timeout = 10_000,
        },
    });
}

/// Wraps an existing `*pg.Pool` into the unified `Database` interface.
pub fn fromPool(pool: *pg.Pool) Database {
    return .{
        .ptr = @ptrCast(pool),
        .vtable = &pool_vtable,
        .dialect = .postgres,
    };
}

/// Wraps a `*pg.Conn` into a transaction-scoped `Database` interface.
pub fn fromConn(conn: *pg.Conn) Database {
    return .{
        .ptr = @ptrCast(conn),
        .vtable = &tx_vtable,
        .dialect = .postgres,
    };
}

// ============================================================================
// Pool VTable (acquires & releases a connection per statement)
// ============================================================================

const pool_vtable = Database.VTable{
    .exec = poolExec,
    .queryOne = poolQueryOne,
    .queryAll = poolQueryAll,
    .begin = poolBegin,
    .commit = noopCommit,
    .rollback = noopRollback,
    .release = noopVoid,
    .deinit = poolDeinit,
    .acquire = poolAcquire,
};

fn poolExec(ptr: *anyopaque, sql: []const u8, params: []const Value) anyerror!usize {
    const pool: *pg.Pool = @ptrCast(@alignCast(ptr));
    const conn = try pool.acquire();
    defer conn.release();
    return connExecImpl(conn, sql, params);
}

fn poolQueryOne(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror!?Row {
    const pool: *pg.Pool = @ptrCast(@alignCast(ptr));
    const conn = try pool.acquire();
    defer conn.release();
    return connQueryOneImpl(conn, allocator, sql, params);
}

fn poolQueryAll(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror![]Row {
    const pool: *pg.Pool = @ptrCast(@alignCast(ptr));
    const conn = try pool.acquire();
    defer conn.release();
    return connQueryAllImpl(conn, allocator, sql, params);
}

fn poolBegin(ptr: *anyopaque) anyerror!Database {
    const pool: *pg.Pool = @ptrCast(@alignCast(ptr));
    const conn = try pool.acquire();
    errdefer conn.release();
    try conn.begin();
    return fromConn(conn);
}

fn poolAcquire(ptr: *anyopaque) anyerror!Database {
    const pool: *pg.Pool = @ptrCast(@alignCast(ptr));
    const conn = try pool.acquire();
    return .{
        .ptr = @ptrCast(conn),
        .vtable = &pinned_conn_vtable,
        .dialect = .postgres,
    };
}

fn poolDeinit(ptr: *anyopaque) void {
    const pool: *pg.Pool = @ptrCast(@alignCast(ptr));
    pool.deinit();
}

fn noopCommit(_: *anyopaque) anyerror!void {}
fn noopRollback(_: *anyopaque) anyerror!void {}
fn noopVoid(_: *anyopaque) void {}

// ============================================================================
// Transaction / Connection VTable (operates on a single acquired *pg.Conn)
// ============================================================================

const tx_vtable = Database.VTable{
    .exec = txExec,
    .queryOne = txQueryOne,
    .queryAll = txQueryAll,
    .begin = txBegin,
    .commit = txCommit,
    .rollback = txRollback,
    .release = txRelease,
    .deinit = txRelease,
};

/// Pinned session connection: `begin()` starts a transaction on this same `*pg.Conn`
/// whose `release()` is a no-op so the pinned session stays alive until `session.release()`.
const pinned_conn_vtable = Database.VTable{
    .exec = txExec,
    .queryOne = txQueryOne,
    .queryAll = txQueryAll,
    .begin = pinnedBegin,
    .commit = txCommit,
    .rollback = txRollback,
    .release = txRelease,
    .deinit = txRelease,
};

const borrowed_tx_vtable = Database.VTable{
    .exec = txExec,
    .queryOne = txQueryOne,
    .queryAll = txQueryAll,
    .begin = pinnedBegin,
    .commit = txCommit,
    .rollback = txRollback,
    .release = noopVoid,
    .deinit = noopVoid,
};

fn pinnedBegin(ptr: *anyopaque) anyerror!Database {
    const conn: *pg.Conn = @ptrCast(@alignCast(ptr));
    try conn.begin();
    return .{
        .ptr = @ptrCast(conn),
        .vtable = &borrowed_tx_vtable,
        .dialect = .postgres,
    };
}

fn txExec(ptr: *anyopaque, sql: []const u8, params: []const Value) anyerror!usize {
    const conn: *pg.Conn = @ptrCast(@alignCast(ptr));
    return connExecImpl(conn, sql, params);
}

fn txQueryOne(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror!?Row {
    const conn: *pg.Conn = @ptrCast(@alignCast(ptr));
    return connQueryOneImpl(conn, allocator, sql, params);
}

fn txQueryAll(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror![]Row {
    const conn: *pg.Conn = @ptrCast(@alignCast(ptr));
    return connQueryAllImpl(conn, allocator, sql, params);
}

fn txBegin(ptr: *anyopaque) anyerror!Database {
    const conn: *pg.Conn = @ptrCast(@alignCast(ptr));
    try conn.begin();
    return fromConn(conn);
}

fn txCommit(ptr: *anyopaque) anyerror!void {
    const conn: *pg.Conn = @ptrCast(@alignCast(ptr));
    try conn.commit();
}

fn txRollback(ptr: *anyopaque) anyerror!void {
    const conn: *pg.Conn = @ptrCast(@alignCast(ptr));
    try conn.rollback();
}

fn txRelease(ptr: *anyopaque) void {
    const conn: *pg.Conn = @ptrCast(@alignCast(ptr));
    conn.release();
}

// ============================================================================
// Shared pg.Conn Execution & Row Materialization Helpers
// ============================================================================

fn bindParam(stmt: *pg.Stmt, val: Value) !void {
    const oid = stmt.param_oids[stmt.param_index];
    switch (val) {
        .null => try stmt.bind(@as(?[]const u8, null)),
        .bool => |b| try stmt.bind(b),
        .int => |n| switch (oid) {
            21 => try stmt.bind(@as(i16, @intCast(n))), // INT2 / SMALLINT
            23 => try stmt.bind(@as(i32, @intCast(n))), // INT4 / INTEGER
            else => try stmt.bind(n), // INT8 / BIGINT / TIMESTAMP
        },
        .float => |f| switch (oid) {
            700 => try stmt.bind(@as(f32, @floatCast(f))), // FLOAT4
            else => try stmt.bind(f), // FLOAT8
        },
        .text => |s| try stmt.bind(s),
        .blob => |b| try stmt.bind(b),
        .uuid => |u| try stmt.bind(&u),
    }
}

fn connExecImpl(conn: *pg.Conn, sql: []const u8, params: []const Value) !usize {
    if (params.len == 0) {
        const affected = (try conn.exec(sql, .{})) orelse 0;
        return if (affected > 0) @intCast(affected) else 0;
    }

    var stmt = try conn.prepareOpts(sql, .{});
    errdefer stmt.deinit();
    for (params) |p| try bindParam(&stmt, p);

    const result = try stmt.execute();
    result.deinit();

    var affected: usize = 0;
    while (true) {
        const msg = conn.read() catch |err| {
            if (err == error.PG) try conn.recoverFromError();
            return err;
        };
        switch (msg.type) {
            'C' => affected = parseCommandCompleteCount(msg.data),
            'Z' => return affected,
            'T' => affected = 0,
            'D' => affected += 1,
            else => return conn.unexpectedDBMessage(),
        }
    }
}

fn parseCommandCompleteCount(data: []const u8) usize {
    const trimmed = std.mem.trimEnd(u8, data, "\x00 \r\n");
    const sp = std.mem.lastIndexOfScalar(u8, trimmed, ' ') orelse return 0;
    return std.fmt.parseInt(usize, trimmed[sp + 1 ..], 10) catch 0;
}

fn connQueryOneImpl(conn: *pg.Conn, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) !?Row {
    var stmt = try conn.prepareOpts(sql, .{ .allocator = allocator });
    errdefer stmt.deinit();
    for (params) |p| try bindParam(&stmt, p);

    var result = try stmt.execute();
    defer result.deinit();

    const maybe_row = try result.next();
    if (maybe_row) |pg_row| {
        const materialized = try materializeRow(pg_row, allocator);
        try result.drain();
        return materialized;
    }
    return null;
}

fn connQueryAllImpl(conn: *pg.Conn, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) ![]Row {
    var stmt = try conn.prepareOpts(sql, .{ .allocator = allocator });
    errdefer stmt.deinit();
    for (params) |p| try bindParam(&stmt, p);

    var result = try stmt.execute();
    defer result.deinit();

    var rows: std.ArrayList(Row) = .empty;
    while (try result.next()) |pg_row| {
        try rows.append(allocator, try materializeRow(pg_row, allocator));
    }
    return rows.toOwnedSlice(allocator);
}

fn materializeRow(pg_row: pg.Row, allocator: std.mem.Allocator) !Row {
    const n = pg_row.values.len;
    const vals = try allocator.alloc(Value, n);
    for (0..n) |i| {
        if (pg_row.values[i].is_null) {
            vals[i] = .null;
            continue;
        }
        const oid = pg_row.oids[i];
        vals[i] = switch (oid) {
            16 => .{ .bool = try pg_row.get(bool, i) }, // BOOL
            21 => .{ .int = try pg_row.get(i16, i) }, // INT2
            23 => .{ .int = try pg_row.get(i32, i) }, // INT4
            20, 1114, 1184 => .{ .int = try pg_row.get(i64, i) }, // INT8 / TIMESTAMP / TIMESTAMPTZ
            700 => .{ .float = try pg_row.get(f32, i) }, // FLOAT4
            701 => .{ .float = try pg_row.get(f64, i) }, // FLOAT8
            2950 => blk: { // UUID
                const raw = try pg_row.get([]const u8, i);
                if (raw.len != 16) return error.InvalidUuid;
                break :blk .{ .uuid = raw[0..16].* };
            },
            17 => .{ .blob = try allocator.dupe(u8, try pg_row.get([]const u8, i)) }, // BYTEA
            else => .{ .text = try allocator.dupe(u8, try pg_row.get([]const u8, i)) }, // TEXT / VARCHAR / etc.
        };
    }
    return .{ .values = vals };
}

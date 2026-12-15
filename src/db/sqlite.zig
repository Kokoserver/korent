//! Built-in SQLite3 driver (`SqliteDriver`) implementing Korent's unified `Database` interface.
//!
//! Compiles the official SQLite3 C amalgamation directly via Zig's build system (no external
//! C toolchain or `@cImport` required) and links cleanly across Windows, Linux musl, and macOS.
//!
//! Assumptions & invariants:
//! - Serializes all statements on `self.mutex` so a single `*SqliteDriver` can be safely shared
//!   across HTTP worker threads. Transactions acquire `self.mutex` on `begin()` and release it
//!   on `commit()` / `rollback()` / `release()`.
//! - Enables `PRAGMA foreign_keys = ON` and sets a 5-second `busy_timeout`; enables WAL mode
//!   for on-disk databases (skipped for `:memory:`).
//! - Uses `SQLITE_TRANSIENT` when binding text/blob/UUID parameters so stack slices are copied
//!   synchronously by SQLite.

const std = @import("std");
const db_iface = @import("database.zig");

pub const Database = db_iface.Database;
pub const Dialect = db_iface.Dialect;
pub const Value = db_iface.Value;
pub const Row = db_iface.Row;

const sqlite3 = opaque {};
const sqlite3_stmt = opaque {};

const SQLITE_OK: c_int = 0;
const SQLITE_ROW: c_int = 100;
const SQLITE_DONE: c_int = 101;

const SQLITE_INTEGER: c_int = 1;
const SQLITE_FLOAT: c_int = 2;
const SQLITE_TEXT: c_int = 3;
const SQLITE_BLOB: c_int = 4;
const SQLITE_NULL: c_int = 5;

const SQLITE_OPEN_READWRITE: c_int = 0x00000002;
const SQLITE_OPEN_CREATE: c_int = 0x00000004;
const SQLITE_OPEN_FULLMUTEX: c_int = 0x00010000;

const SQLITE_TRANSIENT: ?*const fn (?*anyopaque) callconv(.c) void = @ptrFromInt(std.math.maxInt(usize));

extern "c" fn sqlite3_open_v2(filename: [*:0]const u8, ppDb: *?*sqlite3, flags: c_int, zVfs: ?[*:0]const u8) c_int;
extern "c" fn sqlite3_close_v2(db: *sqlite3) c_int;
extern "c" fn sqlite3_busy_timeout(db: *sqlite3, ms: c_int) c_int;
extern "c" fn sqlite3_exec(db: *sqlite3, sql: [*:0]const u8, callback: ?*const anyopaque, arg: ?*anyopaque, errmsg: ?*?[*:0]u8) c_int;
extern "c" fn sqlite3_free(ptr: ?*anyopaque) void;
extern "c" fn sqlite3_prepare_v2(db: *sqlite3, zSql: [*]const u8, nByte: c_int, ppStmt: *?*sqlite3_stmt, pzTail: ?*?[*]const u8) c_int;
extern "c" fn sqlite3_step(stmt: *sqlite3_stmt) c_int;
extern "c" fn sqlite3_finalize(stmt: *sqlite3_stmt) c_int;
extern "c" fn sqlite3_changes(db: *sqlite3) c_int;
extern "c" fn sqlite3_column_count(stmt: *sqlite3_stmt) c_int;
extern "c" fn sqlite3_column_type(stmt: *sqlite3_stmt, iCol: c_int) c_int;
extern "c" fn sqlite3_column_int64(stmt: *sqlite3_stmt, iCol: c_int) i64;
extern "c" fn sqlite3_column_double(stmt: *sqlite3_stmt, iCol: c_int) f64;
extern "c" fn sqlite3_column_text(stmt: *sqlite3_stmt, iCol: c_int) ?[*]const u8;
extern "c" fn sqlite3_column_blob(stmt: *sqlite3_stmt, iCol: c_int) ?[*]const u8;
extern "c" fn sqlite3_column_bytes(stmt: *sqlite3_stmt, iCol: c_int) c_int;
extern "c" fn sqlite3_bind_null(stmt: *sqlite3_stmt, idx: c_int) c_int;
extern "c" fn sqlite3_bind_int64(stmt: *sqlite3_stmt, idx: c_int, val: i64) c_int;
extern "c" fn sqlite3_bind_double(stmt: *sqlite3_stmt, idx: c_int, val: f64) c_int;
extern "c" fn sqlite3_bind_text(stmt: *sqlite3_stmt, idx: c_int, val: [*]const u8, nBytes: c_int, destructor: ?*const fn (?*anyopaque) callconv(.c) void) c_int;
extern "c" fn sqlite3_bind_blob(stmt: *sqlite3_stmt, idx: c_int, val: [*]const u8, nBytes: c_int, destructor: ?*const fn (?*anyopaque) callconv(.c) void) c_int;

pub const Error = error{
    SqliteOpenFailed,
    SqlitePrepareFailed,
    SqliteBindFailed,
    SqliteStepFailed,
    SqliteExecFailed,
};

/// Thread-safe SQLite3 database driver implementing `korent.Db` (`Dialect.sqlite`).
pub const SqliteDriver = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    handle: *sqlite3,
    mutex: std.Io.Mutex = .init,
    in_tx: bool = false,

    /// Opens a SQLite database at `path` (pass `":memory:"` for an ephemeral in-memory database).
    pub fn open(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !*SqliteDriver {
        const path_z = try allocator.allocSentinel(u8, path.len, 0);
        defer allocator.free(path_z);
        @memcpy(path_z, path);

        var raw_handle: ?*sqlite3 = null;
        const rc = sqlite3_open_v2(
            path_z.ptr,
            &raw_handle,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
            null,
        );
        if (rc != SQLITE_OK or raw_handle == null) {
            if (raw_handle) |h| _ = sqlite3_close_v2(h);
            return error.SqliteOpenFailed;
        }
        const handle = raw_handle.?;
        errdefer _ = sqlite3_close_v2(handle);

        _ = sqlite3_busy_timeout(handle, 5000);
        try execSimple(handle, "PRAGMA foreign_keys = ON;");
        if (!std.mem.eql(u8, path, ":memory:")) {
            _ = execSimple(handle, "PRAGMA journal_mode = WAL;") catch {};
        }

        const self = try allocator.create(SqliteDriver);
        self.* = .{
            .io = io,
            .allocator = allocator,
            .handle = handle,
        };
        return self;
    }

    /// Returns a `korent.Db` handle backed by this `SqliteDriver` (`.dialect = .sqlite`).
    pub fn database(self: *SqliteDriver) Database {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &driver_vtable,
            .dialect = .sqlite,
        };
    }

    /// Closes the SQLite handle and frees this `SqliteDriver`.
    pub fn deinit(self: *SqliteDriver) void {
        _ = sqlite3_close_v2(self.handle);
        self.allocator.destroy(self);
    }

    fn execSimple(handle: *sqlite3, sql: [*:0]const u8) !void {
        var errmsg: ?[*:0]u8 = null;
        const rc = sqlite3_exec(handle, sql, null, null, &errmsg);
        if (errmsg) |msg| sqlite3_free(msg);
        if (rc != SQLITE_OK) return error.SqliteExecFailed;
    }

    fn bindParams(stmt: *sqlite3_stmt, params: []const Value) !void {
        for (params, 0..) |val, i| {
            const idx: c_int = @intCast(i + 1);
            const rc = switch (val) {
                .null => sqlite3_bind_null(stmt, idx),
                .bool => |b| sqlite3_bind_int64(stmt, idx, if (b) 1 else 0),
                .int => |n| sqlite3_bind_int64(stmt, idx, n),
                .float => |f| sqlite3_bind_double(stmt, idx, f),
                .text => |s| sqlite3_bind_text(stmt, idx, if (s.len > 0) s.ptr else "".ptr, @intCast(s.len), SQLITE_TRANSIENT),
                .blob => |b| sqlite3_bind_blob(stmt, idx, if (b.len > 0) b.ptr else "".ptr, @intCast(b.len), SQLITE_TRANSIENT),
                .uuid => |u| sqlite3_bind_blob(stmt, idx, &u, 16, SQLITE_TRANSIENT),
            };
            if (rc != SQLITE_OK) return error.SqliteBindFailed;
        }
    }

    fn materializeRow(allocator: std.mem.Allocator, stmt: *sqlite3_stmt) !Row {
        const col_count_signed = sqlite3_column_count(stmt);
        const col_count: usize = if (col_count_signed > 0) @intCast(col_count_signed) else 0;
        const values = try allocator.alloc(Value, col_count);

        for (0..col_count) |i| {
            const col: c_int = @intCast(i);
            const col_type = sqlite3_column_type(stmt, col);
            values[i] = switch (col_type) {
                SQLITE_NULL => .null,
                SQLITE_INTEGER => .{ .int = sqlite3_column_int64(stmt, col) },
                SQLITE_FLOAT => .{ .float = sqlite3_column_double(stmt, col) },
                SQLITE_TEXT => blk: {
                    const ptr = sqlite3_column_text(stmt, col);
                    const len_signed = sqlite3_column_bytes(stmt, col);
                    const len: usize = if (len_signed > 0) @intCast(len_signed) else 0;
                    if (ptr != null and len > 0) {
                        break :blk .{ .text = try allocator.dupe(u8, ptr.?[0..len]) };
                    }
                    break :blk .{ .text = "" };
                },
                SQLITE_BLOB => blk: {
                    const ptr = sqlite3_column_blob(stmt, col);
                    const len_signed = sqlite3_column_bytes(stmt, col);
                    const len: usize = if (len_signed > 0) @intCast(len_signed) else 0;
                    if (ptr != null and len > 0) {
                        break :blk .{ .blob = try allocator.dupe(u8, ptr.?[0..len]) };
                    }
                    break :blk .{ .blob = "" };
                },
                else => .null,
            };
        }
        return .{ .values = values };
    }

    fn execLocked(self: *SqliteDriver, sql: []const u8, params: []const Value) !usize {
        var stmt_opt: ?*sqlite3_stmt = null;
        const prep_rc = sqlite3_prepare_v2(self.handle, sql.ptr, @intCast(sql.len), &stmt_opt, null);
        if (prep_rc != SQLITE_OK or stmt_opt == null) return error.SqlitePrepareFailed;
        const stmt = stmt_opt.?;
        defer _ = sqlite3_finalize(stmt);

        try bindParams(stmt, params);
        const step_rc = sqlite3_step(stmt);
        if (step_rc != SQLITE_DONE and step_rc != SQLITE_ROW) return error.SqliteStepFailed;
        const ch = sqlite3_changes(self.handle);
        return if (ch > 0) @intCast(ch) else 0;
    }

    fn queryOneLocked(self: *SqliteDriver, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) !?Row {
        var stmt_opt: ?*sqlite3_stmt = null;
        const prep_rc = sqlite3_prepare_v2(self.handle, sql.ptr, @intCast(sql.len), &stmt_opt, null);
        if (prep_rc != SQLITE_OK or stmt_opt == null) return error.SqlitePrepareFailed;
        const stmt = stmt_opt.?;
        defer _ = sqlite3_finalize(stmt);

        try bindParams(stmt, params);
        const step_rc = sqlite3_step(stmt);
        if (step_rc == SQLITE_DONE) return null;
        if (step_rc != SQLITE_ROW) return error.SqliteStepFailed;
        return try materializeRow(allocator, stmt);
    }

    fn queryAllLocked(self: *SqliteDriver, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) ![]Row {
        var stmt_opt: ?*sqlite3_stmt = null;
        const prep_rc = sqlite3_prepare_v2(self.handle, sql.ptr, @intCast(sql.len), &stmt_opt, null);
        if (prep_rc != SQLITE_OK or stmt_opt == null) return error.SqlitePrepareFailed;
        const stmt = stmt_opt.?;
        defer _ = sqlite3_finalize(stmt);

        try bindParams(stmt, params);
        var rows: std.ArrayList(Row) = .empty;
        while (true) {
            const step_rc = sqlite3_step(stmt);
            if (step_rc == SQLITE_DONE) break;
            if (step_rc != SQLITE_ROW) return error.SqliteStepFailed;
            try rows.append(allocator, try materializeRow(allocator, stmt));
        }
        return rows.toOwnedSlice(allocator);
    }

    // ---- Top-level vtable (locks mutex per call) ----

    fn vExec(ptr: *anyopaque, sql: []const u8, params: []const Value) anyerror!usize {
        const self: *SqliteDriver = @ptrCast(@alignCast(ptr));
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.execLocked(sql, params);
    }

    fn vQueryOne(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror!?Row {
        const self: *SqliteDriver = @ptrCast(@alignCast(ptr));
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.queryOneLocked(allocator, sql, params);
    }

    fn vQueryAll(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror![]Row {
        const self: *SqliteDriver = @ptrCast(@alignCast(ptr));
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.queryAllLocked(allocator, sql, params);
    }

    fn vBegin(ptr: *anyopaque) anyerror!Database {
        const self: *SqliteDriver = @ptrCast(@alignCast(ptr));
        self.mutex.lockUncancelable(self.io);
        errdefer self.mutex.unlock(self.io);
        try execSimple(self.handle, "BEGIN IMMEDIATE;");
        self.in_tx = true;
        return .{
            .ptr = ptr,
            .vtable = &tx_vtable,
            .dialect = .sqlite,
        };
    }

    fn vNoopErr(_: *anyopaque) anyerror!void {}
    fn vNoopVoid(_: *anyopaque) void {}

    fn vDeinit(ptr: *anyopaque) void {
        const self: *SqliteDriver = @ptrCast(@alignCast(ptr));
        self.deinit();
    }

    // ---- Transaction vtable (caller holds self.mutex until release()) ----

    fn txExec(ptr: *anyopaque, sql: []const u8, params: []const Value) anyerror!usize {
        const self: *SqliteDriver = @ptrCast(@alignCast(ptr));
        return self.execLocked(sql, params);
    }

    fn txQueryOne(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror!?Row {
        const self: *SqliteDriver = @ptrCast(@alignCast(ptr));
        return self.queryOneLocked(allocator, sql, params);
    }

    fn txQueryAll(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const Value) anyerror![]Row {
        const self: *SqliteDriver = @ptrCast(@alignCast(ptr));
        return self.queryAllLocked(allocator, sql, params);
    }

    fn txBegin(ptr: *anyopaque) anyerror!Database {
        return .{
            .ptr = ptr,
            .vtable = &tx_vtable,
            .dialect = .sqlite,
        };
    }

    fn txCommit(ptr: *anyopaque) anyerror!void {
        const self: *SqliteDriver = @ptrCast(@alignCast(ptr));
        if (self.in_tx) {
            try execSimple(self.handle, "COMMIT;");
            self.in_tx = false;
        }
    }

    fn txRollback(ptr: *anyopaque) anyerror!void {
        const self: *SqliteDriver = @ptrCast(@alignCast(ptr));
        if (self.in_tx) {
            try execSimple(self.handle, "ROLLBACK;");
            self.in_tx = false;
        }
    }

    fn txRelease(ptr: *anyopaque) void {
        const self: *SqliteDriver = @ptrCast(@alignCast(ptr));
        if (self.in_tx) {
            execSimple(self.handle, "ROLLBACK;") catch {};
            self.in_tx = false;
        }
        self.mutex.unlock(self.io);
    }

    const driver_vtable = Database.VTable{
        .exec = vExec,
        .queryOne = vQueryOne,
        .queryAll = vQueryAll,
        .begin = vBegin,
        .commit = vNoopErr,
        .rollback = vNoopErr,
        .release = vNoopVoid,
        .deinit = vDeinit,
    };

    const tx_vtable = Database.VTable{
        .exec = txExec,
        .queryOne = txQueryOne,
        .queryAll = txQueryAll,
        .begin = txBegin,
        .commit = txCommit,
        .rollback = txRollback,
        .release = txRelease,
        .deinit = vNoopVoid,
    };
};

/// Opens a SQLite database at `path` (e.g. `"./dev.db"` or `":memory:"`) and returns a `korent.Db` handle.
pub fn open(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !Database {
    const drv = try SqliteDriver.open(io, allocator, path);
    return drv.database();
}

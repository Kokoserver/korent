//! Transactional database-agnostic migration runner (with PostgreSQL advisory locking).
//! Tracks applied versions in `_korent_migrations` and supports both
//! Django-style `autoMigration` and manual `Schema` / `Blueprint` migrations.
//!
//! Zig 0.17.0 learning references:
//! - Compile-time `inline while` / `inline for`:
//!   https://ziglang.org/documentation/0.17.0/#inline-for
//! - `errdefer` rollback on transaction errors:
//!   https://ziglang.org/documentation/0.17.0/#errdefer
//!
//! Assumptions & invariants:
//! - **Advisory lock**: `runUp` and `rollbackLast` acquire PostgreSQL session advisory
//!   lock `advisory_lock_id` (`73918201`) over a pinned connection (`db.acquire()`).
//!   SQLite/MySQL drivers do not run `pg_advisory_lock`.
//! - **Transactional DDL**: Each migration runs inside `conn.begin()` / `tx.commit()` with
//!   `errdefer tx.rollback()`; note that MySQL implicitly commits DDL statements.
//! - **Migration ordering**: `Migrations` assumes unique, ascending `version` numbers
//!   (`rollbackLast` selects `ORDER BY version DESC LIMIT 1`).

const std = @import("std");
const db_iface = @import("database.zig");
const Database = db_iface.Database;
const Value = db_iface.Value;
const Schema = @import("schema.zig").Schema;

pub const Migration = struct {
    version: i64,
    name: []const u8,
    up: *const fn (*Schema) anyerror!void,
    down: ?*const fn (*Schema) anyerror!void = null,
};

/// Converts a tuple of migrations into a slice for application configuration.
pub fn Migrations(comptime migrations: anytype) []const Migration {
    const tuple = switch (@typeInfo(@TypeOf(migrations))) {
        .@"struct" => |t| if (t.is_tuple) t else @compileError("Migrations() expects a tuple literal"),
        else => @compileError("Migrations() expects a tuple literal"),
    };

    const MigrationStorage = struct {
        const items: [tuple.field_names.len]Migration = blk: {
            var result: [tuple.field_names.len]Migration = undefined;
            for (tuple.field_names, tuple.field_types, 0..) |field_name, field_type, i| {
                if (field_type != Migration) @compileError("Migrations() items must be Migration values");
                result[i] = @field(migrations, field_name);
            }
            break :blk result;
        };
    };

    return &MigrationStorage.items;
}

/// Django-style auto-migration: generates `CREATE TABLE IF NOT EXISTS` at comptime
/// for every model struct in `Models` (e.g. `autoMigration(1, "init", .{ User, Post })`).
pub fn autoMigration(
    comptime version: i64,
    comptime name: []const u8,
    comptime Models: anytype,
) Migration {
    const up_fn = struct {
        fn run(s: *Schema) anyerror!void {
            inline for (Models) |ModelT| {
                try s.sync(ModelT);
            }
        }
    }.run;

    const down_fn = struct {
        fn run(s: *Schema) anyerror!void {
            comptime var i: usize = Models.len;
            inline while (i > 0) {
                i -= 1;
                try s.dropIfExists(Models[i].table_name);
            }
        }
    }.run;

    return .{
        .version = version,
        .name = name,
        .up = up_fn,
        .down = down_fn,
    };
}

fn createTableSqlFor(dialect: db_iface.Dialect) []const u8 {
    return switch (dialect) {
        .postgres =>
        \\CREATE TABLE IF NOT EXISTS _korent_migrations (
        \\    version BIGINT PRIMARY KEY,
        \\    name TEXT NOT NULL,
        \\    applied_at TIMESTAMPTZ DEFAULT NOW()
        \\);
        ,
        .sqlite =>
        \\CREATE TABLE IF NOT EXISTS _korent_migrations (
        \\    version INTEGER PRIMARY KEY,
        \\    name TEXT NOT NULL,
        \\    applied_at TEXT DEFAULT CURRENT_TIMESTAMP
        \\);
        ,
        .mysql =>
        \\CREATE TABLE IF NOT EXISTS _korent_migrations (
        \\    version BIGINT PRIMARY KEY,
        \\    name VARCHAR(255) NOT NULL,
        \\    applied_at DATETIME DEFAULT CURRENT_TIMESTAMP
        \\);
        ,
    };
}

const advisory_lock_id: i64 = 73918201;

pub fn runUp(db: Database, allocator: std.mem.Allocator, migrations: []const Migration) !void {
    const session = try db.acquire();
    defer session.release();
    const conn = session.db;

    if (conn.dialect == .postgres) {
        _ = try conn.exec("SELECT pg_advisory_lock($1)", &.{Value.from(advisory_lock_id)});
    }
    defer if (conn.dialect == .postgres) {
        _ = conn.exec("SELECT pg_advisory_unlock($1)", &.{Value.from(advisory_lock_id)}) catch {};
    };

    _ = try conn.exec(createTableSqlFor(conn.dialect), &.{});

    const check_sql = db_iface.sqlForDialect("SELECT 1 FROM _korent_migrations WHERE version = $1 LIMIT 1", conn.dialect);
    const insert_sql = db_iface.sqlForDialect("INSERT INTO _korent_migrations (version, name) VALUES ($1, $2)", conn.dialect);

    var scratch_arena = std.heap.ArenaAllocator.init(allocator);
    defer scratch_arena.deinit();

    for (migrations) |m| {
        _ = scratch_arena.reset(.retain_capacity);
        if (try conn.queryOne(scratch_arena.allocator(), check_sql, &.{Value.from(m.version)})) |_| {
            continue;
        }

        std.log.info("Applying migration {d:0>3}_{s}...", .{ m.version, m.name });

        const tx = try conn.begin();
        defer tx.release();
        errdefer tx.rollback() catch {};

        _ = scratch_arena.reset(.retain_capacity);
        var schema = Schema{ .db = tx, .allocator = scratch_arena.allocator() };
        try m.up(&schema);

        _ = try tx.exec(insert_sql, &.{ Value.from(m.version), Value.from(m.name) });
        try tx.commit();
        std.log.info("Applied {d:0>3}_{s}", .{ m.version, m.name });
    }
}

/// Rolls back the most recently applied migration using its `down` callback.
pub fn rollbackLast(db: Database, allocator: std.mem.Allocator, migrations: []const Migration) !void {
    const session = try db.acquire();
    defer session.release();
    const conn = session.db;

    if (conn.dialect == .postgres) {
        _ = try conn.exec("SELECT pg_advisory_lock($1)", &.{Value.from(advisory_lock_id)});
    }
    defer if (conn.dialect == .postgres) {
        _ = conn.exec("SELECT pg_advisory_unlock($1)", &.{Value.from(advisory_lock_id)}) catch {};
    };

    _ = try conn.exec(createTableSqlFor(conn.dialect), &.{});

    var query_arena = std.heap.ArenaAllocator.init(allocator);
    defer query_arena.deinit();

    const latest = (try conn.queryOne(
        query_arena.allocator(),
        "SELECT version FROM _korent_migrations ORDER BY version DESC LIMIT 1",
        &.{},
    )) orelse {
        std.log.info("No applied migrations to roll back.", .{});
        return;
    };
    const version = try latest.get(i64, 0, query_arena.allocator());

    const delete_sql = db_iface.sqlForDialect("DELETE FROM _korent_migrations WHERE version = $1", conn.dialect);

    for (migrations) |m| {
        if (m.version != version) continue;
        const down_fn = m.down orelse {
            std.log.err("Migration {d:0>3}_{s} has no down() handler", .{ m.version, m.name });
            return error.NoDownMigration;
        };

        std.log.info("Rolling back migration {d:0>3}_{s}...", .{ m.version, m.name });

        const tx = try conn.begin();
        defer tx.release();
        errdefer tx.rollback() catch {};

        var mig_arena = std.heap.ArenaAllocator.init(allocator);
        defer mig_arena.deinit();

        var schema = Schema{ .db = tx, .allocator = mig_arena.allocator() };
        try down_fn(&schema);

        _ = try tx.exec(delete_sql, &.{Value.from(m.version)});
        try tx.commit();
        std.log.info("Rolled back {d:0>3}_{s}", .{ m.version, m.name });
        return;
    }

    std.log.err("Migration version {d} not found in registered migrations", .{version});
    return error.MigrationNotFound;
}

/// Function signature for a database seeder executed by `zig build run -- seed`.
pub const SeederFn = *const fn (io: std.Io, allocator: std.mem.Allocator, db: Database) anyerror!void;

/// Named database seeder registered in `Config.seeders`.
///
/// Example:
/// ```zig
/// .seeders = korent.Seeders(.{
///     korent.Seed("admin_user", seedAdminUser),
///     korent.Seed("demo_posts", seedDemoPosts),
/// }),
/// ```
pub const Seeder = struct {
    /// Unique seeder name (can be targeted via `zig build run -- seed <name>`).
    name: []const u8,
    /// Callback that inserts/upserts seed rows using `db`.
    run: SeederFn,
};

/// Declares one named database seeder.
pub fn Seed(name: []const u8, run: SeederFn) Seeder {
    return .{ .name = name, .run = run };
}

/// Converts a tuple of seeders into a slice for `Config.seeders`.
pub fn Seeders(comptime seeders: anytype) []const Seeder {
    const tuple = switch (@typeInfo(@TypeOf(seeders))) {
        .@"struct" => |t| if (t.is_tuple) t else @compileError("Seeders() expects a tuple literal"),
        else => @compileError("Seeders() expects a tuple literal"),
    };

    const SeederStorage = struct {
        const items: [tuple.field_names.len]Seeder = blk: {
            var result: [tuple.field_names.len]Seeder = undefined;
            for (tuple.field_names, tuple.field_types, 0..) |field_name, field_type, i| {
                if (field_type != Seeder) @compileError("Seeders() items must be Seed values");
                const seeder = @field(seeders, field_name);
                for (result[0..i]) |existing| {
                    if (std.mem.eql(u8, existing.name, seeder.name)) {
                        @compileError("Seeders() names must be unique");
                    }
                }
                result[i] = seeder;
            }
            break :blk result;
        };
    };

    return &SeederStorage.items;
}

/// Rolls back all applied migrations in reverse order, then re-applies all migrations via `runUp`.
pub fn reset(db: Database, allocator: std.mem.Allocator, migrations: []const Migration) !void {
    const session = try db.acquire();
    defer session.release();
    const conn = session.db;

    if (conn.dialect == .postgres) {
        _ = try conn.exec("SELECT pg_advisory_lock($1)", &.{Value.from(advisory_lock_id)});
    }
    defer if (conn.dialect == .postgres) {
        _ = conn.exec("SELECT pg_advisory_unlock($1)", &.{Value.from(advisory_lock_id)}) catch {};
    };

    _ = try conn.exec(createTableSqlFor(conn.dialect), &.{});

    var query_arena = std.heap.ArenaAllocator.init(allocator);
    defer query_arena.deinit();

    const applied_rows = try conn.queryAll(
        query_arena.allocator(),
        "SELECT version FROM _korent_migrations ORDER BY version DESC",
        &.{},
    );

    const delete_sql = db_iface.sqlForDialect("DELETE FROM _korent_migrations WHERE version = $1", conn.dialect);
    var scratch_arena = std.heap.ArenaAllocator.init(allocator);
    defer scratch_arena.deinit();

    for (applied_rows) |row| {
        const version = try row.get(i64, 0, query_arena.allocator());
        var found = false;
        for (migrations) |m| {
            if (m.version != version) continue;
            found = true;
            const down_fn = m.down orelse return error.NoDownMigration;

            std.log.info("Rolling back migration {d:0>3}_{s}...", .{ m.version, m.name });
            const tx = try conn.begin();
            defer tx.release();
            errdefer tx.rollback() catch {};

            _ = scratch_arena.reset(.retain_capacity);
            var schema = Schema{ .db = tx, .allocator = scratch_arena.allocator() };
            try down_fn(&schema);
            _ = try tx.exec(delete_sql, &.{Value.from(m.version)});
            try tx.commit();
            break;
        }
        if (!found) return error.MigrationNotFound;
    }

    // Re-apply all migrations inside the same advisory-locked session.
    const insert_sql = db_iface.sqlForDialect(
        "INSERT INTO _korent_migrations (version, name) VALUES ($1, $2)",
        conn.dialect,
    );
    for (migrations) |m| {
        std.log.info("Applying migration {d:0>3}_{s}...", .{ m.version, m.name });
        const tx = try conn.begin();
        defer tx.release();
        errdefer tx.rollback() catch {};

        _ = scratch_arena.reset(.retain_capacity);
        var schema = Schema{ .db = tx, .allocator = scratch_arena.allocator() };
        try m.up(&schema);
        _ = try tx.exec(insert_sql, &.{ Value.from(m.version), Value.from(m.name) });
        try tx.commit();
    }
}

/// Executes all registered `seeders` in order, or only the seeder matching `filter_name` when provided.
pub fn runSeeders(
    io: std.Io,
    allocator: std.mem.Allocator,
    db: Database,
    seeders: []const Seeder,
    filter_name: ?[]const u8,
) !usize {
    if (seeders.len == 0) return error.NoSeedersConfigured;

    var ran: usize = 0;
    var seed_arena = std.heap.ArenaAllocator.init(allocator);
    defer seed_arena.deinit();

    for (seeders) |seeder| {
        if (filter_name) |target| {
            if (!std.mem.eql(u8, seeder.name, target)) continue;
        }
        _ = seed_arena.reset(.retain_capacity);
        std.log.info("Running seeder '{s}'...", .{seeder.name});
        try seeder.run(io, seed_arena.allocator(), db);
        ran += 1;
    }

    if (filter_name != null and ran == 0) return error.SeederNotFound;
    return ran;
}

fn testMigration(_: *Schema) anyerror!void {}

test "Migrations converts a tuple to a slice" {
    const migrations = Migrations(.{
        Migration{ .version = 1, .name = "users", .up = testMigration },
        Migration{ .version = 2, .name = "posts", .up = testMigration },
    });

    try std.testing.expectEqual(@as(usize, 2), migrations.len);
    try std.testing.expectEqual(@as(i64, 1), migrations[0].version);
    try std.testing.expectEqualStrings("posts", migrations[1].name);
}

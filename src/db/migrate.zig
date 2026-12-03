//! Transactional PostgreSQL migration runner with advisory locking.
//! Tracks applied versions in `_korent_migrations` and supports both
//! Django-style `autoMigration` and manual `Schema` / `Blueprint` migrations.

const std = @import("std");
const pg = @import("pg");
const Schema = @import("schema.zig").Schema;

pub const Migration = struct {
    version: i64,
    name: []const u8,
    up: *const fn (*Schema) anyerror!void,
    down: ?*const fn (*Schema) anyerror!void = null,
};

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
            var i: usize = Models.len;
            while (i > 0) {
                i -= 1;
                inline for (Models, 0..) |ModelT, idx| {
                    if (idx == i) try s.dropIfExists(ModelT.table_name);
                }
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

const create_table_sql =
    \\CREATE TABLE IF NOT EXISTS _korent_migrations (
    \\    version BIGINT PRIMARY KEY,
    \\    name TEXT NOT NULL,
    \\    applied_at TIMESTAMPTZ DEFAULT NOW()
    \\);
;

const advisory_lock_id: i64 = 73918201;

pub fn runUp(pool: *pg.Pool, allocator: std.mem.Allocator, migrations: []const Migration) !void {
    var conn = try pool.acquire();
    defer conn.release();

    // Prevent concurrent deployments from running migrations simultaneously
    _ = try conn.exec("SELECT pg_advisory_lock($1)", .{advisory_lock_id});
    defer _ = conn.exec("SELECT pg_advisory_unlock($1)", .{advisory_lock_id}) catch {};

    _ = try conn.exec(create_table_sql, .{});

    for (migrations) |m| {
        var existing = try conn.row(
            "SELECT 1 FROM _korent_migrations WHERE version = $1 LIMIT 1",
            .{m.version},
        );
        if (existing) |*row| {
            row.deinit() catch {};
            continue;
        }

        std.log.info("Applying migration {d:0>3}_{s}...", .{ m.version, m.name });

        try conn.begin();
        errdefer conn.rollback() catch {};

        var mig_arena = std.heap.ArenaAllocator.init(allocator);
        defer mig_arena.deinit();

        var schema = Schema{ .conn = conn, .allocator = mig_arena.allocator() };
        try m.up(&schema);

        _ = try conn.exec(
            "INSERT INTO _korent_migrations (version, name) VALUES ($1, $2)",
            .{ m.version, m.name },
        );

        try conn.commit();
        std.log.info("Applied {d:0>3}_{s}", .{ m.version, m.name });
    }
}

/// Rolls back the most recently applied migration using its `down` callback.
pub fn rollbackLast(pool: *pg.Pool, allocator: std.mem.Allocator, migrations: []const Migration) !void {
    var conn = try pool.acquire();
    defer conn.release();

    _ = try conn.exec("SELECT pg_advisory_lock($1)", .{advisory_lock_id});
    defer _ = conn.exec("SELECT pg_advisory_unlock($1)", .{advisory_lock_id}) catch {};

    _ = try conn.exec(create_table_sql, .{});

    var latest = (try conn.row(
        "SELECT version FROM _korent_migrations ORDER BY version DESC LIMIT 1",
        .{},
    )) orelse {
        std.log.info("No applied migrations to roll back.", .{});
        return;
    };
    const version = try latest.get(i64, 0);
    latest.deinit() catch {};

    for (migrations) |m| {
        if (m.version != version) continue;
        const down_fn = m.down orelse {
            std.log.err("Migration {d:0>3}_{s} has no down() handler", .{ m.version, m.name });
            return error.NoDownMigration;
        };

        std.log.info("Rolling back migration {d:0>3}_{s}...", .{ m.version, m.name });

        try conn.begin();
        errdefer conn.rollback() catch {};

        var mig_arena = std.heap.ArenaAllocator.init(allocator);
        defer mig_arena.deinit();

        var schema = Schema{ .conn = conn, .allocator = mig_arena.allocator() };
        try down_fn(&schema);

        _ = try conn.exec("DELETE FROM _korent_migrations WHERE version = $1", .{m.version});
        try conn.commit();
        std.log.info("Rolled back {d:0>3}_{s}", .{ m.version, m.name });
        return;
    }

    std.log.err("Migration version {d} not found in registered migrations", .{version});
    return error.MigrationNotFound;
}

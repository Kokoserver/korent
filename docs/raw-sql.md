# Raw SQL & Transactions (`src/db/database.zig`)

When you need CTEs, window functions, `JOIN` aggregations, PostgreSQL advisory locks, or custom SQL outside `Model(T)` / `Query(T)`, use Korent's driver-agnostic `korent.Db` (`ctx.db.?.database`) directly.

## Parameterized Queries (`exec`, `queryOne`, `queryAll`)

Every database driver (PostgreSQL, built-in SQLite3, and MySQL) implements the same `korent.Db` interface:

- `db.exec(sql, params) !usize` — runs `INSERT`, `UPDATE`, `DELETE`, or DDL and returns affected row count.
- `db.queryOne(allocator, sql, params) !?korent.DbRow` — returns the first matching row or `null`.
- `db.queryAll(allocator, sql, params) ![]korent.DbRow` — returns all matching rows.
- `db.ping(allocator) bool` — executes `SELECT 1`.

```zig
const std = @import("std");
const korent = @import("korent");

const AuthorStats = struct {
    author_id: korent.Uuid,
    post_count: i64,
    total_views: i64,
};

fn topAuthors(ctx: *korent.Context) ![]AuthorStats {
    const req_db = ctx.db orelse return error.DatabaseNotConfigured;
    const db = req_db.database;

    const rows = try db.queryAll(
        ctx.arena,
        \\SELECT author_id, COUNT(*) AS post_count, COALESCE(SUM(views), 0) AS total_views
        \\FROM posts
        \\WHERE published = $1
        \\GROUP BY author_id
        \\ORDER BY total_views DESC
        \\LIMIT $2
        ,
        &.{
            korent.DbValue.from(true),
            korent.DbValue.from(@as(i64, 10)),
        },
    );

    var out = try ctx.arena.alloc(AuthorStats, rows.len);
    for (rows, 0..) |row, i| {
        out[i] = .{
            .author_id = try row.get(korent.Uuid, 0, ctx.arena),
            .post_count = try row.get(i64, 1, ctx.arena),
            .total_views = try row.get(i64, 2, ctx.arena),
        };
    }
    return out;
}
```

### `DbValue` Parameter Binding

Use `korent.DbValue.from(val)` for any Zig scalar, optional, `korent.Uuid`, or model/validation field, or construct variants explicitly:

| Variant | Zig Type |
| --- | --- |
| `.null` | `null` / `?T` |
| `.bool` | `bool` |
| `.int` | `i64` (any signed/unsigned Zig int via `from`) |
| `.float` | `f64` (any Zig float via `from`) |
| `.text` | `[]const u8` |
| `.blob` | `[]const u8` (binary) |
| `.uuid` | `[16]u8` (`korent.Uuid` via `from`) |

### Reading Columns with `DbRow.get`

```zig
const id = try row.get(korent.Uuid, 0, ctx.arena);
const title = try row.get([]const u8, 1, ctx.arena);
const views = try row.get(i64, 2, ctx.arena);
const bio = try row.get(?[]const u8, 3, ctx.arena); // nullable column
```

## Portable Placeholders Across Postgres, SQLite & MySQL

PostgreSQL uses `$1, $2, ...`, while SQLite and MySQL use `?`. Use `sqlForDialect` (zero-allocation comptime conversion) or `formatSql` (runtime conversion) when writing cross-dialect raw SQL:

```zig
const db_iface = korent.db; // or @import("korent").Db
// PostgreSQL keeps $1/$2; SQLite & MySQL receive ?/?
const sql = switch (db.dialect) {
    .postgres => "UPDATE posts SET views = views + $1 WHERE id = $2",
    .sqlite, .mysql => "UPDATE posts SET views = views + ? WHERE id = ?",
};
_ = try db.exec(sql, &.{ korent.DbValue.from(@as(i64, 1)), korent.DbValue.from(post_id) });
```

## Raw SQL Inside Transactions

Use `korent.transaction(db, state, callback)` for automatic `BEGIN` / `COMMIT` / `ROLLBACK`, or manage `db.begin()` / `tx.commit()` / `tx.rollback()` / `tx.release()` manually:

```zig
const Transfer = struct { from_id: korent.Uuid, to_id: korent.Uuid, amount: i64 };

try korent.transaction(req_db.database, Transfer{
    .from_id = from_id,
    .to_id = to_id,
    .amount = 500,
}, struct {
    fn run(tx: korent.Db, args: Transfer) !void {
        const debited = try tx.exec(
            "UPDATE wallets SET balance = balance - $1 WHERE id = $2 AND balance >= $1",
            &.{ korent.DbValue.from(args.amount), korent.DbValue.from(args.from_id) },
        );
        if (debited == 0) return error.InsufficientFunds;

        _ = try tx.exec(
            "UPDATE wallets SET balance = balance + $1 WHERE id = $2",
            &.{ korent.DbValue.from(args.amount), korent.DbValue.from(args.to_id) },
        );
    }
}.run);
```

## Pinned Session Connections (`db.acquire`)

When running session-scoped SQL such as PostgreSQL `pg_advisory_lock` or `SET LOCAL`, pin a single pooled connection with `db.acquire()` and always release it with `defer session.release()`:

```zig
const session = try db.acquire();
defer session.release();

_ = try session.db.exec("SELECT pg_advisory_lock($1)", &.{ korent.DbValue.from(@as(i64, 9001)) });
defer _ = session.db.exec("SELECT pg_advisory_unlock($1)", &.{ korent.DbValue.from(@as(i64, 9001)) }) catch {};
```

# ORM, Query Builder & Migrations

Korent provides a common database interface for models, queries, schema changes, and migrations. The built-in drivers support the following databases.

- **PostgreSQL** (`korent.Database(.{ ... })` or `postgres://...`)
- **SQLite3** (built-in amalgamation: `korent.Sqlite("./dev.db")`, `korent.Sqlite(":memory:")`, or `sqlite://...`)
- **MySQL / MariaDB** (`korent.Mysql(.{ ... })` or `mysql://...`)
- **Other databases**: any custom driver implementing the `korent.Db` vtable can be passed directly to `Model(T)` and `Query(T)`.

## Declare models

```zig
const m = korent.models;

const User = struct {
    pub const table_name = "users";
    pub const hidden = &.{"password_hash"}; // omitted from ORM reads and JSON by default

    id: m.UuidField(.{ .primary_key = true }),
    username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
    email: m.EmailField(.{ .unique = true }),
    password_hash: m.TextField(.{}),
    bio: ?m.TextField(.{}), // optional -> nullable column
};

const Post = struct {
    pub const table_name = "posts";

    id: m.UuidField(.{ .primary_key = true }),
    user_id: m.ForeignKey(User, .{ .on_delete = .cascade }),
    title: m.CharField(.{ .max_len = 200 }),
};
```

## Auto-Migrations & Evolution

```zig
.migrations = korent.Migrations(.{
    korent.autoMigration(1, "init_schema", .{ User, Post }),
}),
```

Run with `zig build run -- migrate` or revert the latest version with `zig build run -- migrate:rollback`. For manual table changes, use `Schema.alter`, `Schema.dropColumn`, `Schema.createIndex`, and `Schema.dropIndex`.

## CRUD, Projections, Relationships & Pagination

```zig
// Model and Query reads omit `hidden` fields by default. `includeAll()` explicitly
// opts into reading every column; `excludeFields(...)` supports custom projections.
const user = (try korent.Model(User).findById(ctx.db, user_id)) orelse
    return ctx.notFound("User not found");
const user_with_hash = try korent.Model(User).includeAll().findById(ctx.db, user_id);

// Explicit relationship loading
const explicit_posts = try korent.Model(User).hasMany(ctx.db, Post, .user_id, user_id);

// Discover relations by model type and ForeignKey metadata (no relation-name strings).
// Loaded relations are added to the returned parent value under the relation key.
const Relations = korent.ModelRegistry(.{ User, Post });
const author_with_posts = try Relations.Model(User).loadWithOptions(
    Post,
    ctx.db,
    user,
    .{ .limit = 10, .offset = 20 },
);
const post_with_author = try Relations.Model(Post).load(User, ctx.db, post);
// Nested author JSON shape: { "author": { "id": ..., "username": ..., "posts": [...] } }

// Batch-load relations for collections to avoid one relation query per parent (N+1).
const users = try korent.Model(User).all(ctx.db);
const users_with_posts = try Relations.Model(User).loadMany(Post, ctx.db, users);

// Paginated query using PostgreSQL placeholder syntax
const query = try korent.Query(Post).fromDatabase(ctx.db);
const page = try query
    .orderBy(.title, .asc)
    .paginate("user_id = $1", .{&user_id.bytes}, 1, 20);
```

Request handlers use the request-bound allocator automatically. For non-request code, use the corresponding `*WithAllocator` model methods and `Query.init(db, allocator)` or `Query.fromDatabaseWithAllocator(db, allocator)`.

For feeds and lists that only need a next page, use `paginateAfter` with a unique, indexed, non-null column included in the result. It fetches one extra row to determine whether there is a next page and avoids a count query and offsets.

```zig
const query = try korent.Query(Post).fromDatabase(ctx.db);
const posts = query.whereEq(.user_id, user_id);
const first = try posts.paginateAfter(.id, .asc, null, 20);
if (first.next_cursor) |cursor| {
    const second = try posts.paginateAfter(.id, .asc, cursor, 20);
    _ = second;
}
```

Keep the filters, cursor column, and sort direction consistent across pages. An increasing ID can also be used with `.desc` to show the newest IDs first.

See the [model fields reference](https://kokoserver.github.io/korent/docs/orm/fields) for field options and [raw SQL](raw-sql.md) for backend specific statements.

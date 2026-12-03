# ORM, Query Builder & Migrations

## Declarative Models (Django-style Auto-DDL)

```zig
const m = korent.models;

const User = struct {
    pub const table_name = "users";
    pub const hidden = &.{"password_hash"}; // omitted automatically in ctx.ok/created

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
.migrations = &.{
    korent.autoMigration(1, "init_schema", .{ User, Post }),
},
```

Run with `zig build run -- migrate` or revert the latest version with `zig build run -- migrate:rollback`. For manual table changes, use `Schema.alter`, `Schema.dropColumn`, `Schema.createIndex`, and `Schema.dropIndex`.

## CRUD, Projections, Relationships & Pagination

```zig
// Exclude sensitive columns at SQL level
const user = try korent.Model(User).exclude(&.{.password_hash}).findById(db, ctx.arena, user_id);

// Comptime-verified relationships
const posts = try korent.Model(User).hasMany(db, ctx.arena, Post, .user_id, user_id);

// Paginated query
const page = try korent.Query(Post)
    .init(db, ctx.arena)
    .orderBy(.title, .asc)
    .paginate("user_id = $1", .{&user_id.bytes}, 1, 20);
```

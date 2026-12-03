# ORM, Query Builder & Migrations

## Declarative Models (Django-style Auto-DDL)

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
const user = try korent.Model(User).findById(ctx.db, user_id);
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

// Paginated query
const query = try korent.Query(Post).fromDatabase(ctx.db);
const page = try query
    .orderBy(.title, .asc)
    .paginate("user_id = $1", .{&user_id.bytes}, 1, 20);
```

Request handlers use the request-bound allocator automatically. For non-request code, use the corresponding `*WithAllocator` model methods and `Query.init(db, allocator)` or `Query.fromDatabaseWithAllocator(db, allocator)`.

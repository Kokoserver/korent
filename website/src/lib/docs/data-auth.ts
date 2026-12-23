import type { DocPage } from './types';

export const dataAuthDocs: DocPage[] = [
	{
		slug: 'orm',
		title: 'Models, ORM & Migrations',
		group: 'Data & Authentication',
		description:
			'Database-agnostic ORM for PostgreSQL, built-in SQLite3, MySQL/MariaDB, and custom `korent.Db` drivers. Define tables as Zig structs with comptime DDL, fluent queries, relations, migrations, and transactions.',
		sections: [
			{
				id: 'supported-databases',
				heading: 'Supported Databases (PostgreSQL, SQLite, MySQL & Custom Drivers)',
				paragraphs: [
					'Korent\'s ORM is **not tied to PostgreSQL**. `Model(T)`, `Query(T)`, `autoMigration`, `Blueprint`, and transactions all run through the unified `korent.Db` interface, adapting SQL dialect and parameter placeholders automatically.',
					'Switch backends by changing a single config line (or `DATABASE_URL` scheme), or plug in any other database engine by implementing the `korent.Db` vtable.'
				],
				table: {
					headers: ['Database', 'Config Helper', 'DATABASE_URL Scheme'],
					rows: [
						['**PostgreSQL**', '`korent.Database(.{ ... })`', '`postgres://user:pass@host:5432/db`'],
						['**SQLite3** (built-in)', '`korent.Sqlite("./dev.db")` / `korent.Sqlite(":memory:")`', '`sqlite://./dev.db` or `sqlite://:memory:`'],
						['**MySQL / MariaDB**', '`korent.Mysql(.{ ... })`', '`mysql://user:pass@host:3306/db`'],
						['**Other Databases**', 'Custom `korent.Db` vtable (`exec`, `queryOne`, `queryAll`, `begin`)', 'Pass your `korent.Db` directly to `Model(T)` / `Query(T)`']
					]
				},
				code: [
					{
						lang: 'zig',
						title: 'Switch between PostgreSQL, SQLite, and MySQL with the same models',
						code: `// PostgreSQL (or auto-configured from DATABASE_URL)
.db = korent.Database(.{ .host = "127.0.0.1", .database = "app", .username = "postgres", .password = "secret" }),

// Built-in SQLite3 (file or :memory:)
.db = korent.Sqlite("./dev.db"),

// MySQL / MariaDB
.db = korent.Mysql(.{ .host = "127.0.0.1", .port = 3306, .database = "app", .username = "root", .password = "secret" }),`
					}
				],
				callouts: [
					{
						kind: 'tip',
						title: 'Portable defaults across databases',
						body: 'Prefer Zig callable defaults (such as `.default = korent.Uuid.v4`) over dialect-specific SQL functions like `"gen_random_uuid()"` when targeting multiple databases.'
					}
				]
			},
			{
				id: 'models-and-fields',
				heading: 'Defining Models & Field Types',
				paragraphs: [
					'A Korent model is a plain Zig struct with `pub const table_name` and field types from `korent.models`. At compile time, Korent generates `CREATE TABLE IF NOT EXISTS` DDL, validates field constraints, maps JSON serialization, and strips `pub const hidden` columns from default reads.',
					'Fields (`UuidField`, `IntField`, `CharField`, `TextField`, `BoolField`) accept `.default` as either a SQL expression or a Zig generator function like `korent.Uuid.v4`. Callable defaults work portably across PostgreSQL, SQLite, and MySQL, and let you omit defaulted fields in `Model(T).create`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Define User and Post models with portable primary key defaults and relations',
						code: `const korent = @import("korent");
const m = korent.models;

pub const User = struct {
    pub const table_name = "users";
    pub const hidden = &.{"password_hash"};

    id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
    username: m.CharField(.{ .min_len = 3, .max_len = 30, .not_blank = true, .unique = true }),
    email: m.EmailField(.{ .unique = true }),
    password_hash: m.TextField(.{}),
    role: m.CharField(.{ .max_len = 24, .default = "member" }),
    bio: ?[]const u8 = null,
    created_at: m.TimestampField(.{ .auto_now_add = true }),
};

pub const Post = struct {
    pub const table_name = "posts";

    id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
    author_id: m.ForeignKey(User, .{ .on_delete = .cascade, .index = true }),
    title: m.CharField(.{ .max_len = 200 }),
    body: m.TextField(.{}),
    views: m.IntField(.{ .min = 0, .default = 0 }),
    published: m.BoolField(.{ .default = false }),
    created_at: m.TimestampField(.{ .auto_now_add = true }),
};`
					}
				],
				table: {
					headers: ['Field Type', 'SQL Type', 'Supported Options'],
					rows: [
						['`m.UuidField(opts)`', '`UUID`', '`.primary_key`, `.unique`, `.index`, `.default` (SQL expr, e.g. `"gen_random_uuid()"`)'],
						['`m.CharField(opts)`', '`VARCHAR(max_len)`', '`.min_len`, `.max_len`, `.not_blank`, `.alphanumeric`, `.prefix`, `.suffix`, `.primary_key`, `.unique`, `.index`, `.default`'],
						['`m.EmailField(opts)`', '`VARCHAR(255)`', '`.unique`, `.index` (validates email format and emits OpenAPI `format: email`)'],
						['`m.TextField(opts)`', '`TEXT`', '`.primary_key`, `.default`, `.index`'],
						['`m.BoolField(opts)`', '`BOOLEAN`', '`.default` (`bool`), `.index`'],
						['`m.IntField(opts)`', '`SMALLINT` / `INTEGER` / `BIGINT`', '`.min`, `.max`, `.type` (e.g. `u6`, `i16`, `i32`, `i64`), `.primary_key`, `.unique`, `.index`, `.default` (int or SQL expr)'],
						['`m.TimestampField(opts)`', '`TIMESTAMPTZ`', '`.auto_now_add` (`DEFAULT NOW()`), `.index`'],
						['`m.ForeignKey(Parent, opts)`', '`UUID` + `FOREIGN KEY`', '`.ref_column` (default `"id"`), `.on_delete` (`.cascade`, `.set_null`, `.restrict`), `.index`'],
						['Plain Zig types & `?T`', 'Auto-inferred', '`?T` creates a nullable column; Zig defaults (`priority: i32 = 1`) are bound automatically in `create()`']
					]
				},
				callouts: [
					{
						kind: 'tip',
						title: 'Full Model Fields Reference',
						body: 'See [Model Fields Reference](/docs/orm/fields) for complete documentation, options, SQL types, and validation rules for `ChoiceField`, `DecimalField`, `FloatField`, `SlugField`, `UrlField`, `PhoneField`, `DateField`, `JsonField`, `BigIntField`, `SmallIntField`, `PositiveIntField`, and `Blueprint` helpers.'
					},
					{
						kind: 'info',
						title: 'Automatic `hidden` column stripping',
						body: 'Columns listed in `pub const hidden = &.{"password_hash"}` are excluded from the SQL `SELECT` and output struct by default in `Model(T)` and `Query(T)`, preventing accidental credential leaks.'
					}
				]
			},
			{
				id: 'crud-and-projections',
				heading: 'CRUD, Upserts, Hidden Columns & Projections',
				paragraphs: [
					'`korent.Model(T)` generates parameterized SQL at compile time. In `Model(T).create(ctx.db, .{ ... })`, you may omit nullable (`?T`), Zig-defaulted, DB-defaulted (`.default = ...`, including primary keys with `.default`), and `auto_now_add = true` fields.',
					'Use comptime projections (`select`, `excludeFields`, `includeAll`, `korent.Omit`, `korent.Pick`) to read only the columns you need. Trying to `.select(...)` a hidden column fails at compile time unless you explicitly opt in with `.includeAll()`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Create, find, update, delete, upsert, and projections',
						code: `// 1. Create a record (id, role, bio, and created_at all use DB defaults / null)
const user = try korent.Model(User).create(ctx.db, .{
    .username = "ada",
    .email = "ada@example.com",
    .password_hash = hash,
});

// 2. Fetch by primary key or any comptime-checked column (hidden columns omitted)
const by_id = try korent.Model(User).findById(ctx.db, user.id);
const by_email = try korent.Model(User).findBy(ctx.db, .email, "ada@example.com");
const all_users = try korent.Model(User).all(ctx.db);
const total_users = try korent.Model(User).count(ctx.db);

// 3. Opt in to hidden fields (e.g. verify password_hash during login)
const auth_user = try korent.Model(User)
    .includeAll()
    .findBy(ctx.db, .email, "ada@example.com");

// 4. Comptime column projections (only selects listed columns in SQL)
const summaries = try korent.Model(User)
    .select(&.{ .id, .username })
    .all(ctx.db);
const without_bio = try korent.Model(User)
    .excludeFields(&.{ .bio })
    .findById(ctx.db, user.id);

// 5. Partial update by ID (patch struct fields are comptime-checked)
const updated = try korent.Model(User).update(ctx.db, user.id, .{
    .bio = "Systems programmer",
});

// 6. Upsert on conflict columns (ON CONFLICT (email) DO UPDATE SET ...)
const upserted = try korent.Model(User).upsert(ctx.db, full_user, &.{ .email });

// 7. Delete by ID (returns true if a row was deleted)
const deleted = try korent.Model(User).deleteById(ctx.db, user.id);`
					}
				],
				callouts: [
					{
						kind: 'tip',
						title: 'Using `Model(T)` outside HTTP handlers',
						body: 'Every read and write method has a `*WithAllocator` counterpart (for example `createWithAllocator(db, allocator, item)`, `findByIdWithAllocator(db, allocator, id)`) for background workers, CLI commands, and startup hooks.'
					}
				]
			},
			{
				id: 'relations',
				heading: 'Relationships & N+1-Free Batch Loading',
				paragraphs: [
					'You can load related rows directly on `Model(T)` with `hasMany`, `hasManyPaginated`, `hasOne`, and `belongsTo`, or register your models in `korent.ModelRegistry(.{ User, Post })` to infer relation directions and field names automatically from `ForeignKey` declarations.',
					'`Registry.Model(Parent).loadMany(Related, ctx.db, parents)` batch-loads relations for an entire slice of parent records in a **single** `WHERE ... IN (...)` query, eliminating N+1 queries.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Direct relation helpers and N+1-free ModelRegistry batch loading',
						code: `// Option A: Direct relation helpers on Model(T)
const user_posts = try korent.Model(User).hasMany(ctx.db, Post, .author_id, user.id);
const recent_posts = try korent.Model(User).hasManyPaginated(
    ctx.db,
    Post,
    .author_id,
    user.id,
    .{ .limit = 10, .offset = 0 },
);
const author = try korent.Model(Post).belongsTo(ctx.db, User, post.author_id);

// Option B: Compile-time ModelRegistry (infers relation field names automatically)
const Registry = korent.ModelRegistry(.{ User, Post });

// Single parent with nested .posts slice (paginated)
const user_with_posts = try Registry.Model(User).loadWithOptions(
    Post,
    ctx.db,
    user,
    .{ .limit = 20, .offset = 0 },
);

// Batch-load .author on a slice of posts in ONE query (no N+1)
const posts = try korent.Model(Post).all(ctx.db);
const posts_with_authors = try Registry.Model(Post).loadMany(User, ctx.db, posts);`
					}
				]
			},
			{
				id: 'query-builder',
				heading: 'Fluent `Query(T)` Builder, Pagination & Bulk Writes',
				paragraphs: [
					'Initialize a query from `ctx.db` with `try korent.Query(T).fromDatabase(ctx.db)` (or `Query(T).init(db, allocator)`). Chain comptime-checked `.where*()` filters, `.orderBy()`, `.limit()`, and `.offset()`, or pass parameterized `WHERE` clauses to `.fetch()`, `.paginate()`, `.count()`, `.updateWhere()`, and `.deleteWhere()`.'
				],
				table: {
					headers: ['Query Method', 'SQL / Behavior'],
					rows: [
						['`.whereEq(.col, val)` / `.whereNe`', '`WHERE col = $N` / `!= $N` (chained with `AND`, up to 16 filters)'],
						['`.whereGt` / `.whereGte` / `.whereLt` / `.whereLte`', '`>`, `>=`, `<`, `<=` comparisons'],
						['`.whereLike(.col, "%pat%")`', '`WHERE col LIKE $N`'],
						['`.orderBy(.col, .asc | .desc)`', '`ORDER BY col ASC|DESC`'],
						['`.limit(n)` / `.offset(n)`', '`LIMIT n` / `OFFSET n`'],
						['`.all()` / `.first()` / `.countFiltered()`', 'Executes chained `.where*()` / `.whereJson*()` filters'],
						['`.page(page, per_page)`', 'Uses chained `.where*()` filters. Page numbers start at 1 and the result includes items and totals.'],
						['`.paginateAfter(column, direction, cursor, per_page)`', 'Keyset cursor pagination using chained `.where*()` filters in a single query (`items`, `next_cursor`)'],
						['`.update(patch)` / `.delete()`', 'Fluent bulk `UPDATE` / `DELETE` using chained `.where*()` filters (no raw SQL)'],
						['`.fetch(where_sql, args)` / `.paginate(where_sql, ...)` / `.updateWhere(...)` / `.deleteWhere(...)`', 'Raw parameterized `WHERE` escape hatches for complex `OR` / subquery predicates']
					]
				},
				code: [
					{
						lang: 'zig',
						title: 'Typed filters, fluent pagination, and fluent bulk update / delete (no raw SQL)',
						code: `// 1. Chained comptime-checked filters
const q = try korent.Query(Post).fromDatabase(ctx.db);
const top_posts = try q
    .whereEq(.published, true)
    .whereGte(.views, 100)
    .whereLike(.title, "%Zig%")
    .orderBy(.created_at, .desc)
    .limit(10)
    .all();

const first_draft = try q.whereEq(.published, false).first();
const published_count = try q.whereEq(.published, true).countFiltered();

// 2. Fluent 1-indexed pagination (no raw SQL!)
const page = try q
    .whereEq(.published, true)
    .orderBy(.created_at, .desc)
    .page(1, 20);
// page.items, page.total, page.page, page.per_page, page.total_pages

// 3. Fluent bulk update and delete (no raw SQL!)
const published_rows = try q
    .whereEq(.author_id, user.id)
    .whereEq(.published, false)
    .update(.{ .published = true });

const removed_rows = try q
    .whereEq(.published, false)
    .delete();`
					}
				]
			},
			{
				id: 'indexes',
				heading: 'Composite, Partial & Functional Indexes',
				paragraphs: [
					'Add `.index = true` on individual fields, or declare `pub const indexes` on your model struct for composite, unique, partial (`WHERE`), or functional/expression indexes. All column names are checked at compile time.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Declarative indexes on a multi-tenant model',
						code: `pub const WorkspaceDoc = struct {
    pub const table_name = "workspace_docs";
    pub const indexes = &[_]korent.Index{
        .{
            .columns = &.{ "tenant_id", "slug" },
            .unique = true,
            .where = "deleted_at IS NULL",
        },
        .{
            .name = "idx_workspace_docs_lower_title",
            .expressions = &.{ "tenant_id", "LOWER(title)" },
        },
    };

    id: m.UuidField(.{ .primary_key = true, .default = "gen_random_uuid()" }),
    tenant_id: m.UuidField(.{ .index = true }),
    slug: m.CharField(.{ .max_len = 120 }),
    title: m.CharField(.{ .max_len = 200 }),
    priority: m.IntField(.{ .type = i16, .default = 0 }),
    deleted_at: ?m.TimestampField(.{}) = null,
};`
					}
				],
				callouts: [
					{
						kind: 'warning',
						title: 'Explicit `.name` required for expression-only indexes',
						body: 'Indexes with `.columns` auto-generate a name (`idx_<table>_<cols>` or `uq_<table>_<cols>`). Functional indexes with only `.expressions` require an explicit `.name` field.'
					}
				]
			},
			{
				id: 'migrations-and-transactions',
				heading: 'Migrations (`autoMigration` & `Blueprint`) & Transactions',
				paragraphs: [
					'Korent records applied migrations in `_korent_migrations`. On PostgreSQL it also holds `pg_advisory_lock` on a dedicated connection to serialize migration runs. Use `korent.autoMigration(version, name, .{ ModelA, ModelB })` to sync models, or use `korent make:migration create_posts_table` to start a Blueprint migration.',
					'Wrap multi-statement writes in `korent.transaction(db, state, callback)` for automatic commit on success and automatic rollback on any error.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Auto-migrations, imperative Blueprint migrations, and atomic transactions',
						code: `fn addArchivedColumn(s: *korent.Schema) !void {
    try s.alter("posts", struct {
        fn build(bp: *korent.Blueprint) !void {
            _ = (try bp.boolean("archived")).default("false");
        }
    }.build);
    try s.createIndex("posts", "idx_posts_archived", &.{"archived"}, false);
}

fn dropArchivedColumn(s: *korent.Schema) !void {
    try s.dropIndex("idx_posts_archived");
    try s.dropColumn("posts", "archived");
}

// Register in Config:
.migrations = korent.Migrations(.{
    korent.autoMigration(1, "initial_schema", .{ User, Post }),
    korent.Migration{
        .version = 2,
        .name = "add_posts_archived",
        .up = addArchivedColumn,
        .down = dropArchivedColumn,
    },
}),

// Atomic transaction:
const TxPayload = struct { email: []const u8, title: []const u8 };
try korent.transaction(ctx.db.?.database, TxPayload{
    .email = "ada@example.com",
    .title = "Hello",
}, struct {
    fn run(tx: korent.Db, data: TxPayload) !void {
        _ = try korent.Model(User).createWithAllocator(tx, allocator, .{ ... });
        _ = try korent.Model(Post).createWithAllocator(tx, allocator, .{ ... });
        _ = data;
    }
}.run);`
					}
				]
			},
			{
				id: 'sqlite-and-seeding',
				heading: 'Built-in SQLite3 Driver, Seeders & `db:reset`',
				paragraphs: [
					'For zero-Docker local development, single-node apps, and fast integration tests, Korent ships with the official SQLite 3.55.0 amalgamation built right in. Point `Config.db` at `korent.Sqlite("./dev.db")` or a `sqlite://` URL (`sqlite://:memory:` for ephemeral test databases) and use the exact same `Model(T)`, `Query(T)`, `autoMigration`, and `transaction` APIs.',
					'Register named database seeders with `Config.seeders = korent.Seeders(.{ ... })` and run them via `zig build run -- seed [name]` or reset + re-migrate + re-seed in one command with `zig build run -- db:reset --seed`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'SQLite3 + declarative seeders',
						code: `fn seedAdmin(io: std.Io, allocator: std.mem.Allocator, db: korent.Db) !void {
    const hash = try korent.password.hash(allocator, io, "AdminPass123");
    _ = try korent.Model(User).createWithAllocator(db, allocator, .{
        .id = korent.Uuid.v4(io),
        .username = "admin",
        .email = "admin@example.com",
        .password_hash = hash,
    });
}

var app = korent.Korent(.{
    // Zero-Docker local SQLite (or swap to postgres:// in production):
    .db = korent.Sqlite("./dev.db"),
    .migrations = korent.Migrations(.{
        korent.autoMigration(1, "init_schema", .{ User, Post }),
    }),
    .seeders = korent.Seeders(.{
        korent.Seed("admin", seedAdmin),
    }),
});`
					},
					{
						lang: 'bash',
						title: 'Seed and reset commands',
						code: `zig build run -- seed           # Run all registered seeders
zig build run -- seed admin     # Run a single named seeder
zig build run -- db:reset       # Roll back and re-apply all migrations
zig build run -- db:reset --seed`
					}
				]
			},
			{
				id: 'raw-sql',
				heading: 'Raw SQL (`db.exec`, `queryOne`, `queryAll` & `acquire`)',
				paragraphs: [
					'Whenever you need CTEs, window functions, `JOIN` aggregations, or custom SQL outside `Model(T)` / `Query(T)`, call `korent.Db` (`ctx.db.?.database`) directly. The same parameterized API (`exec`, `queryOne`, `queryAll`, `begin`/`commit`/`rollback`, `acquire`) works across PostgreSQL, SQLite3, and MySQL.',
					'Bind parameters safely with `korent.DbValue.from(val)` and decode typed columns from `korent.DbRow` using `row.get(T, col_index, ctx.arena)` (including nullable `?T` and `korent.Uuid`). Use `db.acquire()` + `defer session.release()` to pin a single pooled connection for session-scoped statements such as PostgreSQL `pg_advisory_lock`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Run parameterized raw SQL aggregations and updates across Postgres, SQLite, or MySQL',
						code: `const AuthorStats = struct {
    author_id: korent.Uuid,
    post_count: i64,
    total_views: i64,
};

fn topAuthors(ctx: *korent.Context) ![]AuthorStats {
    const db = (ctx.db orelse return error.DatabaseNotConfigured).database;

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

// Execute a raw statement and inspect affected rows:
const updated = try db.exec(
    "UPDATE posts SET views = views + $1 WHERE id = $2",
    &.{ korent.DbValue.from(@as(i64, 1)), korent.DbValue.from(post_id) },
);`
					}
				],
				table: {
					headers: ['Method', 'Signature', 'Purpose'],
					rows: [
						['`db.exec`', '(sql, params) !usize', 'Runs `INSERT`/`UPDATE`/`DELETE`/DDL and returns affected row count.'],
						['`db.queryOne`', '(allocator, sql, params) !?DbRow', 'Returns the first matching row or `null`.'],
						['`db.queryAll`', '(allocator, sql, params) ![]DbRow', 'Returns all matching rows allocated in `allocator`.'],
						['`row.get`', '(T, col_idx, allocator) !T', 'Decodes column `col_idx` into `T` (`i64`, `bool`, `[]const u8`, `Uuid`, `?T`, etc.).'],
						['`db.acquire`', '() !Acquired', 'Pins a dedicated pooled connection (call `defer session.release()`).']
					]
				}
			}
		]
	},
	{
		slug: 'orm/fields',
		parentSlug: 'orm',
		title: 'Model Fields Reference',
		group: 'Data & Authentication',
		description:
			'Choose a model field by its Zig type, validation rules, and SQL column type. The guide also covers columns declared with `Blueprint`.',
		sections: [
			{
				id: 'overview',
				heading: 'How Model Fields Work',
				paragraphs: [
					'Every field in `korent.models` (commonly aliased as `const m = korent.models;`) is a comptime-generated Zig struct wrapping `.value`. Defining your schema with `korent.models` gives you four things from a single declaration:',
					'1. **Comptime DDL**: `Schema.sync(Model)` and `korent.autoMigration(...)` emit `CREATE TABLE` SQL with column types, `NOT NULL`, `PRIMARY KEY`, `UNIQUE`, `DEFAULT`, `CHECK`, `FOREIGN KEY`, and B-tree indexes.\n2. **Runtime validation**: Validated fields implement `validate()` and work automatically with `korent.validation.validateStruct`.\n3. **JSON & OpenAPI / TS / Valibot**: Every field implements `jsonParse` / `jsonStringify` and exposes OpenAPI types, formats, bounds, and `enum` choices.\n4. **Portable defaults**: Most fields accept `.default` as either a SQL value/expression OR a Zig generator function (such as `korent.Uuid.v4`), letting you omit defaulted fields in `Model(T).create(...)`.'
				],
				table: {
					headers: ['Common Option', 'Effect in SQL & ORM'],
					rows: [
						['`.primary_key = true`', 'Emits `PRIMARY KEY` (supported on `UuidField`, `CharField`, `TextField`, `IntField`, `BigIntField`, `SmallIntField`, `SlugField`, `ChoiceField`)'],
						['`.unique = true`', 'Emits `UNIQUE` constraint on the column'],
						['`.index = true`', 'Creates `idx_<table>_<col>` automatically during `Schema.sync`'],
						['`.default = ...`', 'Emits SQL `DEFAULT ...` or runs a Zig generator function at `create()` time; field becomes optional in `Model(T).create`'],
						['`?m.<Field>(...) = null`', 'Makes the column nullable (omits `NOT NULL`) and optional in `Model(T).create`'],
						['`pub const hidden = &.{...}`', 'Strips listed columns from default `SELECT` queries unless `.includeAll()` is called']
					]
				}
			},
			{
				id: 'choice-fields',
				heading: 'Choice & Enumerated Fields (`ChoiceField` / `ChoicesField`)',
				paragraphs: [
					'`m.ChoiceField(choices, opts)` (and its alias `m.ChoicesField`) restricts a column to a compile-time list of allowed string values. Korent automatically sizes `VARCHAR(N)` to fit the longest choice, verifies at compile time that any string `.default` is in `choices`, emits a SQL `CHECK (col IN (...))` constraint, and validates values at runtime.',
					'Because `ChoiceField` exposes `allowed_choices`, OpenAPI emits `enum`, `gen:ts` emits a TypeScript string union (`"draft" | "published" | "archived"`), and `gen:valibot` emits `v.picklist([...])`.'
				],
				table: {
					headers: ['Field', 'SQL Type & Constraint', 'Options'],
					rows: [
						[
							'`m.ChoiceField(choices, opts)` / `m.ChoicesField`',
							'`VARCHAR(N)` + `CHECK (col IN (...))`',
							'`.max_len` (auto-sized to longest choice), `.default` (checked at comptime against `choices`, or Zig fn), `.primary_key`, `.unique`, `.index`'
						]
					]
				},
				code: [
					{
						lang: 'zig',
						title: 'Define enumerated status and plan fields with SQL CHECK constraints',
						code: `const korent = @import("korent");
const m = korent.models;

pub const Article = struct {
    pub const table_name = "articles";

    id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
    status: m.ChoiceField(
        &.{ "draft", "published", "archived" },
        .{ .default = "draft", .index = true },
    ),
    visibility: m.ChoicesField(
        &.{ "public", "unlisted", "private" },
        .{ .default = "public" },
    ),
};
// Generated DDL includes:
//   status VARCHAR(9) NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'published', 'archived'))
//   visibility VARCHAR(8) NOT NULL DEFAULT 'public' CHECK (visibility IN ('public', 'unlisted', 'private'))`
					}
				],
				callouts: [
					{
						kind: 'check',
						title: 'Compile-time safety on defaults',
						body: 'Passing `.default = "publshed"` (a typo not in `choices`) fails at compile time with `@compileError`, catching mistakes before your code even runs.'
					}
				]
			},
			{
				id: 'string-fields',
				heading: 'String & Formatted Text Fields',
				paragraphs: [
					'Use `CharField` for bounded strings, `TextField` for unbounded long-form content, and specialized string fields (`EmailField`, `SlugField`, `UrlField`, `PhoneField`) when you want built-in format validation and OpenAPI metadata.'
				],
				table: {
					headers: ['Field Type', 'SQL Type', 'Validation & Options'],
					rows: [
						['`m.CharField(opts)`', '`VARCHAR(max_len)` (default `255`)', '`.min_len`, `.max_len`, `.not_blank`, `.alphanumeric`, `.prefix`, `.suffix`, `.primary_key`, `.unique`, `.index`, `.default`'],
						['`m.TextField(opts)`', '`TEXT`', 'Unbounded text; `.primary_key`, `.index`, `.default`'],
						['`m.EmailField(opts)`', '`VARCHAR(255)`', 'Validates `local@domain.tld` (max 254 bytes), OpenAPI `format: "email"`; `.unique`, `.index`'],
						['`m.SlugField(opts)`', '`VARCHAR(max_len)` (default `100`)', 'Lowercase `a-z`, `0-9`, `-` (no leading/trailing hyphen); `.min_len`, `.max_len`, `.primary_key`, `.unique`, `.index`, `.default`'],
						['`m.UrlField(opts)`', '`VARCHAR(max_len)` (default `2048`)', 'Requires `http://` or `https://` + valid host, OpenAPI `format: "uri"`; `.max_len`, `.unique`, `.index`, `.default`'],
						['`m.PhoneField(opts)`', '`VARCHAR(20)`', 'Accepts 7 to 15 digits with an optional leading `+`, spaces, hyphens, and parentheses. Supports `.unique`, `.index`, and `.default`.']
					]
				},
				code: [
					{
						lang: 'zig',
						title: 'Profile model using formatted string fields',
						code: `pub const Organization = struct {
    pub const table_name = "organizations";

    id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
    name: m.CharField(.{ .min_len = 2, .max_len = 120, .not_blank = true }),
    slug: m.SlugField(.{ .max_len = 80, .unique = true }),
    contact_email: m.EmailField(.{ .unique = true }),
    website: ?m.UrlField(.{}) = null,
    support_phone: ?m.PhoneField(.{}) = null,
    description: ?m.TextField(.{}) = null,
};`
					}
				]
			},
			{
				id: 'numeric-fields',
				heading: 'Numeric & Monetary Fields',
				paragraphs: [
					'Korent provides bounded integers (`IntField`, `BigIntField`, `SmallIntField`, `PositiveIntField`), floating-point numbers (`FloatField`), and fixed-precision `DecimalField` (`NUMERIC(precision, scale)`) for currency and financial amounts without floating-point rounding drift.'
				],
				table: {
					headers: ['Field Type', 'Zig ValueType', 'SQL Type', 'Options'],
					rows: [
						['`m.IntField(opts)`', '`i32` (or `.type = u6`/`i16`/`i64`)', '`SMALLINT` / `INTEGER` / `BIGINT`', '`.type`, `.min`, `.max`, `.primary_key`, `.unique`, `.index`, `.default`'],
						['`m.BigIntField(opts)`', '`i64`', '`BIGINT`', '`.min`, `.max`, `.primary_key`, `.unique`, `.index`, `.default`'],
						['`m.SmallIntField(opts)`', '`i16`', '`SMALLINT`', '`.min`, `.max`, `.primary_key`, `.unique`, `.index`, `.default`'],
						['`m.PositiveIntField(opts)`', '`i32` (or `.type`)', '`INTEGER` (with `min = 0`)', '`.type`, `.max`, `.unique`, `.index`, `.default`'],
						['`m.FloatField(opts)`', '`f64` (or `.type = f32`)', '`DOUBLE PRECISION` / `REAL`', '`.type`, `.min`, `.max`, `.unique`, `.index`, `.default` (rejects `NaN`/`Inf`)'],
						['`m.DecimalField(opts)`', '`[]const u8` (exact decimal string)', '`NUMERIC(precision, scale)`', '`.precision` (default `10`), `.scale` (default `2`), `.unique`, `.index`, `.default` (e.g. `"0.00"`)']
					]
				},
				code: [
					{
						lang: 'zig',
						title: 'E-commerce Product model with DecimalField, FloatField, and integer shorthands',
						code: `pub const Product = struct {
    pub const table_name = "products";

    id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
    price: m.DecimalField(.{ .precision = 10, .scale = 2, .default = "0.00" }),
    rating: m.FloatField(.{ .min = 0.0, .max = 5.0, .default = 0.0 }),
    stock: m.PositiveIntField(.{ .default = 0 }),
    views: m.BigIntField(.{ .default = 0 }),
    sort_order: m.SmallIntField(.{ .default = 0 }),
};`
					}
				],
				callouts: [
					{
						kind: 'tip',
						title: 'Why `DecimalField` uses `[]const u8`',
						body: 'Storing exact decimal strings (like `"19.99"`) avoids binary floating-point rounding bugs (`0.1 + 0.2 = 0.30000000000000004`) in JSON APIs and databases. `DecimalField.validate()` verifies sign, digits, `.scale`, and total `.precision` automatically.'
					}
				]
			},
			{
				id: 'booleans-dates-json',
				heading: 'Booleans, Dates, Timestamps & JSON',
				paragraphs: [
					'Store flags with `BoolField`, calendar dates with `DateField`, UTC timestamps with `TimestampField`, and arbitrary structured JSON documents with `JsonField`.'
				],
				table: {
					headers: ['Field Type', 'Zig ValueType', 'SQL Type', 'Options & Notes'],
					rows: [
						['`m.BoolField(opts)`', '`bool`', '`BOOLEAN`', '`.default` (`bool` or Zig fn), `.index`'],
						['`m.DateField(opts)`', '`[]const u8` (`YYYY-MM-DD`)', '`DATE`', 'Gregorian calendar & leap-year checks, OpenAPI `format: "date"`; `.unique`, `.index`, `.default` (`"CURRENT_DATE"`, date string, or Zig fn)'],
						['`m.TimestampField(opts)`', '`i64` (Unix epoch)', '`TIMESTAMPTZ`', '`.auto_now_add = true` emits `DEFAULT NOW()`, `.index`'],
						['`m.JsonField(opts)`', '`[]const u8` (raw JSON)', '`JSONB`', 'Validates JSON syntax via `std.json.Scanner`; `.default` (e.g. `"{}"`), `.index`']
					]
				},
				code: [
					{
						lang: 'zig',
						title: 'Event model with BoolField, DateField, TimestampField, and JsonField',
						code: `pub const Event = struct {
    pub const table_name = "events";

    id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
    is_public: m.BoolField(.{ .default = true, .index = true }),
    event_date: m.DateField(.{ .index = true }),
    metadata: m.JsonField(.{ .default = "{}" }),
    created_at: m.TimestampField(.{ .auto_now_add = true }),
};`
					},
					{
						lang: 'zig',
						title: 'Filter nested JSON object keys and array elements across Postgres, SQLite, and MySQL',
						code: `const q = try korent.Query(Event).fromDatabase(ctx.db);
const events = try q
    .whereJsonEq(.metadata, "address.city", "Lagos")
    .whereJsonGte(.metadata, "score", 80)
    .whereJsonEq(.metadata, "tags.0", "zig")
    .whereJsonEq(.metadata, "featured", true)
    .whereJsonLike(.metadata, "category", "%conf%")
    .whereJsonExists(.metadata, "verified")
    .all();`
					}
				],
				callouts: [
					{
						kind: 'tip',
						title: 'Cross-database JSON path filtering',
						body: '`whereJsonEq`, `whereJsonNe`, `whereJsonGt`, `whereJsonGte`, `whereJsonLt`, `whereJsonLte`, `whereJsonLike`, and `whereJsonExists` validate dot-separated paths (`[A-Za-z0-9_-]`) to prevent SQL injection and automatically emit PostgreSQL `->>` / `#>>` (with `CAST` for numbers/booleans), SQLite `json_extract`, or MySQL `JSON_EXTRACT` / `JSON_UNQUOTE`.'
					}
				]
			},
			{
				id: 'identifiers-and-relations',
				heading: 'UUIDs & Foreign Keys',
				paragraphs: [
					'Use `UuidField` for RFC 4122 UUID primary keys and `ForeignKey(ParentModel, opts)` to declare typed foreign-key constraints that also power `ModelRegistry` N+1-free batch loading.'
				],
				table: {
					headers: ['Field Type', 'Zig ValueType', 'SQL Type', 'Options'],
					rows: [
						['`m.UuidField(opts)`', '`korent.Uuid`', '`UUID`', '`.primary_key`, `.unique`, `.index`, `.default` (`korent.Uuid.v4` or SQL expr like `"gen_random_uuid()"`)'],
						['`m.ForeignKey(Parent, opts)`', '`korent.Uuid`', '`UUID` + `FOREIGN KEY (...) REFERENCES ...`', '`.ref_column` (default `"id"`), `.on_delete` (`.cascade`, `.set_null`, `.restrict`, or `null`), `.index`']
					]
				}
			},
			{
				id: 'blueprint-columns',
				heading: 'Imperative `Blueprint` Column Methods',
				paragraphs: [
					'When writing manual migrations with `s.create("table", ...)` or `s.alter("table", ...)`, `korent.Blueprint` provides matching column builders and chainable modifiers (`.primary()`, `.unique()`, `.nullable()`, `.default(expr)`, `.check(expr)`).'
				],
				table: {
					headers: ['Blueprint Method', 'SQL Type / Constraint'],
					rows: [
						['`bp.uuid(name)`', '`UUID`'],
						['`bp.string(name, max_len)`', '`VARCHAR(max_len)`'],
						['`bp.text(name)`', '`TEXT`'],
						['`bp.choice(name, &.{ ... })`', '`VARCHAR(N) CHECK (name IN (...))`'],
						['`bp.integer(name)` / `bp.bigInt(name)` / `bp.smallInt(name)`', '`INTEGER` / `BIGINT` / `SMALLINT`'],
						['`bp.float(name)`', '`DOUBLE PRECISION`'],
						['`bp.decimal(name, precision, scale)`', '`NUMERIC(precision, scale)`'],
						['`bp.boolean(name)`', '`BOOLEAN`'],
						['`bp.date(name)` / `bp.timestamp(name)` / `bp.timestamps()`', '`DATE` / `TIMESTAMPTZ` / `created_at` + `updated_at`'],
						['`bp.json(name)`', '`JSONB`'],
						['`bp.foreign(col).references("id").on("users").onDelete(.cascade)`', '`FOREIGN KEY (col) REFERENCES users(id) ON DELETE CASCADE`']
					]
				},
				code: [
					{
						lang: 'zig',
						title: 'Create an orders table with Blueprint choice, decimal, date, and json columns',
						code: `fn up(s: *korent.Schema) !void {
    try s.create("orders", struct {
        fn build(bp: *korent.Blueprint) !void {
            _ = (try bp.uuid("id")).primary();
            _ = (try bp.choice("status", &.{ "pending", "paid", "failed" })).default("'pending'");
            _ = (try bp.decimal("total", 12, 2)).default("0.00");
            _ = try bp.float("tax_rate");
            _ = try bp.date("ordered_on");
            _ = (try bp.json("payload")).default("'{}'");
            _ = (try bp.smallInt("attempts")).default("0");
            try bp.timestamps();
        }
    }.build);
}`
					}
				]
			}
		]
	},
	{
		slug: 'auth',
		title: 'Authentication & OAuth2',
		group: 'Data & Authentication',
		description:
			'Hash passwords with Argon2id, issue HS256 JWTs or HttpOnly session cookies, guard routes with `AuthUser`/`RequireRole`/`CurrentUser(User)`, revoke tokens via Redis, and add Google/GitHub OAuth2 PKCE.',
		sections: [
			{
				id: 'auth-config',
				heading: 'Configure Authentication',
				paragraphs: [
					'Enable `Config.auth = korent.Auth(.{ ... })` with a random secret of **at least 32 bytes** (enforced at startup). By default, Korent accepts tokens from **either** the `Authorization: Bearer <token>` header or the `korent_session` HttpOnly cookie.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Generate a strong JWT_SECRET',
						code: `openssl rand -base64 48`
					},
					{
						lang: 'zig',
						title: 'Enable Auth in Config',
						code: `.auth = korent.Auth(.{
    .jwt_secret = env.get("JWT_SECRET", ""),
    .token_ttl_seconds = 3600,
    .refresh_ttl_seconds = 60 * 60 * 24 * 7,
    .cookie_name = "korent_session", // Set to null for Bearer-only APIs
    .cookie_same_site = .lax,
}),`
					}
				],
				table: {
					headers: ['`AuthConfig` Field', 'Default', 'Description'],
					rows: [
						['`jwt_secret`', 'Required (≥32 bytes)', 'HS256 signing key. Startup fails with `WeakJwtSecret` if shorter.'],
						['`token_ttl_seconds`', '`3600`', 'Access token lifetime in seconds (1 hour).'],
						['`refresh_ttl_seconds`', '`604800`', 'Refresh token lifetime in seconds (7 days).'],
						['`cookie_name`', `\`"korent_session"\``, 'Cookie checked by auth extractors; set `null` for Bearer-only.'],
						['`refresh_cookie_name`', `\`"korent_refresh"\``, 'Cookie used by `setRefreshCookie` / `verifyRefreshCookie`.'],
						['`cookie_secure`', '`null` (auto)', '`true` in production, `false` when `Config.debug == true`.'],
						['`cookie_same_site`', '`.lax`', '`.strict`, `.lax`, or `.none`.']
					]
				}
			},
			{
				id: 'passwords-and-jwt',
				heading: 'Argon2id Passwords & JWT Tokens',
				paragraphs: [
					'Use `korent.password.hash` and `korent.password.verify` for memory-hard Argon2id password hashing, and `ctx.signToken` / `ctx.setAuthCookies` to issue tokens.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Register and login handlers',
						code: `// Hash a password on signup
const hash = try korent.password.hash(ctx.arena, ctx.io, input.password.value);

// Verify on login (encoded_hash first, plaintext password second)
const valid = korent.password.verify(ctx.arena, ctx.io, user.password_hash, input.password.value);
if (!valid) return ctx.unauthorized("Invalid email or password");

var id_buf: [36]u8 = undefined;
const sub = user.id.toString(&id_buf);

// Option A: Return Bearer JWT (mobile / SPA token auth)
const token = try ctx.signToken(sub, user.role);
try ctx.ok(.{ .access_token = token, .token_type = "bearer" });

// Option B: Issue HttpOnly session + refresh cookies (browser apps)
_ = try ctx.setAuthCookies(sub, user.role);`
					}
				],
				table: {
					headers: ['`korent.jwt` / `korent.password` Function', 'Purpose'],
					rows: [
						['`password.hash(alloc, io, raw)`', 'Hashes password with Argon2id (salted, PHC-encoded).'],
						['`password.verify(alloc, io, encoded, raw)`', 'Constant-time Argon2id verification returning `bool`.'],
						['`jwt.sign` / `jwt.signPayload`', 'Signs `jwt.Claims` or any custom struct with HS256.'],
						['`jwt.signForUser` / `signForUserWithPermissions`', 'Signs access JWT with `sub`, `role`, `jti`, `exp`, and optional permissions.'],
						['`jwt.signRefreshToken` / `signRefreshTokenWithPermissions`', 'Signs refresh JWT (`token_type = "refresh"`).'],
						['`jwt.verify(alloc, io, secret, token)` / `verifyAt`', 'Verifies HS256 signature and expiration, returning `jwt.Claims`.'],
						['`jwt.revoke(alloc, rc, jti, ttl)` / `isRevoked`', 'Stores and checks revoked token JTIs in Redis.']
					]
				}
			},
			{
				id: 'auth-extractors',
				heading: 'Auth Extractors, Roles, Permissions & Revocation',
				paragraphs: [
					'Protect any route simply by adding an auth extractor to the handler parameters. Korent verifies the JWT signature, checks expiration and Redis revocation status, returns `401`/`403` automatically, and adds a lock icon in `/docs`.'
				],
				table: {
					headers: ['Extractor', 'Requirement', 'What You Receive'],
					rows: [
						['`korent.AuthUser`', 'Valid JWT (Bearer or cookie)', '`user.sub`, `user.role`, `user.jti`, `user.permissions`'],
						['`korent.RequireRole("admin")`', 'Valid JWT with matching role', 'Same claims; returns `403 Forbidden` if role differs'],
						['`korent.RequirePermission("billing:write")`', 'Valid JWT containing permission', 'Same claims; returns `403 Forbidden` if missing'],
						['`korent.CurrentUser(User)`', 'Valid JWT + DB row exists', 'Full loaded `User` model from `ctx.db` (and auto-injected into Kora templates)']
					]
				},
				code: [
					{
						lang: 'zig',
						title: 'Role guards, CurrentUser(User), and Redis logout revocation',
						code: `fn getProfile(_: *korent.Context, current: korent.CurrentUser(User)) !User {
    return current.data;
}

fn adminStats(ctx: *korent.Context, _: korent.RequireRole("admin")) !void {
    try ctx.ok(.{ .active_users = 1280 });
}

fn logout(ctx: *korent.Context, user: korent.AuthUser) !void {
    // Revoke token JTI in Redis until its expiration
    if (user.jti) |jti| {
        try ctx.revokeToken(jti, 3600);
    }
    try ctx.clearAuthCookies();
    ctx.noContent();
}`
					}
				]
			},
			{
				id: 'oauth2-pkce',
				heading: 'OAuth2 / OIDC PKCE (Google, GitHub & Custom)',
				paragraphs: [
					'Korent builds the authorization URL and exchanges the code. This example then fetches the account subject from Google UserInfo over HTTPS. Register the exact callback URL and supply the Google credentials from your app configuration. Implement `findOrCreateGoogleUser` in your account service. Use the Google subject to find the account and get its role from your own database. If your app uses ID tokens, see the [Google ID token validation guide](https://developers.google.com/identity/openid-connect/openid-connect#validatinganidtoken).'
				],
				code: [
					{
						lang: 'zig',
						title: 'Start Google login and exchange the callback code',
						code: `const oauth2 = korent.oauth2;
const CallbackQuery = struct {
    state: []const u8,
    code: ?[]const u8 = null,
};
const GoogleProfile = struct { sub: []const u8 };
const callback_url = "https://api.example.com/auth/google/callback";
const callback_path = "/auth/google/callback";

fn googleStart(ctx: *korent.Context) !void {
    const pkce = oauth2.generatePkce(ctx.io);
    const state = oauth2.generateState(ctx.io);

    try ctx.setCookie("oauth_state", &state, .{ .path = callback_path, .max_age = 600, .secure = true });
    try ctx.setCookie("oauth_verifier", &pkce.verifier, .{ .path = callback_path, .max_age = 600, .secure = true });

    const url = try oauth2.authorizationUrl(ctx.arena, oauth2.google, .{
        .client_id = google_client_id,
        .redirect_uri = callback_url,
        .state = &state,
        .code_challenge = &pkce.challenge,
    });
    ctx.redirect(url);
}

fn googleCallback(ctx: *korent.Context, q: korent.QueryParams(CallbackQuery)) !void {
    const expected_state = ctx.cookie("oauth_state") orelse return ctx.badRequest("Missing state");
    const verifier = ctx.cookie("oauth_verifier") orelse return ctx.badRequest("Missing verifier");
    const input = q.unwrap();
    if (!std.mem.eql(u8, expected_state, input.state)) {
        return ctx.unauthorized("Invalid OAuth state");
    }
    try ctx.clearCookieOpts("oauth_state", .{ .path = callback_path, .secure = true });
    try ctx.clearCookieOpts("oauth_verifier", .{ .path = callback_path, .secure = true });
    const code = input.code orelse return ctx.badRequest("Google did not return a code");

    const token_res = try oauth2.exchangeCode(ctx.arena, ctx.io, oauth2.google, .{
        .client_id = google_client_id,
        .client_secret = google_client_secret,
        .redirect_uri = callback_url,
        .code = code,
        .code_verifier = verifier,
    });
    const google = ctx.http().withBearer(token_res.access_token);
    const response = try google.get(oauth2.google.userinfo_url.?, .{});
    if (!response.isOk()) return ctx.unauthorized("Could not verify the Google account");
    const profile = try response.json(GoogleProfile, ctx.arena);
    if (profile.sub.len == 0) return ctx.unauthorized("Missing Google account subject");

    const user = try findOrCreateGoogleUser(ctx, profile.sub);
    _ = try ctx.setAuthCookies(user.id, user.role);
    ctx.redirectSeeOther("/dashboard");
}`
					}
				]
			},
			{
				id: 'server-sessions',
				heading: 'Server-Side Sessions (`ctx.session()`) & CSRF Tokens',
				paragraphs: [
					'Configure `Config.cache` before using `ctx.session()`. Use `MemoryCache` for sessions local to one process or a shared Redis cache for sessions across application instances.',
					'Every session automatically generates a cryptographically random `csrf_token` and injects it into Kora templates so `{! csrf_field() !}` and `{csrf_token()}` work out of the box.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Login, CSRF verification, and logout with ctx.session()',
						code: `fn showForm(ctx: *korent.Context) !void {
    var sess = try ctx.session();
    try sess.save();
    // Renders <input type="hidden" name="_csrf" value="..."> via {! csrf_field() !}
    try ctx.render("settings.html", .{});
}

fn saveSettings(ctx: *korent.Context, form: korent.Form(SettingsForm)) !void {
    var sess = try ctx.session();
    if (!sess.verifyCsrf(form.data._csrf)) return ctx.forbidden("Invalid CSRF token");

    try sess.set("theme", form.data.theme);
    try sess.save();
    ctx.redirectSeeOther("/settings");
}

fn logoutSession(ctx: *korent.Context) !void {
    var sess = try ctx.session();
    try sess.destroy(); // Deletes from cache + clears korent_sid cookie
    ctx.redirectSeeOther("/login");
}`
					}
				]
			}
		]
	}
];

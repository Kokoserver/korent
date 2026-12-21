const std = @import("std");
const korent = @import("korent");
const m = korent.models;

test "Model generates full CRUD comptime SQL queries" {
    const User = struct {
        pub const table_name = "users";
        id: korent.Uuid,
        username: []const u8,
        email: []const u8,
    };

    const UserModel = korent.Model(User);
    try std.testing.expectEqualStrings(
        "SELECT id, username, email FROM users WHERE id = $1 LIMIT 1",
        UserModel.sql.select_by_id,
    );
    try std.testing.expectEqualStrings(
        "INSERT INTO users (id, username, email) VALUES ($1, $2, $3) RETURNING id, username, email",
        UserModel.sql.insert,
    );
    try std.testing.expectEqualStrings(
        "SELECT id, username, email FROM users WHERE email = $1 LIMIT 1",
        UserModel.findBySql(.email),
    );
    try std.testing.expectEqualStrings(
        "UPDATE users SET username = $1 WHERE id = $2 RETURNING id, username, email",
        UserModel.updateSql(struct { username: []const u8 }),
    );
    try std.testing.expectEqualStrings(
        "SELECT COUNT(*) FROM users",
        UserModel.sql.count,
    );
}

test "Model.exclude and Model.select omit unwanted columns from SQL and output struct" {
    const User = struct {
        pub const table_name = "users";
        pub const hidden = &.{"password_hash"};
        id: korent.Uuid,
        username: []const u8,
        email: []const u8,
        password_hash: []const u8,
    };

    const DefaultUserQuery = korent.Model(User);
    try std.testing.expectEqualStrings(
        "SELECT id, username, email FROM users WHERE id = $1 LIMIT 1",
        DefaultUserQuery.sql.select_by_id,
    );
    try std.testing.expect(!@hasField(DefaultUserQuery.Output, "password_hash"));

    const PublicUserQuery = korent.Model(User).exclude();
    try std.testing.expectEqualStrings(
        "SELECT id, username, email FROM users WHERE id = $1 LIMIT 1",
        PublicUserQuery.sql.select_by_id,
    );
    try std.testing.expect(!@hasField(PublicUserQuery.Output, "password_hash"));
    try std.testing.expect(@hasField(PublicUserQuery.Output, "username"));

    const ExplicitProjection = korent.Model(User).excludeFields(&.{.email});
    try std.testing.expectEqualStrings(
        "SELECT id, username FROM users WHERE id = $1 LIMIT 1",
        ExplicitProjection.sql.select_by_id,
    );

    const FullUserQuery = korent.Model(User).includeAll();
    try std.testing.expectEqualStrings(
        "SELECT id, username, email, password_hash FROM users WHERE id = $1 LIMIT 1",
        FullUserQuery.sql.select_by_id,
    );
    try std.testing.expect(@hasField(FullUserQuery.Output, "password_hash"));

    const SecretQuery = FullUserQuery.select(&.{.password_hash});
    try std.testing.expectEqualStrings("SELECT password_hash FROM users", SecretQuery.sql.select_all);

    const FullExplicitProjection = FullUserQuery.excludeFields(&.{.email});
    try std.testing.expectEqualStrings(
        "SELECT id, username, password_hash FROM users WHERE id = $1 LIMIT 1",
        FullExplicitProjection.sql.select_by_id,
    );

    const SlimUserQuery = korent.Model(User).select(&.{ .id, .username });
    try std.testing.expectEqualStrings(
        "SELECT id, username FROM users",
        SlimUserQuery.sql.select_all,
    );
    try std.testing.expect(!@hasField(SlimUserQuery.Output, "email"));
    try std.testing.expect(!@hasField(SlimUserQuery.Output, "password_hash"));
}

test "Query builds parameterized SELECT with ORDER BY, LIMIT, OFFSET" {
    const allocator = std.testing.allocator;
    const User = struct {
        pub const table_name = "users";
        id: i64,
        username: []const u8,
        is_active: bool,
    };

    const q = (korent.Query(User){ .allocator = allocator })
        .orderBy(.username, .desc)
        .limit(20)
        .offset(40);

    const sql = try q.buildSql("is_active = $1");
    defer allocator.free(sql);

    try std.testing.expectEqualStrings(
        "SELECT id, username, is_active FROM users WHERE is_active = $1 ORDER BY username DESC LIMIT 20 OFFSET 40",
        sql,
    );
}

test "Query.exclude and Query.select build projected SQL and COUNT SQL" {
    const allocator = std.testing.allocator;
    const User = struct {
        pub const table_name = "users";
        pub const hidden = &.{"password_hash"};
        id: i64,
        username: []const u8,
        password_hash: []const u8,
    };

    const q = (korent.Query(User).exclude(){ .allocator = allocator })
        .orderBy(.username, .asc)
        .limit(10);
    const sql = try q.buildSql("id > $1");
    defer allocator.free(sql);
    try std.testing.expectEqualStrings(
        "SELECT id, username FROM users WHERE id > $1 ORDER BY username ASC LIMIT 10",
        sql,
    );

    const count_sql = try q.buildCountSql("id > $1");
    defer allocator.free(count_sql);
    try std.testing.expectEqualStrings("SELECT COUNT(*) FROM users WHERE id > $1", count_sql);

    const default_query = (korent.Query(User){ .allocator = allocator });
    const default_sql = try default_query.buildSql(null);
    defer allocator.free(default_sql);
    try std.testing.expectEqualStrings("SELECT id, username FROM users", default_sql);
    try std.testing.expect(!@hasField(korent.Query(User).Output, "password_hash"));

    const full_query = (korent.Query(User).includeAll(){ .allocator = allocator });
    const full_sql = try full_query.buildSql(null);
    defer allocator.free(full_sql);
    try std.testing.expectEqualStrings("SELECT id, username, password_hash FROM users", full_sql);
    try std.testing.expect(@hasField(@TypeOf(full_query).Output, "password_hash"));
}

test "Django-style declarative models auto-generate CREATE TABLE DDL at comptime" {
    const User = struct {
        pub const table_name = "users";

        id: m.UuidField(.{ .primary_key = true }),
        username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
        email: m.EmailField(.{ .unique = true }),
        bio: ?m.TextField(.{}),
        is_active: m.BoolField(.{ .default = true }),
        created_at: m.TimestampField(.{ .auto_now_add = true }),
    };

    const Post = struct {
        pub const table_name = "posts";

        id: m.UuidField(.{ .primary_key = true }),
        user_id: m.ForeignKey(User, .{ .on_delete = .cascade }),
        title: m.CharField(.{ .max_len = 200 }),
    };

    const expected_users =
        \\CREATE TABLE IF NOT EXISTS users (
        \\    id UUID PRIMARY KEY,
        \\    username VARCHAR(30) NOT NULL UNIQUE,
        \\    email VARCHAR(255) NOT NULL UNIQUE,
        \\    bio TEXT,
        \\    is_active BOOLEAN NOT NULL DEFAULT true,
        \\    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
        \\);
    ;
    try std.testing.expectEqualStrings(expected_users, m.createTableSql(User));

    const expected_posts =
        \\CREATE TABLE IF NOT EXISTS posts (
        \\    id UUID PRIMARY KEY,
        \\    user_id UUID NOT NULL,
        \\    title VARCHAR(200) NOT NULL,
        \\    FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
        \\);
    ;
    try std.testing.expectEqualStrings(expected_posts, m.createTableSql(Post));
}

test "Schema.sync creates declared model indexes and skips primary and unique indexes" {
    const Mock = struct {
        calls: usize = 0,
        statements: [4][512]u8 = undefined,
        lengths: [4]usize = .{ 0, 0, 0, 0 },

        fn exec(ptr: *anyopaque, sql: []const u8, _: []const korent.DbValue) anyerror!usize {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            if (self.calls >= self.statements.len or sql.len > self.statements[0].len) return error.MockCapacityExceeded;
            @memcpy(self.statements[self.calls][0..sql.len], sql);
            self.lengths[self.calls] = sql.len;
            self.calls += 1;
            return 0;
        }

        fn queryOne(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror!?korent.DbRow {
            return error.NotImplemented;
        }
        fn queryAll(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror![]korent.DbRow {
            return error.NotImplemented;
        }
        fn begin(_: *anyopaque) anyerror!korent.Db {
            return error.NotImplemented;
        }
        fn noopErr(_: *anyopaque) anyerror!void {}
        fn noopVoid(_: *anyopaque) void {}

        const vtable = korent.Db.VTable{
            .exec = exec,
            .queryOne = queryOne,
            .queryAll = queryAll,
            .begin = begin,
            .commit = noopErr,
            .rollback = noopErr,
            .release = noopVoid,
            .deinit = noopVoid,
        };

        fn database(self: *@This()) korent.Db {
            return .{ .ptr = @ptrCast(self), .vtable = &vtable };
        }
    };

    const IndexedRecord = struct {
        pub const table_name = "indexed_records";

        id: m.UuidField(.{ .primary_key = true, .index = true }),
        handle: m.CharField(.{ .index = true }),
        email: m.EmailField(.{ .unique = true, .index = true }),
        description: ?m.TextField(.{ .index = true }),
        score: m.IntField(.{ .index = true }),
    };

    var mock = Mock{};
    var schema = korent.Schema{
        .db = mock.database(),
        .allocator = std.testing.allocator,
    };
    try schema.sync(IndexedRecord);

    try std.testing.expectEqual(@as(usize, 4), mock.calls);
    try std.testing.expectEqualStrings(m.createTableSql(IndexedRecord), mock.statements[0][0..mock.lengths[0]]);
    try std.testing.expectEqualStrings(
        "CREATE INDEX IF NOT EXISTS idx_indexed_records_handle ON indexed_records (handle);",
        mock.statements[1][0..mock.lengths[1]],
    );
    try std.testing.expectEqualStrings(
        "CREATE INDEX IF NOT EXISTS idx_indexed_records_description ON indexed_records (description);",
        mock.statements[2][0..mock.lengths[2]],
    );
    try std.testing.expectEqualStrings(
        "CREATE INDEX IF NOT EXISTS idx_indexed_records_score ON indexed_records (score);",
        mock.statements[3][0..mock.lengths[3]],
    );
}

test "Blueprint generates ALTER TABLE ADD COLUMN and CREATE INDEX SQL" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    var bp = korent.Blueprint.init(alloc, "users");
    _ = (try bp.string("phone", 32)).nullable();
    _ = (try bp.boolean("verified")).default("false");

    const alter_sql = try bp.toAlterAddSql();
    try std.testing.expectEqualStrings(
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS phone VARCHAR(32);\n" ++
            "ALTER TABLE users ADD COLUMN IF NOT EXISTS verified BOOLEAN NOT NULL DEFAULT false;",
        alter_sql,
    );

    const idx_sql = try korent.Blueprint.buildIndexSql(alloc, "posts", "idx_posts_user_slug", &.{ "user_id", "slug" }, true);
    try std.testing.expectEqualStrings(
        "CREATE UNIQUE INDEX IF NOT EXISTS idx_posts_user_slug ON posts (user_id, slug);",
        idx_sql,
    );
}

test "Arbitrary bit-width integers (u6, u8, u16, u32) and shared model/request validation" {
    const v = korent.validation;

    const SensorReading = struct {
        pub const table_name = "sensor_readings";

        id: m.UuidField(.{ .primary_key = true }),
        email: m.EmailField(.{ .unique = true }),
        level: m.IntField(.{ .min = 1, .max = 50, .default = 5, .type = u6 }),
        retries: u8,
        port: v.IntField(.{ .min = 1024, .max = 65535, .type = u16 }),
        total_events: u32,
    };

    const expected_sql =
        \\CREATE TABLE IF NOT EXISTS sensor_readings (
        \\    id UUID PRIMARY KEY,
        \\    email VARCHAR(255) NOT NULL UNIQUE,
        \\    level SMALLINT NOT NULL DEFAULT 5,
        \\    retries SMALLINT NOT NULL,
        \\    port INTEGER NOT NULL,
        \\    total_events BIGINT NOT NULL
        \\);
    ;
    try std.testing.expectEqualStrings(expected_sql, m.createTableSql(SensorReading));

    // Reuse the model directly as a request DTO via Omit() with zero duplicated validation rules
    const CreateReading = korent.Omit(SensorReading, &.{.id});
    const bad = CreateReading{
        .email = .{ .value = "bad email@test.com" },
        .level = .{ .value = 60 },
        .retries = 3,
        .port = .{ .value = 80 },
        .total_events = 1000,
    };

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var errors: std.ArrayList(v.FieldError) = .empty;
    try v.validateStruct(arena_state.allocator(), bad, "", &errors);

    try std.testing.expectEqual(@as(usize, 3), errors.items.len);
    try std.testing.expectEqualStrings("email", errors.items[0].field);
    try std.testing.expectEqualStrings("level", errors.items[1].field);
    try std.testing.expectEqualStrings("port", errors.items[2].field);
}

test "Custom Database driver (SQLite dialect) plugs into Model(T) and rewrites placeholders" {
    const MockSqlite = struct {
        last_sql: []const u8 = "",
        last_sql_buf: [512]u8 = undefined,
        last_param_count: usize = 0,
        query_all_count: usize = 0,
        query_rows: []const korent.DbRow = &.{},
        next_row: ?[]const korent.DbValue = null,

        fn recordSql(self: *@This(), sql: []const u8) void {
            @memcpy(self.last_sql_buf[0..sql.len], sql);
            self.last_sql = self.last_sql_buf[0..sql.len];
        }

        fn exec(ptr: *anyopaque, sql: []const u8, params: []const korent.DbValue) anyerror!usize {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.recordSql(sql);
            self.last_param_count = params.len;
            return 1;
        }
        fn queryOne(ptr: *anyopaque, _: std.mem.Allocator, sql: []const u8, params: []const korent.DbValue) anyerror!?korent.DbRow {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.recordSql(sql);
            self.last_param_count = params.len;
            if (self.next_row) |vals| return .{ .values = vals };
            return null;
        }
        fn queryAll(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const korent.DbValue) anyerror![]korent.DbRow {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.recordSql(sql);
            self.last_param_count = params.len;
            self.query_all_count += 1;
            return try allocator.dupe(korent.DbRow, self.query_rows);
        }
        fn begin(ptr: *anyopaque) anyerror!korent.Db {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            return self.database();
        }
        fn noopErr(_: *anyopaque) anyerror!void {}
        fn noopVoid(_: *anyopaque) void {}

        const vtable = korent.Db.VTable{
            .exec = exec,
            .queryOne = queryOne,
            .queryAll = queryAll,
            .begin = begin,
            .commit = noopErr,
            .rollback = noopErr,
            .release = noopVoid,
            .deinit = noopVoid,
        };

        pub fn database(self: *@This()) korent.Db {
            return .{ .ptr = @ptrCast(self), .vtable = &vtable, .dialect = .sqlite };
        }
    };

    const Item = struct {
        pub const table_name = "items";
        id: i64,
        name: []const u8,
        rating: u6,
    };

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    var mock = MockSqlite{};
    const row_vals = [_]korent.DbValue{
        .{ .int = 42 },
        .{ .text = "widget" },
        .{ .int = 55 },
    };
    mock.next_row = &row_vals;

    const db = mock.database();

    // 1. findById uses `?` placeholder for SQLite dialect and hydrates u6 safely
    const found = (try korent.Model(Item).findByIdWithAllocator(db, alloc, @as(i64, 42))).?;
    try std.testing.expectEqualStrings("SELECT id, name, rating FROM items WHERE id = ? LIMIT 1", mock.last_sql);
    try std.testing.expectEqual(@as(usize, 1), mock.last_param_count);
    try std.testing.expectEqual(@as(i64, 42), found.id);
    try std.testing.expectEqualStrings("widget", found.name);
    try std.testing.expectEqual(@as(u6, 55), found.rating);

    // 2. deleteById uses `?` placeholder and returns true when affected > 0
    const deleted = try korent.Model(Item).deleteById(db, @as(i64, 42));
    try std.testing.expect(deleted);
    try std.testing.expectEqualStrings("DELETE FROM items WHERE id = ?", mock.last_sql);

    const User = struct {
        pub const table_name = "users";
        pub const hidden = &.{"password_hash"};
        id: korent.Uuid,
        name: []const u8,
        password_hash: []const u8,
    };
    const Post = struct {
        pub const table_name = "posts";
        id: korent.Uuid,
        user_id: m.ForeignKey(User, .{}),
        title: []const u8,
    };
    const Relations = korent.ModelRegistry(.{ User, Post });
    const request_db = korent.RequestDatabase{ .database = db, .allocator = alloc };
    const user = User{ .id = std.mem.zeroes(korent.Uuid), .name = "Ada", .password_hash = "secret" };

    const user_with_posts = try Relations.Model(User).loadWithOptions(
        Post,
        request_db,
        user,
        .{ .limit = 10, .offset = 20 },
    );
    try std.testing.expectEqual(@as(usize, 0), user_with_posts.posts.len);
    try std.testing.expectEqual(user.id, user_with_posts.id);
    const user_json = try std.json.Stringify.valueAlloc(alloc, korent.wrapPublic(.{ .author = user_with_posts }), .{});
    try std.testing.expect(std.mem.indexOf(u8, user_json, "\"author\":{\"id\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, user_json, "\"name\":\"Ada\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, user_json, "\"posts\":[]") != null);
    try std.testing.expect(std.mem.indexOf(u8, user_json, "password_hash") == null);
    try std.testing.expect(std.mem.indexOf(u8, user_json, "secret") == null);
    const optional_author: ?User = user;
    const optional_json = try std.json.Stringify.valueAlloc(alloc, korent.wrapPublic(.{ .author = optional_author }), .{});
    try std.testing.expect(std.mem.indexOf(u8, optional_json, "\"author\":{\"id\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, optional_json, "password_hash") == null);
    try std.testing.expectEqualStrings(
        "SELECT id, user_id, title FROM posts WHERE user_id = ? LIMIT 10 OFFSET 20",
        mock.last_sql,
    );

    var second_id_bytes: [16]u8 = @splat(0);
    second_id_bytes[0] = 1;
    const second_user = User{
        .id = .{ .bytes = second_id_bytes },
        .name = "Grace",
        .password_hash = "another-secret",
    };
    const users = [_]User{ user, second_user };
    const first_post_id = std.mem.zeroes(korent.Uuid);
    const second_post_id = korent.Uuid{ .bytes = second_id_bytes };
    const first_post_values = [_]korent.DbValue{
        .{ .uuid = first_post_id.bytes },
        .{ .uuid = user.id.bytes },
        .{ .text = "Ada's post" },
    };
    const second_post_values = [_]korent.DbValue{
        .{ .uuid = second_post_id.bytes },
        .{ .uuid = second_user.id.bytes },
        .{ .text = "Grace's post" },
    };
    const post_rows = [_]korent.DbRow{
        .{ .values = &first_post_values },
        .{ .values = &second_post_values },
    };
    mock.query_rows = &post_rows;
    const query_count_before_batch = mock.query_all_count;
    const users_with_posts = try Relations.Model(User).loadMany(Post, request_db, users[0..]);
    try std.testing.expectEqual(query_count_before_batch + 1, mock.query_all_count);
    try std.testing.expectEqualStrings("SELECT id, user_id, title FROM posts WHERE user_id IN (?, ?)", mock.last_sql);
    try std.testing.expectEqual(@as(usize, 1), users_with_posts[0].posts.len);
    try std.testing.expectEqualStrings("Ada's post", users_with_posts[0].posts[0].title);
    try std.testing.expectEqual(@as(usize, 1), users_with_posts[1].posts.len);
    try std.testing.expectEqualStrings("Grace's post", users_with_posts[1].posts[0].title);

    const user_rows = [_]korent.DbRow{
        .{ .values = &.{ .{ .uuid = user.id.bytes }, .{ .text = user.name }, .{ .text = user.password_hash } } },
        .{ .values = &.{ .{ .uuid = second_user.id.bytes }, .{ .text = second_user.name }, .{ .text = second_user.password_hash } } },
    };
    const posts = [_]Post{
        .{ .id = first_post_id, .user_id = .{ .value = user.id }, .title = "Ada's post" },
        .{ .id = second_post_id, .user_id = .{ .value = second_user.id }, .title = "Grace's post" },
    };
    mock.query_rows = &user_rows;
    const query_count_before_authors = mock.query_all_count;
    const posts_with_authors = try Relations.Model(Post).loadMany(User, request_db, posts[0..]);
    try std.testing.expectEqual(query_count_before_authors + 1, mock.query_all_count);
    try std.testing.expectEqualStrings("SELECT id, name FROM users WHERE id IN (?, ?)", mock.last_sql);
    try std.testing.expectEqualStrings("Ada", posts_with_authors[0].user.?.name);
    try std.testing.expectEqualStrings("Grace", posts_with_authors[1].user.?.name);

    mock.next_row = null;
    mock.query_rows = &.{};
    const post = Post{
        .id = std.mem.zeroes(korent.Uuid),
        .user_id = .{ .value = user.id },
        .title = "Relations",
    };
    const post_with_author = try Relations.Model(Post).load(User, request_db, post);
    try std.testing.expect(post_with_author.user == null);
    try std.testing.expectEqualStrings("SELECT id, name FROM users WHERE id = ? LIMIT 1", mock.last_sql);
    _ = try korent.Model(User).includeAll().findById(request_db, user.id);
    try std.testing.expectEqualStrings(
        "SELECT id, name, password_hash FROM users WHERE id = ? LIMIT 1",
        mock.last_sql,
    );
}

test "Schema.sync creates both single-column .index and composite pub const indexes" {
    const RecordingDb = struct {
        allocator: std.mem.Allocator,
        executed: std.ArrayList([]const u8) = .empty,

        fn exec(ptr: *anyopaque, sql: []const u8, _: []const korent.DbValue) anyerror!usize {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            try self.executed.append(self.allocator, try self.allocator.dupe(u8, sql));
            return 0;
        }
        fn queryOne(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror!?korent.DbRow {
            return null;
        }
        fn queryAll(_: *anyopaque, allocator: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror![]korent.DbRow {
            return try allocator.alloc(korent.DbRow, 0);
        }
        fn begin(ptr: *anyopaque) anyerror!korent.Db {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            return self.database();
        }
        fn noopErr(_: *anyopaque) anyerror!void {}
        fn noopVoid(_: *anyopaque) void {}

        const vtable = korent.Db.VTable{
            .exec = exec,
            .queryOne = queryOne,
            .queryAll = queryAll,
            .begin = begin,
            .commit = noopErr,
            .rollback = noopErr,
            .release = noopVoid,
            .deinit = noopVoid,
        };

        fn database(self: *@This()) korent.Db {
            return .{ .ptr = @ptrCast(self), .vtable = &vtable, .dialect = .postgres };
        }
    };

    const Article = struct {
        pub const table_name = "articles";
        pub const indexes = &[_]korent.Index{
            .{ .columns = &.{ "author_id", "slug" }, .unique = true },
            .{ .name = "idx_articles_status_created", .columns = &.{ "status", "created_at" } },
        };

        id: m.UuidField(.{ .primary_key = true }),
        author_id: m.UuidField(.{ .index = true }),
        slug: m.CharField(.{ .max_len = 120 }),
        status: m.CharField(.{ .max_len = 32 }),
        created_at: m.TimestampField(.{ .auto_now_add = true }),
    };

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    var rec = RecordingDb{ .allocator = alloc };
    var schema = korent.Schema{ .db = rec.database(), .allocator = alloc };
    try schema.sync(Article);

    try std.testing.expectEqual(@as(usize, 4), rec.executed.items.len);
    try std.testing.expect(std.mem.startsWith(u8, rec.executed.items[0], "CREATE TABLE IF NOT EXISTS articles"));
    try std.testing.expectEqualStrings(
        "CREATE INDEX IF NOT EXISTS idx_articles_author_id ON articles (author_id);",
        rec.executed.items[1],
    );
    try std.testing.expectEqualStrings(
        "CREATE UNIQUE INDEX IF NOT EXISTS uq_articles_author_id_slug ON articles (author_id, slug);",
        rec.executed.items[2],
    );
    try std.testing.expectEqualStrings(
        "CREATE INDEX IF NOT EXISTS idx_articles_status_created ON articles (status, created_at);",
        rec.executed.items[3],
    );
}

test "Partial/functional indexes, Query bulk helpers (count/updateWhere/deleteWhere), and Model.upsertSql" {
    const RecordingDb = struct {
        allocator: std.mem.Allocator,
        last_sql: []const u8 = "",
        last_params: usize = 0,

        fn exec(ptr: *anyopaque, sql: []const u8, params: []const korent.DbValue) anyerror!usize {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.last_sql = try self.allocator.dupe(u8, sql);
            self.last_params = params.len;
            return 3;
        }
        fn queryOne(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const korent.DbValue) anyerror!?korent.DbRow {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.last_sql = try self.allocator.dupe(u8, sql);
            self.last_params = params.len;
            const vals = try allocator.alloc(korent.DbValue, 1);
            vals[0] = .{ .int = 9 };
            return .{ .values = vals };
        }
        fn queryAll(_: *anyopaque, allocator: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror![]korent.DbRow {
            return try allocator.alloc(korent.DbRow, 0);
        }
        fn begin(ptr: *anyopaque) anyerror!korent.Db {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            return self.database();
        }
        fn noopErr(_: *anyopaque) anyerror!void {}
        fn noopVoid(_: *anyopaque) void {}

        const vtable = korent.Db.VTable{
            .exec = exec,
            .queryOne = queryOne,
            .queryAll = queryAll,
            .begin = begin,
            .commit = noopErr,
            .rollback = noopErr,
            .release = noopVoid,
            .deinit = noopVoid,
        };

        fn database(self: *@This()) korent.Db {
            return .{ .ptr = @ptrCast(self), .vtable = &vtable, .dialect = .postgres };
        }
    };

    const Notification = struct {
        pub const table_name = "notifications";
        pub const indexes = &[_]korent.Index{
            .{
                .name = "uq_notifications_tenant_lower_key",
                .expressions = &.{ "tenant_id", "LOWER(key)" },
                .unique = true,
                .where = "deleted_at IS NULL",
            },
        };

        id: i64,
        tenant_id: i64,
        key: []const u8,
        is_read: bool,
        deleted_at: ?i64 = null,
    };

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    var rec = RecordingDb{ .allocator = alloc };
    const db = rec.database();

    // 1. Partial + functional unique index
    var schema = korent.Schema{ .db = db, .allocator = alloc };
    try schema.sync(Notification);
    try std.testing.expectEqualStrings(
        "CREATE UNIQUE INDEX IF NOT EXISTS uq_notifications_tenant_lower_key ON notifications (tenant_id, LOWER(key)) WHERE deleted_at IS NULL;",
        rec.last_sql,
    );

    // 2. Query.count
    const total = try korent.Query(Notification).init(db, alloc).count("tenant_id = $1 AND is_read = $2", .{ @as(i64, 1), false });
    try std.testing.expectEqual(@as(i64, 9), total);
    try std.testing.expectEqualStrings("SELECT COUNT(*) FROM notifications WHERE tenant_id = $1 AND is_read = $2", rec.last_sql);

    // 3. Query.updateWhere shifts WHERE $1/$2 -> $2/$3 automatically
    const updated = try korent.Query(Notification).init(db, alloc).updateWhere(
        .{ .is_read = true },
        "tenant_id = $1 AND is_read = $2",
        .{ @as(i64, 1), false },
    );
    try std.testing.expectEqual(@as(usize, 3), updated);
    try std.testing.expectEqualStrings("UPDATE notifications SET is_read = $1 WHERE tenant_id = $2 AND is_read = $3", rec.last_sql);
    try std.testing.expectEqual(@as(usize, 3), rec.last_params);

    // 4. Query.deleteWhere
    const deleted = try korent.Query(Notification).init(db, alloc).deleteWhere("tenant_id = $1", .{@as(i64, 1)});
    try std.testing.expectEqual(@as(usize, 3), deleted);
    try std.testing.expectEqualStrings("DELETE FROM notifications WHERE tenant_id = $1", rec.last_sql);

    // 5. Model.upsertSql
    try std.testing.expectEqualStrings(
        "INSERT INTO notifications (id, tenant_id, key, is_read, deleted_at) VALUES ($1, $2, $3, $4, $5) ON CONFLICT (tenant_id, key) DO UPDATE SET id = EXCLUDED.id, is_read = EXCLUDED.is_read, deleted_at = EXCLUDED.deleted_at RETURNING id, tenant_id, key, is_read, deleted_at",
        korent.Model(Notification).upsertSql(&.{ .tenant_id, .key }),
    );
}

test "Model.create allows omitting nullable, DB-defaulted, and auto_now_add fields" {
    const Project = struct {
        pub const table_name = "projects";

        id: m.UuidField(.{ .primary_key = true }),
        name: m.CharField(.{ .max_len = 120 }),
        status: m.CharField(.{ .default = "draft" }),
        description: ?[]const u8 = null,
        priority: i32 = 1,
        created_at: m.TimestampField(.{ .auto_now_add = true }),
    };

    const PartialInput = struct {
        id: korent.Uuid,
        name: []const u8,
    };

    // status (DB default), description (nullable), and created_at (auto_now_add) are omitted from INSERT;
    // priority (Zig default = 1, no DB default) is automatically bound!
    try std.testing.expectEqualStrings(
        "INSERT INTO projects (id, name, priority) VALUES ($1, $2, $3) RETURNING id, name, status, description, priority, created_at",
        korent.Model(Project).insertSqlFor(PartialInput),
    );
}

test "Primary key fields support .default in DDL and Model.create" {
    const Task = struct {
        pub const table_name = "tasks";

        id: m.UuidField(.{ .primary_key = true, .default = "gen_random_uuid()" }),
        title: m.CharField(.{ .max_len = 120 }),
    };

    const ddl = comptime m.createTableSql(Task);
    try std.testing.expect(std.mem.indexOf(u8, ddl, "id UUID PRIMARY KEY DEFAULT gen_random_uuid()") != null);

    // Primary key with a DB default may be omitted in Model.create()
    try std.testing.expectEqualStrings(
        "INSERT INTO tasks (title) VALUES ($1) RETURNING id, title",
        korent.Model(Task).insertSqlFor(struct { title: []const u8 }),
    );

    const SeqItem = struct {
        pub const table_name = "seq_items";

        id: m.IntField(.{ .primary_key = true, .default = "nextval('seq_items_id_seq')", .type = i64 }),
        slug: m.CharField(.{ .primary_key = false, .max_len = 64, .default = "untitled" }),
    };

    const seq_ddl = comptime m.createTableSql(SeqItem);
    try std.testing.expect(std.mem.indexOf(u8, seq_ddl, "id BIGINT PRIMARY KEY DEFAULT nextval('seq_items_id_seq')") != null);
    try std.testing.expectEqualStrings(
        "INSERT INTO seq_items DEFAULT VALUES RETURNING id, slug",
        korent.Model(SeqItem).insertSqlFor(struct {}),
    );
}

test "migrate.runUp pins a single session connection for pg_advisory_lock and unlock" {
    const State = struct {
        pool_exec_calls: usize = 0,
        acquired: usize = 0,
        released: usize = 0,
        lock_calls: usize = 0,
        unlock_calls: usize = 0,
        unlocked_before_release: bool = false,
        commits: usize = 0,

        fn poolExec(ptr: *anyopaque, _: []const u8, _: []const korent.DbValue) anyerror!usize {
            const s: *@This() = @ptrCast(@alignCast(ptr));
            s.pool_exec_calls += 1;
            return 0;
        }
        fn poolQueryOne(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror!?korent.DbRow {
            return null;
        }
        fn poolQueryAll(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror![]korent.DbRow {
            return &.{};
        }
        fn poolBegin(ptr: *anyopaque) anyerror!korent.Db {
            return .{ .ptr = ptr, .vtable = &tx_vt, .dialect = .postgres };
        }
        fn poolAcquire(ptr: *anyopaque) anyerror!korent.Db {
            const s: *@This() = @ptrCast(@alignCast(ptr));
            s.acquired += 1;
            return .{ .ptr = ptr, .vtable = &pinned_vt, .dialect = .postgres };
        }
        fn pinnedExec(ptr: *anyopaque, sql: []const u8, _: []const korent.DbValue) anyerror!usize {
            const s: *@This() = @ptrCast(@alignCast(ptr));
            if (std.mem.indexOf(u8, sql, "pg_advisory_lock") != null) s.lock_calls += 1;
            if (std.mem.indexOf(u8, sql, "pg_advisory_unlock") != null) s.unlock_calls += 1;
            return 0;
        }
        fn pinnedRelease(ptr: *anyopaque) void {
            const s: *@This() = @ptrCast(@alignCast(ptr));
            s.unlocked_before_release = (s.unlock_calls == 1 and s.released == 0);
            s.released += 1;
        }
        fn txCommit(ptr: *anyopaque) anyerror!void {
            const s: *@This() = @ptrCast(@alignCast(ptr));
            s.commits += 1;
        }
        fn noopErr(_: *anyopaque) anyerror!void {}
        fn noopVoid(_: *anyopaque) void {}

        const pool_vt = korent.Db.VTable{
            .exec = poolExec,
            .queryOne = poolQueryOne,
            .queryAll = poolQueryAll,
            .begin = poolBegin,
            .commit = noopErr,
            .rollback = noopErr,
            .release = noopVoid,
            .deinit = noopVoid,
            .acquire = poolAcquire,
        };
        const pinned_vt = korent.Db.VTable{
            .exec = pinnedExec,
            .queryOne = poolQueryOne,
            .queryAll = poolQueryAll,
            .begin = poolBegin,
            .commit = txCommit,
            .rollback = noopErr,
            .release = pinnedRelease,
            .deinit = noopVoid,
        };
        const tx_vt = korent.Db.VTable{
            .exec = pinnedExec,
            .queryOne = poolQueryOne,
            .queryAll = poolQueryAll,
            .begin = poolBegin,
            .commit = txCommit,
            .rollback = noopErr,
            .release = noopVoid,
            .deinit = noopVoid,
        };
    };

    const mig = struct {
        fn up(s: *korent.Schema) anyerror!void {
            _ = try s.db.exec("CREATE TABLE test_t (id INT)", &.{});
        }
    };

    var st = State{};
    const db = korent.Db{ .ptr = &st, .vtable = &State.pool_vt, .dialect = .postgres };
    const migrations = korent.Migrations(.{
        korent.Migration{ .version = 1, .name = "init", .up = mig.up },
    });

    try korent.migrate.runUp(db, std.testing.allocator, migrations);

    try std.testing.expectEqual(@as(usize, 0), st.pool_exec_calls);
    try std.testing.expectEqual(@as(usize, 1), st.acquired);
    try std.testing.expectEqual(@as(usize, 1), st.lock_calls);
    try std.testing.expectEqual(@as(usize, 1), st.unlock_calls);
    try std.testing.expectEqual(@as(usize, 1), st.commits);
    try std.testing.expectEqual(@as(usize, 1), st.released);
    try std.testing.expect(st.unlocked_before_release);
}

test "Query.paginateAfter uses one filtered query with an exclusive cursor and lookahead" {
    const Mock = struct {
        calls: usize = 0,
        const vtable = korent.Db.VTable{
            .exec = unexpectedExec,
            .queryOne = unexpectedQuery,
            .queryAll = queryAll,
            .begin = unexpectedBegin,
            .commit = noop,
            .rollback = noop,
            .release = release,
            .deinit = release,
        };

        fn unexpectedExec(_: *anyopaque, _: []const u8, _: []const korent.DbValue) anyerror!usize {
            return error.UnexpectedQuery;
        }
        fn unexpectedQuery(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror!?korent.DbRow {
            return error.UnexpectedQuery;
        }
        fn unexpectedBegin(_: *anyopaque) anyerror!korent.Db {
            return error.UnexpectedQuery;
        }
        fn noop(_: *anyopaque) anyerror!void {}
        fn release(_: *anyopaque) void {}

        fn queryAll(ptr: *anyopaque, allocator: std.mem.Allocator, sql: []const u8, params: []const korent.DbValue) anyerror![]korent.DbRow {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            const call = self.calls;
            self.calls += 1;
            const ids: []const i64 = switch (call) {
                0 => blk: {
                    try std.testing.expectEqualStrings("SELECT id FROM items WHERE category = $1 ORDER BY id ASC LIMIT 3", sql);
                    try std.testing.expectEqual(@as(usize, 1), params.len);
                    break :blk &.{ 4, 6, 9 };
                },
                1 => blk: {
                    try std.testing.expectEqualStrings("SELECT id FROM items WHERE category = $1 AND id > $2 ORDER BY id ASC LIMIT 3", sql);
                    try std.testing.expectEqual(@as(usize, 2), params.len);
                    try std.testing.expectEqual(@as(i64, 6), params[1].int);
                    break :blk &.{9};
                },
                2 => blk: {
                    try std.testing.expectEqualStrings("SELECT id FROM items WHERE category = ? AND id < ? ORDER BY id DESC LIMIT 3", sql);
                    try std.testing.expectEqual(@as(usize, 2), params.len);
                    try std.testing.expectEqual(@as(i64, 4), params[1].int);
                    break :blk &.{};
                },
                else => return error.UnexpectedQuery,
            };
            try std.testing.expectEqualStrings("books", params[0].text);
            const rows = try allocator.alloc(korent.DbRow, ids.len);
            for (rows, ids) |*row, id| row.* = .{ .values = try allocator.dupe(korent.DbValue, &.{.{ .int = id }}) };
            return rows;
        }
    };
    const Item = struct {
        pub const table_name = "items";
        id: i64,
        category: []const u8,
    };
    const Query = korent.Query(Item).select(&.{.id});
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var mock = Mock{};
    var db = korent.Db{ .ptr = &mock, .vtable = &Mock.vtable, .dialect = .postgres };
    const query = Query.init(db, arena.allocator()).whereEq(.category, "books").offset(50);
    const first = try query.paginateAfter(.id, .asc, null, 2);
    try std.testing.expectEqualSlices(Query.Output, &.{ .{ .id = 4 }, .{ .id = 6 } }, first.items);
    try std.testing.expectEqual(@as(?i64, 6), first.next_cursor);
    const last = try query.paginateAfter(.id, .asc, first.next_cursor, 2);
    try std.testing.expectEqualSlices(Query.Output, &.{.{ .id = 9 }}, last.items);
    try std.testing.expectEqual(@as(?i64, null), last.next_cursor);
    db.dialect = .sqlite;
    const empty = try Query.init(db, arena.allocator()).whereEq(.category, "books").paginateAfter(.id, .desc, 4, 2);
    try std.testing.expectEqual(@as(usize, 0), empty.items.len);
    try std.testing.expectEqual(@as(?i64, null), empty.next_cursor);
    try std.testing.expectEqual(@as(usize, 3), mock.calls);
}

test "Query.addFilter returns TooManyQueryFilters when more than 16 filters are chained" {
    const DummyDb = struct {
        fn exec(_: *anyopaque, _: []const u8, _: []const korent.DbValue) anyerror!usize {
            return 0;
        }
        fn queryOne(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror!?korent.DbRow {
            return null;
        }
        fn queryAll(_: *anyopaque, allocator: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror![]korent.DbRow {
            return try allocator.alloc(korent.DbRow, 0);
        }
        fn begin(_: *anyopaque) anyerror!korent.Db {
            unreachable;
        }
        fn noopErr(_: *anyopaque) anyerror!void {}
        fn noopVoid(_: *anyopaque) void {}
        const vt = korent.Db.VTable{
            .exec = exec,
            .queryOne = queryOne,
            .queryAll = queryAll,
            .begin = begin,
            .commit = noopErr,
            .rollback = noopErr,
            .release = noopVoid,
            .deinit = noopVoid,
        };
    };
    const Item = struct {
        pub const table_name = "items";
        id: i64,
    };

    var dummy: u8 = 0;
    const db = korent.Db{ .ptr = &dummy, .vtable = &DummyDb.vt, .dialect = .postgres };
    var q = korent.Query(Item).init(db, std.testing.allocator);
    for (0..16) |i| {
        q = q.whereEq(.id, @as(i64, @intCast(i)));
    }
    const ok_rows = try q.all();
    defer std.testing.allocator.free(ok_rows);
    try std.testing.expectEqual(@as(usize, 0), ok_rows.len);

    const overflow_q = q.whereEq(.id, @as(i64, 999));
    try std.testing.expectError(error.TooManyQueryFilters, overflow_q.all());
}

test "Seeders and migrate.runSeeders run all or filtered seeders and report missing names" {
    const State = struct {
        var order: [2]u8 = .{ 0, 0 };
        var count: usize = 0;

        fn seedUsers(_: std.Io, _: std.mem.Allocator, _: korent.Db) anyerror!void {
            order[count] = 'U';
            count += 1;
        }
        fn seedPosts(_: std.Io, _: std.mem.Allocator, _: korent.Db) anyerror!void {
            order[count] = 'P';
            count += 1;
        }
    };
    const DummyDb = struct {
        fn exec(_: *anyopaque, _: []const u8, _: []const korent.DbValue) anyerror!usize {
            return 0;
        }
        fn queryOne(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror!?korent.DbRow {
            return null;
        }
        fn queryAll(_: *anyopaque, allocator: std.mem.Allocator, _: []const u8, _: []const korent.DbValue) anyerror![]korent.DbRow {
            return try allocator.alloc(korent.DbRow, 0);
        }
        fn begin(_: *anyopaque) anyerror!korent.Db {
            unreachable;
        }
        fn noopErr(_: *anyopaque) anyerror!void {}
        fn noopVoid(_: *anyopaque) void {}
        const vt = korent.Db.VTable{
            .exec = exec,
            .queryOne = queryOne,
            .queryAll = queryAll,
            .begin = begin,
            .commit = noopErr,
            .rollback = noopErr,
            .release = noopVoid,
            .deinit = noopVoid,
        };
    };

    var dummy: u8 = 0;
    const db = korent.Db{ .ptr = &dummy, .vtable = &DummyDb.vt, .dialect = .postgres };
    const seeders = korent.Seeders(.{
        korent.Seed("users", State.seedUsers),
        korent.Seed("posts", State.seedPosts),
    });

    State.count = 0;
    const ran_all = try korent.migrate.runSeeders(std.testing.io, std.testing.allocator, db, seeders, null);
    try std.testing.expectEqual(@as(usize, 2), ran_all);
    try std.testing.expectEqualStrings("UP", &State.order);

    State.count = 0;
    const ran_one = try korent.migrate.runSeeders(std.testing.io, std.testing.allocator, db, seeders, "posts");
    try std.testing.expectEqual(@as(usize, 1), ran_one);
    try std.testing.expectEqual(@as(u8, 'P'), State.order[0]);

    try std.testing.expectError(
        error.SeederNotFound,
        korent.migrate.runSeeders(std.testing.io, std.testing.allocator, db, seeders, "missing"),
    );
    try std.testing.expectError(
        error.NoSeedersConfigured,
        korent.migrate.runSeeders(std.testing.io, std.testing.allocator, db, &.{}, null),
    );
}

test "built-in SQLite driver supports autoMigration, Model CRUD, Query pagination, transactions, and reset" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const Account = struct {
        pub const table_name = "accounts";
        pub const hidden = &.{"secret"};

        id: m.UuidField(.{ .primary_key = true }),
        username: m.CharField(.{ .min_len = 2, .max_len = 50, .unique = true }),
        secret: m.TextField(.{}),
        active: m.BoolField(.{ .default = true }),
        score: m.IntField(.{ .default = 0 }),
    };

    // Connect via korent.Database(.{ .url = "sqlite://:memory:" })
    const cfg = korent.Database(.{ .url = "sqlite://:memory:" });
    try std.testing.expectEqualStrings(":memory:", cfg.sqlite_path.?);

    const db = try korent.db.connect(io, allocator, cfg);
    defer db.deinit();
    try std.testing.expectEqual(korent.Dialect.sqlite, db.dialect);

    // 1. Run autoMigration up -> creates table + _korent_migrations
    const migs = korent.Migrations(.{
        korent.autoMigration(1, "init_accounts", .{Account}),
    });
    try korent.migrate.runUp(db, allocator, migs);

    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // 2. Model(Account).create, findById, findBy, update, count
    const id1 = korent.Uuid.v4(io);
    const created = try korent.Model(Account).createWithAllocator(db, arena, .{
        .id = id1,
        .username = "ada",
        .secret = "top-secret",
    });
    try std.testing.expectEqualStrings("ada", created.username.value);
    try std.testing.expect(created.active.value);
    try std.testing.expectEqual(@as(i32, 0), created.score.value);

    const fetched = (try korent.Model(Account).findByIdWithAllocator(db, arena, id1)).?;
    try std.testing.expectEqualStrings("ada", fetched.username.value);

    const updated = (try korent.Model(Account).updateWithAllocator(db, arena, id1, .{
        .score = @as(i32, 42),
    })).?;
    try std.testing.expectEqual(@as(i32, 42), updated.score.value);

    // 3. Query(Account) filtering + pagination
    const id2 = korent.Uuid.v4(io);
    _ = try korent.Model(Account).createWithAllocator(db, arena, .{
        .id = id2,
        .username = "grace",
        .secret = "other-secret",
        .score = @as(i32, 99),
    });

    const page = try korent.Query(Account).init(db, arena)
        .whereGte(.score, @as(i32, 40))
        .orderBy(.score, .desc)
        .paginate(null, .{}, 1, 10);
    try std.testing.expectEqual(@as(i64, 2), page.total);
    try std.testing.expectEqualStrings("grace", page.items[0].username.value);
    try std.testing.expectEqualStrings("ada", page.items[1].username.value);

    // 4. Transaction rollback on error
    const RollbackCtx = struct {
        id: korent.Uuid,
        arena: std.mem.Allocator,
    };
    const tx_res = korent.transaction(db, RollbackCtx{ .id = korent.Uuid.v4(io), .arena = arena }, struct {
        fn run(tx: korent.Db, state: RollbackCtx) !void {
            _ = try korent.Model(Account).createWithAllocator(tx, state.arena, .{
                .id = state.id,
                .username = "rolled_back",
                .secret = "x",
            });
            return error.ForceRollback;
        }
    }.run);
    try std.testing.expectError(error.ForceRollback, tx_res);
    try std.testing.expectEqual(@as(i64, 2), try korent.Model(Account).count(db));

    // 5. migrate.reset rolls back and re-applies cleanly
    try korent.migrate.reset(db, allocator, migs);
    try std.testing.expectEqual(@as(i64, 0), try korent.Model(Account).count(db));
}

test "schema.diffModels detects missing tables, added columns, and removed columns against live SQLite" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const UserV1 = struct {
        pub const table_name = "users";
        id: m.UuidField(.{ .primary_key = true }),
        username: m.CharField(.{ .max_len = 50 }),
        legacy_col: m.TextField(.{}),
    };
    const UserV2 = struct {
        pub const table_name = "users";
        id: m.UuidField(.{ .primary_key = true }),
        username: m.CharField(.{ .max_len = 50 }),
        bio: ?m.TextField(.{}) = null,
    };
    const Article = struct {
        pub const table_name = "articles";
        id: m.UuidField(.{ .primary_key = true }),
        title: m.CharField(.{ .max_len = 200 }),
    };

    const db = try korent.db.connect(io, allocator, korent.Sqlite(":memory:"));
    defer db.deinit();

    // Sync initial V1 schema
    var s = korent.Schema{ .db = db, .allocator = allocator };
    try s.sync(UserV1);

    // Diff V2 + new Article model against live DB
    const desired = korent.Models(.{ UserV2, Article });
    const diff = try korent.models.diffModels(allocator, db, desired);
    defer diff.deinit(allocator);

    try std.testing.expect(!diff.isEmpty());
    try std.testing.expectEqual(@as(usize, 1), diff.create_tables.len);
    try std.testing.expectEqualStrings("articles", diff.create_tables[0].table_name);
    try std.testing.expectEqual(@as(usize, 1), diff.add_columns.len);
    try std.testing.expectEqualStrings("users", diff.add_columns[0].table_name);
    try std.testing.expectEqualStrings("bio", diff.add_columns[0].column.name);
    try std.testing.expectEqual(@as(usize, 1), diff.drop_columns.len);
    try std.testing.expectEqualStrings("legacy_col", diff.drop_columns[0].column_name);

    const mig_src = try korent.models.renderDiffMigration(allocator, 20261215180000, "evolve_users_and_articles", diff);
    defer allocator.free(mig_src);
    try std.testing.expect(std.mem.indexOf(u8, mig_src, "CREATE TABLE IF NOT EXISTS articles") != null);
    try std.testing.expect(std.mem.indexOf(u8, mig_src, "ALTER TABLE users ADD COLUMN bio TEXT;") != null);
    try std.testing.expect(std.mem.indexOf(u8, mig_src, "DROP COLUMN legacy_col") != null);
}

test "MySQL driver parses mysql:// URLs, escapes parameters safely, and talks MySQL v10 over loopback" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    // 1. URL parsing
    const cfg = korent.Database(.{ .url = "mysql://appuser:secret@127.0.0.1:3307/mydb" });
    try std.testing.expectEqual(korent.Dialect.mysql, cfg.dialect);
    try std.testing.expectEqual(@as(u16, 3307), cfg.port);
    try std.testing.expectEqualStrings("appuser", cfg.username);
    try std.testing.expectEqualStrings("secret", cfg.password);
    try std.testing.expectEqualStrings("mydb", cfg.database);

    // 2. Parameter escaping (prevents SQL injection)
    const formatted = try korent.mysql.formatMysqlQuery(
        allocator,
        "SELECT * FROM users WHERE name = ? AND active = ? AND note = ? AND score = ?",
        &.{
            .{ .text = "O'Reilly\\admin" },
            .{ .bool = true },
            .null,
            .{ .int = 42 },
        },
    );
    defer allocator.free(formatted);
    try std.testing.expectEqualStrings(
        "SELECT * FROM users WHERE name = 'O\\'Reilly\\\\admin' AND active = 1 AND note = NULL AND score = 42",
        formatted,
    );

    // 3. Loopback MySQL v10 handshake + COM_QUERY (SELECT + INSERT OK)
    const MockMysql = struct {
        server: std.Io.net.Server,
        io: std.Io,

        fn writePkt(writer: *std.Io.Writer, payload: []const u8, seq: u8) void {
            const len: u32 = @intCast(payload.len);
            const hdr = [4]u8{ @truncate(len), @truncate(len >> 8), @truncate(len >> 16), seq };
            writer.writeAll(&hdr) catch return;
            writer.writeAll(payload) catch return;
            writer.flush() catch return;
        }

        fn readPkt(reader: *std.Io.Reader, buf: []u8) ?[]const u8 {
            var hdr: [4]u8 = undefined;
            reader.readSliceAll(&hdr) catch return null;
            const len: usize = @as(usize, hdr[0]) | (@as(usize, hdr[1]) << 8) | (@as(usize, hdr[2]) << 16);
            if (len > buf.len) return null;
            reader.readSliceAll(buf[0..len]) catch return null;
            return buf[0..len];
        }

        fn serve(self: *@This()) void {
            var stream = self.server.accept(self.io) catch return;
            defer stream.close(self.io);

            var r_buf: [4096]u8 = undefined;
            var w_buf: [4096]u8 = undefined;
            var sr = stream.reader(self.io, &r_buf);
            var sw = stream.writer(self.io, &w_buf);
            const reader = &sr.interface;
            const writer = &sw.interface;

            // Send Handshake v10
            var hs: [64]u8 = @splat(0);
            hs[0] = 10; // protocol version
            @memcpy(hs[1..6], "8.0.0");
            hs[6] = 0; // NUL
            @memcpy(hs[11..19], "12345678"); // scramble part 1
            @memcpy(hs[38..50], "abcdefghijkl"); // scramble part 2
            writePkt(writer, hs[0..51], 0);

            var pkt_buf: [1024]u8 = undefined;
            _ = readPkt(reader, &pkt_buf) orelse return; // HandshakeResponse41
            writePkt(writer, &.{ 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00 }, 2); // Auth OK

            // Query 1: INSERT -> OK packet with affected_rows = 1
            _ = readPkt(reader, &pkt_buf) orelse return;
            writePkt(writer, &.{ 0x00, 0x01, 0x00, 0x02, 0x00, 0x00, 0x00 }, 1);

            // Query 2: SELECT -> 2 columns (LONG + VAR_STRING), 1 row ("7", "ada"), EOF
            _ = readPkt(reader, &pkt_buf) orelse return;
            writePkt(writer, &.{0x02}, 1); // 2 columns
            // Minimal column defs: 6 empty len-enc strings + 0x0c + charset(2) + len(4) + type(1)
            const col1 = [_]u8{ 0, 0, 0, 0, 0, 0, 0x0c, 0, 0, 0, 0, 0, 0, 0x03 }; // LONG
            const col2 = [_]u8{ 0, 0, 0, 0, 0, 0, 0x0c, 0, 0, 0, 0, 0, 0, 0xfd }; // VAR_STRING
            writePkt(writer, &col1, 2);
            writePkt(writer, &col2, 3);
            writePkt(writer, &.{ 0xfe, 0x00, 0x00, 0x02, 0x00 }, 4); // EOF after cols
            writePkt(writer, &.{ 1, '7', 3, 'a', 'd', 'a' }, 5); // Row: 7, "ada"
            writePkt(writer, &.{ 0xfe, 0x00, 0x00, 0x02, 0x00 }, 6); // EOF after rows

            _ = readPkt(reader, &pkt_buf); // COM_QUIT
        }
    };

    const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var mock = MockMysql{
        .server = try addr.listen(io, .{}),
        .io = io,
    };
    const port = mock.server.socket.address.getPort();
    var thread = try std.Thread.spawn(.{}, MockMysql.serve, .{&mock});
    defer {
        mock.server.deinit(io);
        thread.join();
    }

    const db = try korent.db.connect(io, allocator, korent.Mysql(.{
        .host = "127.0.0.1",
        .port = port,
        .username = "root",
        .password = "pass",
        .database = "testdb",
    }));
    defer db.deinit();
    try std.testing.expectEqual(korent.Dialect.mysql, db.dialect);

    const affected = try db.exec("INSERT INTO users (name) VALUES (?)", &.{.{ .text = "ada" }});
    try std.testing.expectEqual(@as(usize, 1), affected);

    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const row = (try db.queryOne(arena_state.allocator(), "SELECT id, name FROM users WHERE id = ?", &.{.{ .int = 7 }})).?;
    try std.testing.expectEqual(@as(i64, 7), try row.get(i64, 0, arena_state.allocator()));
    try std.testing.expectEqualStrings("ada", try row.get([]const u8, 1, arena_state.allocator()));
}

test "MySQL driver supports mysqls:// TLS config, caching_sha2_password, and multi-connection pooling" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    // 1. TLS URL scheme & query parameter parsing
    const tls_url_cfg = korent.Database(.{ .url = "mysqls://u:p@db.example.com:3306/app" });
    try std.testing.expectEqual(korent.Dialect.mysql, tls_url_cfg.dialect);
    try std.testing.expect(tls_url_cfg.tls);

    const sslmode_cfg = korent.Database(.{ .url = "mysql://u:p@db.example.com/app?sslmode=require" });
    try std.testing.expectEqual(korent.Dialect.mysql, sslmode_cfg.dialect);
    try std.testing.expect(sslmode_cfg.tls);

    // 2. caching_sha2_password produces deterministic 32-byte scrambled digest
    const digest1 = korent.mysql.cachingSha2PasswordAuth("secret", "12345678901234567890");
    const digest2 = korent.mysql.cachingSha2PasswordAuth("secret", "12345678901234567890");
    const digest3 = korent.mysql.cachingSha2PasswordAuth("other!", "12345678901234567890");
    try std.testing.expectEqualSlices(u8, &digest1, &digest2);
    try std.testing.expect(!std.mem.eql(u8, &digest1, &digest3));

    // 3. Multi-connection pool: holding a transaction on slot 0 allows slot 1 to open lazily and serve queries
    const PoolMock = struct {
        server: std.Io.net.Server,
        io: std.Io,
        accepted: std.atomic.Value(u32) = .init(0),

        fn writePkt(writer: *std.Io.Writer, payload: []const u8, seq: u8) void {
            const len: u32 = @intCast(payload.len);
            const hdr = [4]u8{ @truncate(len), @truncate(len >> 8), @truncate(len >> 16), seq };
            writer.writeAll(&hdr) catch return;
            writer.writeAll(payload) catch return;
            writer.flush() catch return;
        }

        fn readPkt(reader: *std.Io.Reader, buf: []u8) ?[]const u8 {
            var hdr: [4]u8 = undefined;
            reader.readSliceAll(&hdr) catch return null;
            const len: usize = @as(usize, hdr[0]) | (@as(usize, hdr[1]) << 8) | (@as(usize, hdr[2]) << 16);
            if (len > buf.len) return null;
            reader.readSliceAll(buf[0..len]) catch return null;
            return buf[0..len];
        }

        fn handleConn(stream_in: std.Io.net.Stream, io_in: std.Io) void {
            var stream = stream_in;
            defer stream.close(io_in);

            var r_buf: [4096]u8 = undefined;
            var w_buf: [4096]u8 = undefined;
            var sr = stream.reader(io_in, &r_buf);
            var sw = stream.writer(io_in, &w_buf);
            const reader = &sr.interface;
            const writer = &sw.interface;

            var hs: [64]u8 = @splat(0);
            hs[0] = 10;
            @memcpy(hs[1..6], "8.0.0");
            hs[6] = 0;
            @memcpy(hs[11..19], "12345678");
            @memcpy(hs[38..50], "abcdefghijkl");
            writePkt(writer, hs[0..51], 0);

            var pkt_buf: [1024]u8 = undefined;
            _ = readPkt(reader, &pkt_buf) orelse return;
            writePkt(writer, &.{ 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00 }, 2);

            while (readPkt(reader, &pkt_buf)) |pkt| {
                if (pkt.len == 0 or pkt[0] == 0x01) break; // COM_QUIT
                writePkt(writer, &.{ 0x00, 0x01, 0x00, 0x02, 0x00, 0x00, 0x00 }, 1);
            }
        }

        fn acceptTwo(self: *@This()) void {
            var t1 = std.Thread.spawn(.{}, handleConn, .{ self.server.accept(self.io) catch return, self.io }) catch return;
            _ = self.accepted.fetchAdd(1, .monotonic);
            var t2 = std.Thread.spawn(.{}, handleConn, .{ self.server.accept(self.io) catch {
                t1.join();
                return;
            }, self.io }) catch {
                t1.join();
                return;
            };
            _ = self.accepted.fetchAdd(1, .monotonic);
            t1.join();
            t2.join();
        }
    };

    const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var mock = PoolMock{
        .server = try addr.listen(io, .{}),
        .io = io,
    };
    const port = mock.server.socket.address.getPort();
    var accept_thread = try std.Thread.spawn(.{}, PoolMock.acceptTwo, .{&mock});
    defer {
        mock.server.deinit(io);
        accept_thread.join();
    }

    const drv = try korent.mysql.MysqlDriver.connect(io, allocator, korent.Mysql(.{
        .host = "127.0.0.1",
        .port = port,
        .username = "root",
        .password = "pass",
        .database = "testdb",
        .pool_size = 2,
    }));
    const db = drv.database();
    defer db.deinit();
    try std.testing.expectEqual(@as(usize, 2), drv.poolSize());

    // Hold slot 0 in a transaction while executing a query on slot 1 simultaneously
    const tx = try db.begin();
    defer tx.release();
    try std.testing.expectEqual(@as(usize, 1), try db.exec("INSERT INTO logs (msg) VALUES ('second-slot')", &.{}));
    try tx.commit();
    try std.testing.expectEqual(@as(u32, 2), mock.accepted.load(.monotonic));
}

test "MySQL live server integration (when KORENT_TEST_MYSQL_URL is set)" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const mysql_url = std.testing.environ.getAlloc(allocator, "KORENT_TEST_MYSQL_URL") catch return;
    defer allocator.free(mysql_url);
    if (mysql_url.len == 0) return;

    const db = try korent.db.connect(io, allocator, korent.Database(.{
        .url = mysql_url,
        .pool_size = 4,
    }));
    defer db.deinit();

    _ = try db.exec("DROP TABLE IF EXISTS korent_ci_items", &.{});
    _ = try db.exec("CREATE TABLE korent_ci_items (id INT AUTO_INCREMENT PRIMARY KEY, name VARCHAR(64) NOT NULL)", &.{});
    defer _ = db.exec("DROP TABLE IF EXISTS korent_ci_items", &.{}) catch {};

    _ = try db.exec("INSERT INTO korent_ci_items (name) VALUES (?)", &.{.{ .text = "alpha" }});

    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const row = (try db.queryOne(arena_state.allocator(), "SELECT name FROM korent_ci_items WHERE name = ?", &.{.{ .text = "alpha" }})).?;
    try std.testing.expectEqualStrings("alpha", try row.get([]const u8, 0, arena_state.allocator()));

    // Verify rollback inside pooled transaction
    const tx = try db.begin();
    defer tx.release();
    _ = try tx.exec("INSERT INTO korent_ci_items (name) VALUES (?)", &.{.{ .text = "rolled-back" }});
    try tx.rollback();

    const missing = try db.queryOne(arena_state.allocator(), "SELECT name FROM korent_ci_items WHERE name = ?", &.{.{ .text = "rolled-back" }});
    try std.testing.expect(missing == null);
}

test "model fields accept callable Zig functions in .default (Uuid.v4, zero-arg, and allocator generators)" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const Gen = struct {
        var seq: i32 = 100;

        fn defaultRole() []const u8 {
            return "member";
        }

        fn nextScore() i32 {
            seq += 1;
            return seq;
        }

        fn defaultActive() bool {
            return true;
        }

        fn makeToken(alloc: std.mem.Allocator) ![]const u8 {
            return std.fmt.allocPrint(alloc, "tok_{d}", .{seq});
        }
    };
    Gen.seq = 100;

    const Profile = struct {
        pub const table_name = "profiles";

        id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
        username: m.CharField(.{ .max_len = 50 }),
        role: m.CharField(.{ .max_len = 24, .default = Gen.defaultRole }),
        score: m.IntField(.{ .default = Gen.nextScore }),
        token: m.TextField(.{ .default = Gen.makeToken }),
        active: m.BoolField(.{ .default = Gen.defaultActive }),
    };

    const db = try korent.db.connect(io, allocator, korent.Sqlite(":memory:"));
    defer db.deinit();

    var s = korent.Schema{ .db = db, .allocator = allocator };
    try s.sync(Profile);

    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // 1. Omit all defaulted fields — every callable generator runs automatically!
    const p1 = try korent.Model(Profile).createWithAllocator(db, arena, .{
        .username = "ada",
    });
    const p2 = try korent.Model(Profile).createWithAllocator(db, arena, .{
        .username = "grace",
    });

    try std.testing.expect(!std.mem.eql(u8, &p1.id.value.bytes, &p2.id.value.bytes));
    try std.testing.expectEqualStrings("member", p1.role.value);
    try std.testing.expectEqual(@as(i32, 101), p1.score.value);
    try std.testing.expectEqualStrings("tok_101", p1.token.value);
    try std.testing.expect(p1.active.value);

    try std.testing.expectEqual(@as(i32, 102), p2.score.value);
    try std.testing.expectEqualStrings("tok_102", p2.token.value);

    // 2. Explicit values override the default function
    const custom_id = korent.Uuid.v4(io);
    const p3 = try korent.Model(Profile).createWithAllocator(db, arena, .{
        .id = custom_id,
        .username = "linus",
        .role = "admin",
        .score = @as(i32, 999),
        .token = "manual_tok",
        .active = false,
    });
    try std.testing.expectEqualSlices(u8, &custom_id.bytes, &p3.id.value.bytes);
    try std.testing.expectEqualStrings("admin", p3.role.value);
    try std.testing.expectEqual(@as(i32, 999), p3.score.value);
    try std.testing.expectEqualStrings("manual_tok", p3.token.value);
    try std.testing.expect(!p3.active.value);
}

test "models.ChoiceField and general model fields generate DDL, validate, and work with SQLite" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const Product = struct {
        pub const table_name = "products";

        id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
        slug: m.SlugField(.{ .max_len = 80, .unique = true }),
        status: m.ChoiceField(&.{ "draft", "published", "archived" }, .{ .default = "draft", .index = true }),
        tier: m.ChoicesField(&.{ "free", "pro" }, .{ .default = "free" }),
        price: m.DecimalField(.{ .precision = 10, .scale = 2, .default = "0.00" }),
        rating: m.FloatField(.{ .min = 0.0, .max = 5.0, .default = 0.0 }),
        website: ?m.UrlField(.{}) = null,
        support_phone: ?m.PhoneField(.{}) = null,
        release_date: ?m.DateField(.{}) = null,
        metadata: m.JsonField(.{ .default = "{}" }),
        views: m.BigIntField(.{ .default = 0 }),
        priority: m.SmallIntField(.{ .default = 1 }),
        stock: m.PositiveIntField(.{ .default = 0 }),
    };

    // 1. Verify generated CREATE TABLE DDL
    const ddl = comptime m.createTableSql(Product);
    try std.testing.expect(std.mem.indexOf(u8, ddl, "slug VARCHAR(80) NOT NULL UNIQUE") != null);
    try std.testing.expect(std.mem.indexOf(u8, ddl, "status VARCHAR(9) NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'published', 'archived'))") != null);
    try std.testing.expect(std.mem.indexOf(u8, ddl, "tier VARCHAR(4) NOT NULL DEFAULT 'free' CHECK (tier IN ('free', 'pro'))") != null);
    try std.testing.expect(std.mem.indexOf(u8, ddl, "price NUMERIC(10, 2) NOT NULL DEFAULT 0.00") != null);
    try std.testing.expect(std.mem.indexOf(u8, ddl, "rating DOUBLE PRECISION NOT NULL DEFAULT 0") != null);
    try std.testing.expect(std.mem.indexOf(u8, ddl, "website VARCHAR(2048)") != null);
    try std.testing.expect(std.mem.indexOf(u8, ddl, "support_phone VARCHAR(20)") != null);
    try std.testing.expect(std.mem.indexOf(u8, ddl, "release_date DATE") != null);
    try std.testing.expect(std.mem.indexOf(u8, ddl, "metadata JSONB NOT NULL DEFAULT '{}'") != null);
    try std.testing.expect(std.mem.indexOf(u8, ddl, "views BIGINT NOT NULL DEFAULT 0") != null);
    try std.testing.expect(std.mem.indexOf(u8, ddl, "priority SMALLINT NOT NULL DEFAULT 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, ddl, "stock INTEGER NOT NULL DEFAULT 0") != null);

    // 2. Verify runtime validation on all new fields
    var valid_errs: std.ArrayList(korent.validation.FieldError) = .empty;
    defer valid_errs.deinit(allocator);
    const ok_product = Product{
        .id = .{ .value = korent.Uuid.v4(io) },
        .slug = .{ .value = "korent-pro-plan" },
        .status = .{ .value = "published" },
        .tier = .{ .value = "pro" },
        .price = .{ .value = "19.99" },
        .rating = .{ .value = 4.8 },
        .website = .{ .value = "https://korent.dev" },
        .support_phone = .{ .value = "+1-555-010-9999" },
        .release_date = .{ .value = "2026-12-21" },
        .metadata = .{ .value = "{\"featured\":true}" },
        .views = .{ .value = 42 },
        .priority = .{ .value = 2 },
        .stock = .{ .value = 10 },
    };
    try korent.validation.validateStruct(allocator, ok_product, "", &valid_errs);
    try std.testing.expectEqual(@as(usize, 0), valid_errs.items.len);

    var bad_errs: std.ArrayList(korent.validation.FieldError) = .empty;
    defer bad_errs.deinit(allocator);
    const bad_product = Product{
        .id = .{ .value = korent.Uuid.v4(io) },
        .slug = .{ .value = "Invalid Slug!" },
        .status = .{ .value = "deleted" },
        .tier = .{ .value = "enterprise" },
        .price = .{ .value = "19.999" },
        .rating = .{ .value = 9.5 },
        .website = .{ .value = "ftp://bad" },
        .support_phone = .{ .value = "12" },
        .release_date = .{ .value = "2026-02-30" },
        .metadata = .{ .value = "{not-json}" },
        .views = .{ .value = 0 },
        .priority = .{ .value = 1 },
        .stock = .{ .value = -5 },
    };
    try korent.validation.validateStruct(allocator, bad_product, "", &bad_errs);
    try std.testing.expectEqual(@as(usize, 10), bad_errs.items.len);

    // 3. Verify live SQLite Schema.sync + CRUD + SQL CHECK constraint enforcement
    const db = try korent.db.connect(io, allocator, korent.Sqlite(":memory:"));
    defer db.deinit();

    var s = korent.Schema{ .db = db, .allocator = allocator };
    try s.sync(Product);

    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const created = try korent.Model(Product).createWithAllocator(db, arena, .{
        .slug = "starter-pack",
        .status = "published",
        .price = "49.25",
        .rating = @as(f64, 4.5),
        .website = "https://example.com",
        .release_date = "2026-12-21",
        .metadata = "{\"tag\":\"new\"}",
    });
    try std.testing.expectEqualStrings("published", created.status.value);
    try std.testing.expectEqualStrings("free", created.tier.value);
    try std.testing.expectEqualStrings("49.25", created.price.value);
    try std.testing.expectEqual(@as(f64, 4.5), created.rating.value);
    try std.testing.expectEqualStrings("2026-12-21", created.release_date.?.value);
    try std.testing.expectEqualStrings("{\"tag\":\"new\"}", created.metadata.value);

    // Invalid choice value is rejected by the SQLite CHECK constraint
    try std.testing.expectError(
        error.SqliteStepFailed,
        korent.Model(Product).createWithAllocator(db, arena, .{
            .slug = "bad-status",
            .status = "invalid_status",
        }),
    );

    // 4. Verify Blueprint imperative helpers
    var bp = korent.Blueprint.init(arena, "orders");
    _ = (try bp.uuid("id")).primary();
    _ = (try bp.choice("status", &.{ "pending", "paid", "failed" })).default("'pending'");
    _ = try bp.decimal("total", 12, 2);
    _ = try bp.float("tax_rate");
    _ = try bp.date("ordered_on");
    _ = try bp.json("payload");
    _ = try bp.smallInt("attempts");
    const bp_sql = try bp.toCreateSql();
    try std.testing.expect(std.mem.indexOf(u8, bp_sql, "status VARCHAR(7) NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'paid', 'failed'))") != null);
    try std.testing.expect(std.mem.indexOf(u8, bp_sql, "total NUMERIC(12, 2) NOT NULL") != null);
    try std.testing.expect(std.mem.indexOf(u8, bp_sql, "tax_rate DOUBLE PRECISION NOT NULL") != null);
    try std.testing.expect(std.mem.indexOf(u8, bp_sql, "ordered_on DATE NOT NULL") != null);
    try std.testing.expect(std.mem.indexOf(u8, bp_sql, "payload JSONB NOT NULL") != null);
    try std.testing.expect(std.mem.indexOf(u8, bp_sql, "attempts SMALLINT NOT NULL") != null);
}

test "Query.whereJson* filters nested JSON objects and arrays across Postgres, SQLite, and MySQL" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const Event = struct {
        pub const table_name = "json_events";

        id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
        title: m.CharField(.{ .max_len = 80 }),
        metadata: m.JsonField(.{ .default = "{}" }),
    };

    const db = try korent.db.connect(io, allocator, korent.Sqlite(":memory:"));
    defer db.deinit();

    var s = korent.Schema{ .db = db, .allocator = allocator };
    try s.sync(Event);

    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // 1. Verify SQL generation across PostgreSQL, SQLite, and MySQL
    const base_q = korent.Query(Event).init(db, arena)
        .whereJsonEq(.metadata, "address.city", "Lagos")
        .whereJsonGte(.metadata, "score", 80)
        .whereJsonEq(.metadata, "tags.0", "zig")
        .whereJsonExists(.metadata, "verified");

    const pg_sql = try base_q.buildFilteredSqlForDialect(.postgres);
    try std.testing.expectEqualStrings(
        "SELECT id, title, metadata FROM json_events WHERE metadata#>>'{address,city}' = $1 AND CAST(metadata->>'score' AS BIGINT) >= $2 AND metadata#>>'{tags,0}' = $3 AND metadata->>'verified' IS NOT NULL",
        pg_sql,
    );

    const sqlite_sql = try base_q.buildFilteredSqlForDialect(.sqlite);
    try std.testing.expectEqualStrings(
        "SELECT id, title, metadata FROM json_events WHERE json_extract(metadata, '$.address.city') = ? AND json_extract(metadata, '$.score') >= ? AND json_extract(metadata, '$.tags[0]') = ? AND json_extract(metadata, '$.verified') IS NOT NULL",
        sqlite_sql,
    );

    const mysql_sql = try base_q.buildFilteredSqlForDialect(.mysql);
    try std.testing.expectEqualStrings(
        "SELECT id, title, metadata FROM json_events WHERE JSON_UNQUOTE(JSON_EXTRACT(metadata, '$.address.city')) = ? AND JSON_EXTRACT(metadata, '$.score') >= ? AND JSON_UNQUOTE(JSON_EXTRACT(metadata, '$.tags[0]')) = ? AND JSON_EXTRACT(metadata, '$.verified') IS NOT NULL",
        mysql_sql,
    );

    // Unsafe JSON paths are rejected with InvalidJsonPath
    const bad_q = korent.Query(Event).init(db, arena).whereJsonEq(.metadata, "a'; DROP TABLE users;--", "x");
    try std.testing.expectError(error.InvalidJsonPath, bad_q.buildFilteredSqlForDialect(.postgres));
    try std.testing.expectError(error.InvalidJsonPath, bad_q.buildFilteredSqlForDialect(.sqlite));

    // 2. Verify live SQLite execution on nested JSON objects, arrays, numbers, booleans, LIKE, and exists
    _ = try korent.Model(Event).createWithAllocator(db, arena, .{
        .title = "Zig Conf",
        .metadata = "{\"address\":{\"city\":\"Lagos\"},\"score\":95,\"featured\":true,\"tags\":[\"zig\",\"web\"],\"verified\":1}",
    });
    _ = try korent.Model(Event).createWithAllocator(db, arena, .{
        .title = "Rust Meet",
        .metadata = "{\"address\":{\"city\":\"Lagos\"},\"score\":60,\"featured\":false,\"tags\":[\"rust\"]}",
    });
    _ = try korent.Model(Event).createWithAllocator(db, arena, .{
        .title = "London Summit",
        .metadata = "{\"address\":{\"city\":\"London\"},\"score\":92,\"featured\":true,\"tags\":[\"zig\"]}",
    });

    const matched = try base_q.all();
    try std.testing.expectEqual(@as(usize, 1), matched.len);
    try std.testing.expectEqualStrings("Zig Conf", matched[0].title.value);

    const featured_count = try korent.Query(Event).init(db, arena)
        .whereJsonEq(.metadata, "featured", true)
        .countFiltered();
    try std.testing.expectEqual(@as(i64, 2), featured_count);

    const like_match = try korent.Query(Event).init(db, arena)
        .whereJsonLike(.metadata, "address.city", "Lon%")
        .first();
    try std.testing.expect(like_match != null);
    try std.testing.expectEqualStrings("London Summit", like_match.?.title.value);
}

test "Query.page, Query.update, and Query.delete use chained where* filters without raw SQL" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const Task = struct {
        pub const table_name = "fluent_tasks";

        id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
        title: m.CharField(.{ .max_len = 80 }),
        status: m.ChoiceField(&.{ "todo", "done" }, .{ .default = "todo" }),
        priority: m.IntField(.{ .default = 1 }),
    };

    const db = try korent.db.connect(io, allocator, korent.Sqlite(":memory:"));
    defer db.deinit();

    var s = korent.Schema{ .db = db, .allocator = allocator };
    try s.sync(Task);

    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    _ = try korent.Model(Task).createWithAllocator(db, arena, .{ .title = "T1", .status = "todo", .priority = @as(i32, 1) });
    _ = try korent.Model(Task).createWithAllocator(db, arena, .{ .title = "T2", .status = "todo", .priority = @as(i32, 2) });
    _ = try korent.Model(Task).createWithAllocator(db, arena, .{ .title = "T3", .status = "todo", .priority = @as(i32, 3) });
    _ = try korent.Model(Task).createWithAllocator(db, arena, .{ .title = "T4", .status = "done", .priority = @as(i32, 4) });

    // 1. Fluent pagination with chained .whereEq + .orderBy
    const p1 = try korent.Query(Task).init(db, arena)
        .whereEq(.status, "todo")
        .orderBy(.priority, .asc)
        .page(1, 2);
    try std.testing.expectEqual(@as(i64, 3), p1.total);
    try std.testing.expectEqual(@as(usize, 2), p1.total_pages);
    try std.testing.expectEqual(@as(usize, 2), p1.items.len);
    try std.testing.expectEqualStrings("T1", p1.items[0].title.value);
    try std.testing.expectEqualStrings("T2", p1.items[1].title.value);

    const p2 = try korent.Query(Task).init(db, arena)
        .whereEq(.status, "todo")
        .orderBy(.priority, .asc)
        .page(2, 2);
    try std.testing.expectEqual(@as(usize, 1), p2.items.len);
    try std.testing.expectEqualStrings("T3", p2.items[0].title.value);

    // 2. Fluent bulk update with chained .whereEq + .whereGte
    const updated_count = try korent.Query(Task).init(db, arena)
        .whereEq(.status, "todo")
        .whereGte(.priority, @as(i32, 2))
        .update(.{ .status = "done" });
    try std.testing.expectEqual(@as(usize, 2), updated_count);

    const remaining_todo = try korent.Query(Task).init(db, arena)
        .whereEq(.status, "todo")
        .countFiltered();
    try std.testing.expectEqual(@as(i64, 1), remaining_todo);

    // 3. Fluent bulk delete with chained .whereEq
    const deleted_count = try korent.Query(Task).init(db, arena)
        .whereEq(.status, "done")
        .delete();
    try std.testing.expectEqual(@as(usize, 3), deleted_count);

    const remaining_total = try korent.Query(Task).init(db, arena).countFiltered();
    try std.testing.expectEqual(@as(i64, 1), remaining_total);
}

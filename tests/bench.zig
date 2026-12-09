//! Micro-benchmark suite for Korent's hot paths (`zig build bench -Doptimize=ReleaseFast`).
//! Measures throughput (ops/sec and ns/op) for UUID parsing/formatting, HS256 JWT
//! signing/verification, MemoryCache operations, SQL query building, Kora template
//! rendering, and static MIME lookup.

const std = @import("std");
const korent = @import("korent");

const BenchUser = struct {
    pub const table_name = "users";
    pub const hidden = .{"password_hash"};
    id: korent.Uuid,
    email: []const u8,
    name: []const u8,
    password_hash: []const u8,
};

fn printResult(name: []const u8, iters: usize, elapsed_ns: i64) void {
    const ns_f: f64 = @floatFromInt(elapsed_ns);
    const iters_f: f64 = @floatFromInt(iters);
    const ns_per_op = ns_f / iters_f;
    const ops_per_sec = if (ns_f > 0) (iters_f * 1_000_000_000.0) / ns_f else 0;
    std.debug.print("{s:<30} {d:>10} iters | {d:>8.1} ns/op | {d:>11.0} ops/s\n", .{
        name,
        iters,
        ns_per_op,
        ops_per_sec,
    });
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    std.debug.print("\nKorent Hot-Path Benchmarks\n", .{});
    std.debug.print("--------------------------------------------------------------------------\n", .{});

    // 1. UUID parse & format
    {
        var sample_buf = "550e8400-e29b-41d4-a716-446655440000".*;
        std.mem.doNotOptimizeAway(&sample_buf);
        const sample: []const u8 = &sample_buf;
        const iters: usize = 500_000;
        const t0 = std.Io.Clock.awake.now(io).nanoseconds;
        var checksum: u8 = 0;
        for (0..iters) |_| {
            std.mem.doNotOptimizeAway(&sample_buf);
            const u = try korent.Uuid.parse(sample);
            var buf: [36]u8 = undefined;
            const s = u.toString(&buf);
            checksum ^= s[0];
        }
        const elapsed: i64 = @intCast(std.Io.Clock.awake.now(io).nanoseconds - t0);
        std.mem.doNotOptimizeAway(&checksum);
        printResult("Uuid.parse + toString", iters, elapsed);
    }

    // 2. JWT sign & verify
    {
        const secret = "korent-benchmark-secret-key-32bytes!";
        const claims = korent.jwt.Claims{
            .sub = "550e8400-e29b-41d4-a716-446655440000",
            .role = "admin",
            .jti = "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d",
            .iat = 1_700_000_000,
            .exp = 1_900_000_000,
        };
        const iters: usize = 50_000;

        const t0 = std.Io.Clock.awake.now(io).nanoseconds;
        var last_len: usize = 0;
        for (0..iters) |_| {
            const tok = try korent.jwt.sign(allocator, secret, claims);
            last_len = tok.len;
            allocator.free(tok);
        }
        const sign_elapsed: i64 = @intCast(std.Io.Clock.awake.now(io).nanoseconds - t0);
        std.mem.doNotOptimizeAway(&last_len);
        printResult("jwt.sign (HS256)", iters, sign_elapsed);

        const sample_tok = try korent.jwt.sign(allocator, secret, claims);
        defer allocator.free(sample_tok);

        const t1 = std.Io.Clock.awake.now(io).nanoseconds;
        for (0..iters) |_| {
            const verified = try korent.jwt.verifyAt(allocator, secret, sample_tok, 1_700_000_100);
            korent.jwt.freeClaims(allocator, verified);
        }
        const verify_elapsed: i64 = @intCast(std.Io.Clock.awake.now(io).nanoseconds - t1);
        printResult("jwt.verifyAt (HS256)", iters, verify_elapsed);
    }

    // 3. MemoryCache set (in-place update) & get
    {
        var cache = korent.MemoryCacheStore.init(io, allocator, 1024);
        defer cache.deinit();
        try cache.setAt("session:42", "{\"user_id\":42,\"role\":\"admin\"}", 300, 1000);

        const iters: usize = 200_000;
        const t0 = std.Io.Clock.awake.now(io).nanoseconds;
        for (0..iters) |_| {
            try cache.setAt("session:42", "{\"user_id\":42,\"role\":\"admin\"}", 300, 1000);
        }
        const set_elapsed: i64 = @intCast(std.Io.Clock.awake.now(io).nanoseconds - t0);
        printResult("MemoryCache.setAt (same-len)", iters, set_elapsed);

        const t1 = std.Io.Clock.awake.now(io).nanoseconds;
        for (0..iters) |_| {
            const val = (try cache.getAt(allocator, "session:42", 1000)).?;
            allocator.free(val);
        }
        const get_elapsed: i64 = @intCast(std.Io.Clock.awake.now(io).nanoseconds - t1);
        printResult("MemoryCache.getAt (hit)", iters, get_elapsed);
    }

    // 4. SQL Query builder (ProjectedQuery.buildSql)
    {
        const iters: usize = 200_000;
        const Q = korent.Query(BenchUser);
        const q = (Q{ .allocator = allocator }).orderBy(.email, .asc).limit(25).offset(50);

        const t0 = std.Io.Clock.awake.now(io).nanoseconds;
        for (0..iters) |_| {
            const sql = try q.buildSql("email = $1");
            allocator.free(sql);
        }
        const elapsed: i64 = @intCast(std.Io.Clock.awake.now(io).nanoseconds - t0);
        printResult("Query.buildSql", iters, elapsed);
    }

    // 5. Kora template engine (loop + HTML escaping)
    {
        var eng = korent.Kora.init(allocator);
        defer eng.deinit();
        const tmpl =
            \\<h1>{ title }</h1>
            \\<ul>@for (item in items) {<li>{ item }</li>}</ul>
        ;
        const items = [_][]const u8{
            "Alpha <safe>",
            "Beta & Co",
            "Gamma plain text without escapes",
            "Delta \"quoted\"",
            "Epsilon plain text without escapes",
        };
        const iters: usize = 20_000;
        const t0 = std.Io.Clock.awake.now(io).nanoseconds;
        for (0..iters) |_| {
            const html = try eng.renderString(tmpl, .{ .title = "Korent Bench", .items = items[0..] });
            allocator.free(html);
        }
        const elapsed: i64 = @intCast(std.Io.Clock.awake.now(io).nanoseconds - t0);
        printResult("Kora.renderString (5-row)", iters, elapsed);

        try eng.addTemplate("bench.kora", tmpl);
        const t1 = std.Io.Clock.awake.now(io).nanoseconds;
        for (0..iters) |_| {
            const html = try eng.render("bench.kora", .{ .title = "Korent Bench", .items = items[0..] });
            allocator.free(html);
        }
        const cached_elapsed: i64 = @intCast(std.Io.Clock.awake.now(io).nanoseconds - t1);
        printResult("Kora.render (AST-cached)", iters, cached_elapsed);
    }

    // 6. Static MIME type lookup
    {
        const paths = [_][]const u8{
            "assets/app.js",
            "styles/main.css",
            "images/logo.webp",
            "fonts/inter.woff2",
            "index.html",
        };
        const iters: usize = 500_000;
        const t0 = std.Io.Clock.awake.now(io).nanoseconds;
        var sum: usize = 0;
        for (0..iters) |i| {
            const ct = korent.static.mimeType(paths[i % paths.len]);
            sum +%= @intFromEnum(ct);
        }
        const elapsed: i64 = @intCast(std.Io.Clock.awake.now(io).nanoseconds - t0);
        std.mem.doNotOptimizeAway(&sum);
        printResult("static.mimeType", iters, elapsed);
    }

    std.debug.print("--------------------------------------------------------------------------\n\n", .{});
}

const std = @import("std");
const manifest = @import("build.zig.zon");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const httpz_dep = b.dependency("httpz", .{
        .target = target,
        .optimize = optimize,
    });

    const pg_dep = b.dependency("pg", .{
        .target = target,
        .optimize = optimize,
    });

    const sqlite3_dep = b.dependency("sqlite3", .{});

    // 1. Expose Korent as a reusable Zig module
    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", manifest.version);
    const build_options_mod = build_options.createModule();

    const korent_mod = b.addModule("korent", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "httpz", .module = httpz_dep.module("httpz") },
            .{ .name = "pg", .module = pg_dep.module("pg") },
            .{ .name = "build_options", .module = build_options_mod },
        },
    });
    korent_mod.addCSourceFile(.{
        .file = sqlite3_dep.path("sqlite3.c"),
        .flags = &.{
            "-DSQLITE_THREADSAFE=1",
            "-DSQLITE_ENABLE_FTS5",
            "-DSQLITE_ENABLE_JSON1",
            "-DSQLITE_OMIT_LOAD_EXTENSION",
        },
    });

    // 2. Build the minimal example app
    const example = b.addExecutable(.{
        .name = "minimal",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/minimal/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "korent", .module = korent_mod },
            },
        }),
    });
    b.installArtifact(example);

    const run_cmd = b.addRunArtifact(example);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run the minimal Korent example");
    run_step.dependOn(&run_cmd.step);

    // 2b. Build the full blog-api reference app
    const blog_exe = b.addExecutable(.{
        .name = "blog-api",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/blog-api/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "korent", .module = korent_mod },
            },
        }),
    });
    b.installArtifact(blog_exe);

    const run_blog_cmd = b.addRunArtifact(blog_exe);
    run_blog_cmd.step.dependOn(b.getInstallStep());
    run_blog_cmd.addPassthruArgs();
    const run_blog_step = b.step("run-blog", "Run the Korent blog-api reference app");
    run_blog_step.dependOn(&run_blog_cmd.step);

    // 2c. Build standalone `korent` CLI binary (`zig build cli`)
    const cli_exe = b.addExecutable(.{
        .name = "korent",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/cli_main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "korent", .module = korent_mod },
            },
        }),
    });
    const install_cli = b.addInstallArtifact(cli_exe, .{});
    const cli_step = b.step("cli", "Build standalone korent CLI binary");
    cli_step.dependOn(&install_cli.step);

    // 3. Framework unit & integration tests (in tests/)
    const test_mod = b.createModule(.{
        .root_source_file = b.path("tests/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "korent", .module = korent_mod },
            .{ .name = "httpz", .module = httpz_dep.module("httpz") },
        },
    });
    const lib_tests = b.addTest(.{ .root_module = test_mod });
    const run_tests = b.addRunArtifact(lib_tests);
    const test_step = b.step("test", "Run Korent unit tests");
    test_step.dependOn(&run_tests.step);

    // 4. Hot-path micro-benchmarks (`zig build bench -Doptimize=ReleaseFast`)
    const bench_exe = b.addExecutable(.{
        .name = "korent-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/bench.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "korent", .module = korent_mod },
            },
        }),
    });
    const run_bench = b.addRunArtifact(bench_exe);
    const bench_step = b.step("bench", "Run Korent hot-path micro-benchmarks");
    bench_step.dependOn(&run_bench.step);
}
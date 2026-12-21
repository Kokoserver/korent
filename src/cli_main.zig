//! Standalone `korent` CLI entrypoint for project scaffolding (`korent new <app-name> [--simple]`).

const std = @import("std");
const korent = @import("korent");

pub const version = korent.version;

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.next();

    const cmd = args.next() orelse {
        printUsage();
        return;
    };

    if (std.mem.eql(u8, cmd, "new")) {
        var app_name: ?[]const u8 = null;
        var template: korent.cli.ScaffoldTemplate = .full;
        while (args.next()) |arg| {
            if (std.mem.eql(u8, arg, "--simple") or std.mem.eql(u8, arg, "-s")) {
                template = .simple;
            } else if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
                printUsage();
                return;
            } else if (app_name == null) {
                app_name = arg;
            }
        }
        const name = app_name orelse {
            std.debug.print("Usage: korent new <app-name|.> [--simple]\n", .{});
            return;
        };
        try korent.cli.scaffoldAppWithTemplate(io, allocator, name, template);
    } else if (std.mem.eql(u8, cmd, "make:migration")) {
        try korent.cli.runMakeMigrationArgs(io, allocator, &args);
    } else if (std.mem.eql(u8, cmd, "make:app") or std.mem.eql(u8, cmd, "create:app") or std.mem.eql(u8, cmd, "--app")) {
        try korent.cli.runMakeAppArgs(io, allocator, &args);
    } else if (std.mem.eql(u8, cmd, "test")) {
        korent.cli.runTestArgs(io, allocator, &args) catch |err| switch (err) {
            error.TestsFailed => std.process.exit(1),
            else => return err,
        };
    } else if (std.mem.eql(u8, cmd, "deploy")) {
        try korent.cli.runDeployArgs(io, allocator, &args);
    } else if (std.mem.eql(u8, cmd, "install")) {
        try korent.cli.runInstallArgs(io, allocator, &args);
    } else if (std.mem.eql(u8, cmd, "update") or std.mem.eql(u8, cmd, "upgrade")) {
        try korent.cli.runUpdateArgs(io, allocator, &args);
    } else if (std.mem.eql(u8, cmd, "dev")) {
        var ts_out: ?[]const u8 = null;
        var valibot_out: ?[]const u8 = null;
        var incremental: bool = true;
        while (args.next()) |arg| {
            if (std.mem.eql(u8, arg, "--ts")) {
                ts_out = args.next();
            } else if (std.mem.eql(u8, arg, "--valibot")) {
                valibot_out = args.next();
            } else if (std.mem.eql(u8, arg, "--no-incremental")) {
                incremental = false;
            }
        }
        try korent.dev.run(io, allocator, .{
            .ts_out = ts_out,
            .valibot_out = valibot_out,
            .incremental = incremental,
        });
    } else if (std.mem.eql(u8, cmd, "--version") or std.mem.eql(u8, cmd, "-v") or std.mem.eql(u8, cmd, "version")) {
        std.debug.print("korent {s}\n", .{version});
    } else if (std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h") or std.mem.eql(u8, cmd, "help")) {
        printUsage();
    } else {
        std.debug.print("Unknown command: {s}\n\n", .{cmd});
        printUsage();
    }
}

fn printUsage() void {
    std.debug.print(
        \\korent {s} - Batteries-included Zig 0.17 web framework CLI
        \\
        \\Usage:
        \\  korent new <app-name|.>               Scaffold a full modular Korent project (use `.` for current directory)
        \\  korent new <app-name|.> --simple      Scaffold a minimal single-file starter
        \\  korent install [version-or-ref]       Add/update the korent dependency in build.zig.zon
        \\  korent update [version]               Update the korent CLI to the latest release
        \\  korent make:app <name> [--dir <src/apps>] [--version <v1>]
        \\  korent --app <name>                   Generate a domain module inside src/apps/<name>/
        \\  korent make:migration <name> [--create <table> | --table <table>] [--dir <path>]
        \\                                        Generate a Laravel-style Blueprint migration file
        \\  korent deploy <fly|railway|vps> [--app <name>] [--region <iad>] [--domain <host>] [--bin <name>]
        \\                                        Generate production Dockerfile & deployment config
        \\  korent dev [--ts <api.ts>] [--valibot <schemas.ts>] [--no-incremental]  Watch src/ & auto-reload
        \\  korent test [zig-build-args...]       Run the project test suite (`zig build test`)
        \\  korent version                        Show CLI version
        \\  korent help                           Show this help message
        \\
        \\App binaries compiled with Korent also support:
        \\  serve | worker | migrate | migrate:rollback | make:migration | routes | gen:ts [out.ts] | gen:valibot [out.ts] | dev
        \\
    , .{version});
}

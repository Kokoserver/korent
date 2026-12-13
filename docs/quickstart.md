# Quickstart

## 1. Install Korent (Zig 0.16.0)

```bash
mkdir my-api && cd my-api
zig init
zig fetch --save "git+https://github.com/Kokoserver/korent#v0.10.0"
```

Wire Korent into `build.zig`:

```zig
const korent_dep = b.dependency("korent", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("korent", korent_dep.module("korent"));
```

## 2. Write `src/main.zig`

```zig
const std = @import("std");
const korent = @import("korent");

fn hello(ctx: *korent.Context) !void {
    try ctx.ok(.{ .message = "Hello from Korent!" });
}

pub fn main(init: std.process.Init) !void {
    var env = try korent.Env.load(init, ".env");
    defer env.deinit();

    var app = korent.Korent(.{
        .port = env.getInt(u16, "PORT", 8080),
        .cors = korent.Cors(.{}),
        .docs = korent.Docs(.{ .title = "My API" }),
        .routes = korent.Routes(.{
            korent.Get("/", hello),
        }),
    });
    defer app.deinit();
    try app.run(init);
}
```

## 3. Run

```bash
zig build run -- routes   # List mounted routes
zig build run -- serve    # Start HTTP server + /docs + /health + /ready
```

Open `http://127.0.0.1:8080/docs` for interactive OpenAPI 3.1 documentation.

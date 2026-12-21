# Quickstart

## 1. Install Korent

### Optional: Install the `korent` CLI

```bash
# macOS / Linux
curl -fsSL https://kokoserver.github.io/korent/install.sh | sh

# Windows (PowerShell)
irm https://kokoserver.github.io/korent/install.ps1 | iex

# Scaffold a new app
korent new my-api
```

To uninstall the CLI later:

```bash
# macOS / Linux
curl -fsSL https://kokoserver.github.io/korent/uninstall.sh | sh

# Windows (PowerShell)
irm https://kokoserver.github.io/korent/uninstall.ps1 | iex
```

### Supported Zig Versions

| Zig | Korent | Branch | Status |
| --- | --- | --- | --- |
| `0.17.x` | | `main` | Development |
| `0.17.x` | [`v0.16.10`](https://github.com/Kokoserver/korent/releases/tag/v0.16.10) | | **Latest** |
| `0.16.0` | [`v0.10.0`](https://github.com/Kokoserver/korent/releases/tag/v0.10.0) | [`zig-0.16.0`](https://github.com/Kokoserver/korent/tree/zig-0.16.0) | Legacy |

```bash
mkdir my-api && cd my-api
zig init
# Zig 0.17.x (latest)
zig fetch --save "git+https://github.com/Kokoserver/korent#v0.16.10"
# Or for Zig 0.16.0:
# zig fetch --save "git+https://github.com/Kokoserver/korent#v0.10.0"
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

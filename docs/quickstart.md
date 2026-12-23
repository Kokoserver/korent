# Quickstart

Build and run a JSON API locally with Zig 0.17.0. Check your toolchain with `zig version`. The simple starter needs no database or Redis.

## Install the CLI

Download the matching binary from [GitHub Releases](https://github.com/Kokoserver/korent/releases) and place it on your `PATH`, or use a platform installer.

**Linux (x86-64) and macOS (Apple silicon)**

```sh
curl -fsSL https://kokoserver.github.io/korent/install.sh | sh
```

**Windows (x86-64, PowerShell)**

```powershell
irm https://kokoserver.github.io/korent/install.ps1 | iex
```

Verify the installation with `korent version`. The default install directory is `~/.local/bin` on Linux and macOS and `$HOME\.korent\bin` on Windows.

### Build the CLI from source

```sh
git clone https://github.com/Kokoserver/korent.git
cd korent
zig build cli
```

The executable is in `zig-out/bin/`. Add that directory to your `PATH` or invoke the executable by its full path. When using a CLI built from an unreleased checkout, pass a published tag or an explicit Git ref to `korent install`.

## Create and run a project

```sh
korent new my-api --simple
cd my-api
korent install
zig build run -- serve
```

`korent new` writes the project files. `korent install` fetches the framework dependency into `build.zig.zon`, using the release tag that matches the CLI version by default.

In a second terminal, request the starter endpoint.

```sh
curl http://127.0.0.1:8080/
```

In Windows PowerShell, use `curl.exe http://127.0.0.1:8080/` or open the URL in your browser.

```json
{"message":"Hello from Korent!"}
```

| URL | Purpose |
| --- | --- |
| [`/docs`](http://127.0.0.1:8080/docs) | Interactive Scalar API reference |
| [`/openapi.json`](http://127.0.0.1:8080/openapi.json) | OpenAPI 3.1 document |
| [`/health`](http://127.0.0.1:8080/health) | Liveness endpoint |

Use `korent dev` for automatic rebuilds and restarts during development. See the [CLI reference](cli.md#development-watcher).

## Add Korent to an existing Zig project

From a project with a `build.zig.zon`, fetch a release that matches your Zig version. This example pins v0.16.16 for Zig 0.17.0. See the [website quickstart](https://kokoserver.github.io/korent/docs/quickstart#existing-project) for the tag used by the current website build.

```sh
zig fetch --save "git+https://github.com/Kokoserver/korent#v0.16.16"
```

In `build.zig`, add the Korent module to your executable. Use the same `target` and `optimize` options that you passed to its root module.

```zig
const korent_dep = b.dependency("korent", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("korent", korent_dep.module("korent"));
```

Set `src/main.zig` to the following example.

```zig
const std = @import("std");
const korent = @import("korent");

const Greeting = struct {
    message: []const u8,
};

fn hello() !Greeting {
    return .{ .message = "Hello from Korent!" };
}

pub fn main(init: std.process.Init) !void {
    var app = korent.Korent(.{
        .port = 8080,
        .docs = korent.Docs(.{ .title = "My API" }),
        .routes = korent.Routes(.{
            korent.Get("/", hello),
        }),
    });
    defer app.deinit();

    try app.run(init);
}
```

Run `zig build run` if your build defines a `run` step. Otherwise, run `zig build` and start the installed executable from `zig-out/bin/`. Korent serializes `Greeting` as JSON and uses the return type to describe the response in OpenAPI.

## Next steps

- [Routing and extractors](routing.md) covers typed path parameters, query parameters, and request bodies.
- [Project structure](project-structure.md) explains how to organize domains and versioned routes.
- [Deployment](deployment.md) covers static builds, runtime configuration, and health probes.

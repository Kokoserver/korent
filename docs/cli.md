# Command-line reference

The standalone `korent` executable creates and manages projects. A compiled Korent application accepts subcommands through `app.run(init)`. The application examples use the scaffold's `run` build step.

## Project commands

| Command | Purpose |
| --- | --- |
| `korent new <name> [--simple]` | Scaffold a modular project or a single-file starter. Use `.` for the current directory. |
| `korent install [version-or-ref]` | Fetch Korent into `build.zig.zon`. The default ref is the release tag matching the CLI version. |
| `korent update [version]` | Update the CLI to the latest release or a specified tag. |
| `korent dev [--ts <file>] [--valibot <file>]` | Run the development watcher and optionally generate frontend code. |
| `korent test [zig-build-args...]` | Run `zig build test` and forward arguments such as `--summary all`. |
| `korent make:app <name> [--version <version>]` | Generate a domain module under `src/apps/<name>/`. |
| `korent make:migration <name>` | Generate a migration file. Use `--create <table>` or `--table <table>` for an explicit target. |
| `korent deploy <fly\|railway\|vps>` | Generate a Dockerfile and platform configuration. See [Deployment](deployment.md). |
| `korent version` | Print the CLI version. |

To remove an installed CLI, run the uninstaller for your platform.

```sh
curl -fsSL https://kokoserver.github.io/korent/uninstall.sh | sh
```

```powershell
irm https://kokoserver.github.io/korent/uninstall.ps1 | iex
```

Run `korent help` to see flags such as `--dir`, `--app`, `--bin`, `--domain`, and `--region`. The app generator writes to `src/apps` by default. The deployment generator writes to the project root, unless you pass `--dir`. Review generated deployment files before running them.

## Application commands

| Command | Purpose |
| --- | --- |
| `zig build run -- serve` | Start the HTTP server. This is the default. |
| `zig build run -- routes` | Print the mounted application routes. |
| `zig build run -- migrate` | Apply pending migrations using the application's database configuration. |
| `zig build run -- migrate:rollback` | Roll back the latest applied migration. |
| `zig build run -- make:migration <name> --diff` | Compare configured models with the live database and generate a migration. |
| `zig build run -- seed [name]` | Run all registered seeders or a named seeder. |
| `zig build run -- db:reset [--seed]` | Roll back and reapply migrations. This can delete data. |
| `zig build run -- worker` | Run configured background workers and scheduled jobs. |
| `zig build run -- gen:ts [out.ts]` | Generate a TypeScript client from route metadata. |
| `zig build run -- gen:valibot [out.ts]` | Generate Valibot schemas from request metadata. |

## Development watcher

Run `korent dev` from the application directory. It watches Zig files in `src/` as well as `build.zig`, `build.zig.zon`, and `.env`. Changes to build inputs trigger a Zig build and start the updated application after a successful build. Changes confined to `.env` restart the process using the existing binary.

Use the optional output flags to regenerate frontend code on startup and reload. Create the output directories before running the command.

```sh
korent dev --ts frontend/src/lib/api.ts --valibot frontend/src/lib/schemas.ts
```

The watcher checks build input contents before rebuilding. A save that only updates a timestamp leaves the application running.

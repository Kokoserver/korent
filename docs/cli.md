# CLI & Hot Reload (`src/core/cli.zig`, `src/core/dev.zig`)

Every Korent app binary exposes built-in subcommands via `zig build run -- <cmd>` (or via the standalone `korent` CLI):

| Command | Description |
| --- | --- |
| `serve` | Starts the HTTP server (default when no subcommand is passed) |
| `dev [--ts <api.ts>] [--valibot <schemas.ts>]` | Watches `src/`, rebuilds & restarts on save, and regenerates TS/Valibot clients |
| `test [args...]` | Runs the project test suite (`zig build test`, forwarding any extra flags like `--summary all`) |
| `worker` | Starts the Redis background job worker & cron scheduler |
| `migrate` | Applies pending database migrations (`Config.migrations`) |
| `migrate:rollback` | Rolls back the most recently applied migration |
| `make:app <name>` / `--app <name>` | Generates a new domain module inside `src/apps/<name>/` (`mod.zig`, `models.zig`, `schemas.zig`, `service.zig`, `listeners.zig`, `v1/handlers.zig`, `v1/urls.zig`) |
| `make:migration <name> [--diff]` | Scaffolds a new migration file; `--diff` inspects live DB vs `Config.models` |
| `seed [name]` | Runs all `Config.seeders` (or a single named seeder) |
| `db:reset [--seed]` | Drops & re-runs all migrations, optionally running seeders |
| `routes` | Prints the full mounted route table (method, path, name, auth) |
| `gen:ts [out.ts]` | Emits a fully typed TypeScript API client from comptime route metadata |
| `gen:valibot [out.ts]` | Emits Valibot validation schemas matching Zig request structs |
| `deploy <fly\|railway\|vps>` | Generates a Zig 0.17.0 multi-stage `Dockerfile` + platform config (`--app`, `--bin`, `--region`, `--domain`, `--dir`) |
| `install [version-or-ref]` | Fetches `korent` into `build.zig.zon` via `zig fetch --save` (creating `build.zig.zon` if missing) |
| `update [version]` / `upgrade` | Self-updates the installed `korent` CLI binary to the latest release (or a specific tag) |
| `new <name> [--simple]` | Scaffolds a new Korent project |

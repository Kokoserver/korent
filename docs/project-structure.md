# Structuring a Large Korent Project

The modular starter organizes code by domain and mounts versioned routes from a central route tree. Its project structure draws on patterns from Ravyn and Django. [Ravyn documentation](https://www.ravyn.dev/)

## Run the modular starter

With Zig, the Korent CLI, and Docker Compose installed, run the following commands.

```sh
korent new my-app
cd my-app
korent install
docker compose up -d postgres
zig build run -- migrate
zig build run -- serve
```

The starter reads database settings from `.env`. Wait for PostgreSQL to accept connections before running migrations. Use the [simple starter](quickstart.md#create-and-run-a-project) if you want a first project without a database.

Run `zig build run -- routes` to see the mounted routes. The starter includes `GET /`, `POST /api/v1/accounts/register`, and `GET /api/v1/accounts/:user_id`. Run `korent test` to exercise the health route in `tests/api_test.zig`. This test runs in memory without PostgreSQL.

## Generated Modular Layout (`korent new my-app`)

```text
my-app/
├── build.zig
├── build.zig.zon
├── docker-compose.yml
├── .env / .env.example / .gitignore
├── src/
│   ├── main.zig                      # Entrypoint: loads Settings, mounts urls, listeners, models, migrations
│   ├── urls.zig                      # Global root router composing domain apps via korent.Include(...)
│   ├── configs/
│   │   └── settings.zig              # Typed environment-aware Settings loaded from korent.Env
│   ├── middleware/
│   │   └── mod.zig                   # App-wide middleware
│   ├── migrations/
│   │   └── mod.zig                   # Registered autoMigration / Blueprint migrations
│   └── apps/                         # Self-contained business domains
│       ├── health/
│       │   └── routes.zig
│       └── accounts/                 # Example domain app
│           ├── mod.zig               # Re-exports User, schemas, service, listeners, v1_routes
│           ├── models.zig            # Comptime DDL models (with callable .default = korent.Uuid.v4)
│           ├── schemas.zig           # Request/response validation structs
│           ├── service.zig           # Business logic & transaction boundaries
│           ├── listeners.zig         # Reactive Observable listeners (e.g. account.registered)
│           └── v1/
│               ├── handlers.zig      # Thin HTTP handlers
│               └── urls.zig          # Versioned v1 routes with .emit("account.registered")
└── tests/
    └── api_test.zig
```

## Scaling Pattern

1. **Add a new domain in one command**:
   ```bash
   korent --app billing
   # or: korent make:app billing --version v1
   ```
   This generates `src/apps/billing/` with `mod.zig`, `models.zig`, `schemas.zig`, `service.zig`, `listeners.zig`, `v1/handlers.zig`, and `v1/urls.zig`.
2. **Compose in `src/urls.zig`**:
   ```zig
   pub const all = korent.Routes(.{
       korent.Get("/", health.index).name("health.index").tag("Health"),
       korent.Include("/api/v1/accounts", accounts.v1_routes).name("accounts").tag("Accounts"),
       korent.Include("/api/v1/billing", billing.v1_routes).name("billing").tag("Billing"),
   });
   ```
3. Emit `account.registered` from `accounts/v1/urls.zig` with `.emit("account.registered")` and register a listener from `billing/listeners.zig`. See [Observables](observables.md) for listener registration.
4. Add `src/apps/accounts/v2/` and mount its routes under `/api/v2/accounts` in `src/urls.zig`.

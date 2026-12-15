# Structuring a Large Korent Project

When you run `korent new my-app`, Korent scaffolds a feature-based modular architecture inspired by Ravyn & Django so teams can scale cleanly across multiple business domains and API versions. (Use `korent new my-app --simple` when you only want a single-file starter.)

## Generated Modular Layout (`korent new my-app`)

```text
my-app/
├── build.zig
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
3. **Decouple cross-domain side effects with Observables**: Instead of importing `billing` inside `accounts`, emit `account.registered` from `accounts/v1/urls.zig` (`.emit("account.registered")`) and listen in `billing/listeners.zig`.
4. **Add API v2 cleanly**: Create `src/apps/accounts/v2/` without touching `v1/`, and mount it under `/api/v2/accounts` in `src/urls.zig`.

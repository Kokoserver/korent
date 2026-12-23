# Korent documentation

Start with the [quickstart](quickstart.md) to run a local API, then use the guides below as you add features.

The website has worked examples for [path parameters](https://kokoserver.github.io/korent/docs/path-parameters), [query parameters](https://kokoserver.github.io/korent/docs/query-parameters), [forms and uploads](https://kokoserver.github.io/korent/docs/forms-and-files), and a [model fields reference](https://kokoserver.github.io/korent/docs/orm/fields).

## Get started

- [Quickstart](quickstart.md) covers installation, scaffolding, and adding Korent to an existing Zig project.
- [Project structure](project-structure.md) explains domain modules and versioned routes.
- [Command-line reference](cli.md) lists project commands, application subcommands, and development watcher options.
- [Configuration and lifecycle](config-and-lifecycle.md) covers environment files, startup and shutdown hooks, and shared application state.

## Build HTTP applications

- [Routing and extractors](routing.md) explains route groups and typed handler parameters.
- [Context and responses](context-and-responses.md) covers response helpers, cookies, errors, and flash messages.
- [Validation](validation.md) describes field types, validation rules, and how to unwrap validated input.
- [Middleware and security](middleware-and-security.md) covers request middleware, CORS, CSRF, rate limiting, and compression.
- [Authentication](auth.md) covers password hashing, tokens, roles, and permissions.
- [Sessions](sessions.md) explains cache-backed sessions and form CSRF tokens.
- [Templates](templates.md) covers Kora syntax, components, and rendering.
- [Frontend integration](frontend-guide.md) covers OpenAPI, generated clients, and Valibot schemas.

## Work with data and services

- [Models, queries, and migrations](orm.md) covers PostgreSQL, SQLite, and MySQL.
- [Raw SQL and transactions](raw-sql.md) explains parameters, result mapping, and connection ownership.
- [Storage](storage.md) covers local and S3-compatible storage, uploads, and downloads.
- [Caching](caching.md) covers in-memory and Redis-backed caches.
- [HTTP client](http-client.md) and [SMTP](smtp.md) cover outbound requests and email delivery.
- [Utilities](utilities.md) covers dates, strings, UUIDs, JSON values, logging, and metrics.

## Run and test applications

- [Observables](observables.md) covers in-process events and listeners.
- [Background jobs](jobs.md) covers Redis queues, retries, dead-letter jobs, and schedules.
- [Realtime](realtime.md) covers WebSockets and server-sent events. See the [calls guide](calls-guide.md) for LiveKit integration.
- [Testing](testing.md) covers in-memory route tests and SQLite.
- [Deployment](deployment.md) covers static binaries, containers, platform configuration, probes, and reverse proxies.

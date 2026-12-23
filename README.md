# Korent

Korent is a Zig web framework for HTTP APIs and server-rendered applications. Define routes and data types in Zig to validate requests and generate OpenAPI documentation, TypeScript clients, and Valibot schemas from the same declarations.

[Documentation](https://kokoserver.github.io/korent/) · [GitHub Releases](https://github.com/Kokoserver/korent/releases) · [Changelog](CHANGELOG.md) · [MIT License](LICENSE)

## Quickstart

Install [Zig 0.17.0](https://ziglang.org/download/) and follow the [CLI installation guide](docs/quickstart.md#install-the-cli). Then create a project.

```sh
korent new my-api --simple
cd my-api
korent install
zig build run -- serve
```

Visit [http://127.0.0.1:8080/](http://127.0.0.1:8080/) for the JSON response or [/docs](http://127.0.0.1:8080/docs) for the interactive API reference. The simple starter runs without a database or Redis.

Use `korent new my-api` for the [modular starter](docs/project-structure.md), which includes a PostgreSQL service, account routes, and an initial migration. You can also [add Korent to an existing Zig project](docs/quickstart.md#add-korent-to-an-existing-zig-project).

## Framework features

| Area | What Korent provides |
| --- | --- |
| [Routing](docs/routing.md) and [validation](docs/validation.md) | Composable route groups, typed request inputs, and middleware |
| [Data access](docs/orm.md) | PostgreSQL, SQLite, and MySQL, with declarative models, queries, migrations, and seeders |
| [Authentication](docs/auth.md) and [sessions](docs/sessions.md) | JWT, role and permission checks, OAuth2 helpers, sessions, and CSRF protection |
| [Templates](docs/templates.md) and [frontend integration](docs/frontend-guide.md) | Kora templates, OpenAPI 3.1, and TypeScript and Valibot generation |
| [Jobs](docs/jobs.md), [realtime](docs/realtime.md), and [storage](docs/storage.md) | Redis-backed jobs and schedules, WebSockets, server-sent events, and local and S3-compatible storage |
| [Testing](docs/testing.md) and [deployment](docs/deployment.md) | In-memory HTTP tests, health probes, Prometheus metrics, and deployment configuration generators |

## Compatibility

| Toolchain | Korent |
| --- | --- |
| Zig 0.17.0 | Current release line |
| Zig 0.16.0 | [v0.10.0](https://github.com/Kokoserver/korent/releases/tag/v0.10.0) (legacy) |

Prebuilt CLI binaries are available for x86-64 Linux, x86-64 Windows, and Apple silicon macOS. See how to [build the CLI from source](docs/quickstart.md#build-the-cli-from-source).

## Examples and contribution

- [Minimal example](examples/minimal/main.zig) demonstrates typed requests, lifecycle hooks, and templates.
- [Blog API](examples/blog-api/) uses PostgreSQL, Redis, and local storage by default. Its [Compose file](examples/blog-api/docker-compose.yml) includes SeaweedFS for trying S3 storage with the settings in [.env.example](examples/blog-api/.env.example).
- [Contributing](CONTRIBUTING.md) explains the repository layout and how to run tests.
- [Documentation index](docs/README.md) lists the framework guides.

To run the Blog API from the repository root, start its services with `docker compose -f examples/blog-api/docker-compose.yml up -d`, then run `zig build run-blog -- migrate` and `zig build run-blog -- serve`. Set `TEMPLATES_DIR=examples/blog-api/templates` when using template routes from the root. To try S3 uploads, set `S3_ENDPOINT`, `S3_ACCESS_KEY`, and `S3_SECRET_KEY` as shown in the example environment file.

## Acknowledgments

Korent draws significant inspiration from Ravyn, the Python web framework. That influence is especially visible in its declarative routing, composable route groups, and modular application structure. [Ravyn documentation](https://www.ravyn.dev/) · [Ravyn source](https://github.com/dymmond/ravyn)

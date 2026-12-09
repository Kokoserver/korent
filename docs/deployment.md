# Deployment

## Static Linux Binary

```bash
zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl
```

## Docker (`FROM scratch`)

Build with the included multi-stage `Dockerfile`:

```bash
docker build -t my-korent-app .
docker run -p 8080:8080 --env-file .env my-korent-app
```

## systemd

Use `deploy/korent-api.service` (runs `migrate` via `ExecStartPre`, then `serve`) and `deploy/korent-worker.service` (`worker`) to scale HTTP and background jobs independently from the same binary.

## Server Tuning & Graceful Shutdown

Configure production HTTP limits directly on `korent.Korent(.{ ... })`:

- `.bind_all = true` — bind `0.0.0.0` inside containers.
- `.max_body_size` — cap incoming request body size in bytes.
- `.request_timeout_seconds` / `.keepalive_timeout_seconds` — bound slow requests and idle keep-alive sockets.
- `.worker_threads` / `.io_workers` — tune request handler threads and I/O workers.

On POSIX (`SIGINT`/`SIGTERM`) and Windows (`Ctrl+C`), Korent stops accepting new connections, finishes in-flight requests, runs `before_shutdown` hooks in reverse order, and closes database and Redis connections.

## Health & Readiness Probes

- `GET /health` — liveness (`200 {"status":"ok"}`).
- `GET /ready` — verifies configured Postgres (`SELECT 1`) and Redis (`PING`) connectivity (`200` when healthy, `503` when degraded).

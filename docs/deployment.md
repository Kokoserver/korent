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

## Health & Readiness Probes

- `GET /health` — liveness (`200 {"status":"ok"}`).
- `GET /ready` — pings configured Postgres and Redis (`200` when healthy, `503` when degraded).

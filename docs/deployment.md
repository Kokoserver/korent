# Deployment

## One-Command Deploy Config Generator (`korent deploy`)

Generate a tailored multi-stage `Dockerfile` and platform config for **Fly.io**, **Railway**, or a **VPS (Docker Compose + Caddy auto-HTTPS)**:

```bash
# Fly.io (generates Dockerfile + fly.toml with /korent migrate release_command & /health checks)
korent deploy fly --app my-api --region iad --bin my-api

# Railway (generates Dockerfile + railway.toml)
korent deploy railway --bin my-api

# VPS (generates Dockerfile + docker-compose.prod.yml + Caddyfile with auto-HTTPS)
korent deploy vps --domain api.example.com --bin my-api
```

You can also run the same command from any compiled Korent app binary (`zig build run -- deploy <fly|railway|vps> ...`).

### Deploying to Fly.io

```bash
korent deploy fly --app my-api --region iad
fly launch --no-deploy
fly secrets set JWT_SECRET="$(openssl rand -hex 32)" DATABASE_URL="postgres://..." REDIS_URL="redis://..."
fly deploy
```

### Deploying to Railway

```bash
korent deploy railway --bin my-api
railway init
railway add --database postgres
railway add --database redis
railway variables set JWT_SECRET="$(openssl rand -hex 32)" BIND_ALL="true" DEBUG="false"
railway up
```

### Deploying to a VPS (Docker Compose + Caddy)

```bash
korent deploy vps --domain api.example.com --bin my-api
export JWT_SECRET="$(openssl rand -hex 32)" POSTGRES_PASSWORD="$(openssl rand -hex 16)"
docker compose -f docker-compose.prod.yml up -d --build
docker compose -f docker-compose.prod.yml exec api /korent migrate
```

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

# Deployment

## Generate deployment configuration

From your application directory, generate a multi-stage Dockerfile and configuration for Fly.io, Railway, or a VPS running Docker Compose with Caddy. Use `--bin` to match your executable name.

```bash
# Fly.io (generates Dockerfile + fly.toml with /korent migrate release_command & /health checks)
korent deploy fly --app my-api --region iad --bin my-api

# Railway (generates Dockerfile + railway.toml)
korent deploy railway --bin my-api

# VPS (generates Dockerfile + docker-compose.prod.yml + Caddyfile with auto-HTTPS)
korent deploy vps --domain api.example.com --bin my-api
```

Applications using `app.run(init)` can also run the generator through `zig build run -- deploy`.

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

## Build a static Linux executable

```bash
zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl
```

The build installs the executable in `zig-out/bin/`. Deploy any runtime assets your application reads from disk, such as templates and public files, and configure the backing services it uses.

## Docker (`FROM scratch`)

Run the following from an application directory containing its generated `Dockerfile`. Configure your application to listen on all container interfaces with `.bind_all = true`.

```bash
docker build -t my-korent-app .
docker run -p 8080:8080 --env-file .env my-korent-app
```

## systemd

Use `deploy/korent-api.service` (runs `migrate` via `ExecStartPre`, then `serve`) and `deploy/korent-worker.service` (`worker`) to scale HTTP and background jobs independently from the same binary.

## Server Tuning & Graceful Shutdown

Configure production HTTP limits directly on `korent.Korent(.{ ... })`:

- `.bind_all = true`: bind `0.0.0.0` inside containers.
- `.max_body_size`: cap incoming request body size in bytes.
- `.request_timeout_seconds` / `.keepalive_timeout_seconds`: bound slow requests and idle keep-alive sockets.
- `.worker_threads` / `.io_workers`: tune request handler threads and I/O workers.

On POSIX (`SIGINT`/`SIGTERM`) and Windows (`Ctrl+C`), Korent stops accepting new connections, finishes in-flight requests, runs `before_shutdown` hooks in reverse order, and closes database and Redis connections.

## Health & Readiness Probes

- `GET /health`: liveness (`200 {"status":"ok"}`).
- `GET /ready` checks the configured database and Redis. It returns `200` when the configured services are healthy and `503` when a check fails.

---

## HTTP/2 & TLS Reverse-Proxy Guides

Korent serves HTTP/1.1 with keep-alive, WebSockets, and server-sent events. To serve HTTPS over HTTP/2 or HTTP/3, configure a reverse proxy in front of Korent. The examples use `127.0.0.1:8080` as the upstream.

### Caddy (Recommended: Automatic HTTPS, HTTP/2 & HTTP/3)

Stock Caddy can compress responses with Zstandard and gzip. This example also forwards WebSockets and flushes streaming responses. [Caddy compression options](https://caddyserver.com/docs/caddyfile/directives/encode)

```caddyfile
api.example.com {
    encode zstd gzip

    reverse_proxy 127.0.0.1:8080 {
        # Flush SSE / streaming responses immediately
        flush_interval -1
        header_up X-Real-IP {remote_host}
    }
}
```

### Nginx (HTTP/2, Keep-Alive Pool, WebSockets & SSE)

Enable `http2` on the TLS listener, reuse upstream keep-alive connections to Korent, and disable proxy buffering for `/events` (SSE) or streaming downloads:

```nginx
upstream korent_backend {
    server 127.0.0.1:8080;
    keepalive 64;
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    http2 on;
    server_name api.example.com;

    ssl_certificate     /etc/letsencrypt/live/api.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/api.example.com/privkey.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;

    # Match Korent's .max_body_size for multipart uploads
    client_max_body_size 50m;

    location / {
        proxy_pass http://korent_backend;
        proxy_http_version 1.1;
        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;

        # WebSocket upgrades + HTTP/1.1 keep-alive
        proxy_set_header Upgrade           $http_upgrade;
        proxy_set_header Connection        $connection_upgrade;

        # Disable buffering for SSE and streaming downloads
        proxy_buffering off;
        proxy_read_timeout 300s;
    }
}

# Place in http {} block:
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      "";
}
```

### Traefik (Docker Labels with HTTP/2 & Let's Encrypt)

These labels assume Traefik already has a TLS entrypoint named `websecure` and a certificate resolver named `letsencrypt`. To serve HTTP/3, enable it on the entrypoint and expose its UDP port as well as TCP. [Traefik entrypoint configuration](https://doc.traefik.io/traefik/reference/install-configuration/entrypoints/#http3)

```yaml
services:
  api:
    image: my-korent-app:latest
    environment:
      BIND_ALL: "true"
      PORT: "8080"
    labels:
      - "traefik.enable=true"
      - "traefik.http.routers.korent.rule=Host(`api.example.com`)"
      - "traefik.http.routers.korent.entrypoints=websecure"
      - "traefik.http.routers.korent.tls.certresolver=letsencrypt"
      - "traefik.http.services.korent.loadbalancer.server.port=8080"
      - "traefik.http.services.korent.loadbalancer.responseforwarding.flushinterval=100ms"
      - "traefik.http.services.korent.loadbalancer.healthcheck.path=/health"
      - "traefik.http.services.korent.loadbalancer.healthcheck.interval=10s"
```

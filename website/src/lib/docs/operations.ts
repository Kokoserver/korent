import type { DocPage } from './types';

export const operationsDocs: DocPage[] = [
	{
		slug: 'testing',
		title: 'Testing & Benchmarks',
		group: 'Operations',
		description:
			'Test single routes or full route trees in memory with `korent.TestClient`, inspect response headers and status codes without binding a TCP socket, and benchmark hot paths with `zig build bench`.',
		sections: [
			{
				id: 'test-client',
				heading: 'In-Memory `TestClient`',
				paragraphs: [
					'`korent.TestClient` dispatches requests directly through your Korent handler, extractors, middleware, and validation pipeline in memory. Use `client.call(route, opts)` to test a single leaf route, or `client.request(routes, method, path, opts)` to run full route-tree matching (including `Include` prefixes, `:param` segments, query strings, `notFound`, and response headers).'
				],
				code: [
					{
						lang: 'zig',
						title: 'Test a full route tree with TestClient.request',
						code: `const std = @import("std");
const korent = @import("korent");

test "POST /api/items validates input and returns 201" {
    const routes = korent.Routes(.{
        korent.Include("/api", korent.Routes(.{
            korent.Post("/items", createItem),
        })),
    });

    var client = korent.TestClient.init(std.testing.allocator, .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .routes = routes,
    });

    // Valid JSON payload -> 201 Created
    const res = try client.request(routes, .POST, "/api/items", .{
        .body = "{\"name\":\"Mechanical Keyboard\",\"price\":149}",
    });
    defer res.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(u16, 201), res.status);
    try std.testing.expect(std.mem.indexOf(u8, res.body, "Mechanical Keyboard") != null);

    // Invalid JSON payload -> 422 Unprocessable Entity
    const bad = try client.request(routes, .POST, "/api/items", .{
        .body = "{\"name\":\"\",\"price\":-5}",
    });
    defer bad.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(u16, 422), bad.status);
}`
					}
				],
				table: {
					headers: ['`TestClient` / `RequestOpts` Field', 'Description'],
					rows: [
						['`client.call(route, opts)`', 'Invokes a single leaf `Route`, returning `TestResponse` (`{ status, body }`; caller frees `body`).'],
						['`client.request(routes, method, target, opts)`', 'Matches a full route tree and returns `FullResponse` (`status`, `body`, `headers`, `.header(name)`, `.deinit(alloc)`).'],
						['`opts.body`', 'Optional raw request body string (JSON or form payload).'],
						['`opts.auth_bearer` / `opts.cookie`', 'Attaches `Authorization: Bearer <token>` or `Cookie` header.'],
						['`opts.headers` / `opts.params` / `opts.query`', 'Custom request headers, path params, and query parameters.']
					]
				},
				callouts: [
					{
						kind: 'tip',
						title: 'Running micro-benchmarks',
						body: 'Run `zig build bench -Doptimize=ReleaseFast` to benchmark UUID parsing/formatting, HS256 JWT signing/verification, `MemoryCache`, `Query(T)` SQL building, Kora rendering, and static MIME lookup.'
					}
				]
			}
		]
	},
	{
		slug: 'deployment',
		title: 'Deployment & Observability',
		group: 'Operations',
		description:
			'Compile a single static Linux binary, package a tiny Docker image, enable structured JSON logs and Prometheus `/metrics`, and configure health probes and graceful shutdown.',
		sections: [
			{
				id: 'release-and-docker',
				heading: 'Single-Binary Release & Docker',
				paragraphs: [
					'Because Korent compiles to native machine code with Zig, your production artifact is a single self-contained binary with zero runtime dependencies. Use a minimal `alpine` or `distroless` container image.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Cross-compile a static Linux release binary',
						code: `zig build -Doptimize=ReleaseFast -Dtarget=x86_64-linux-musl`
					},
					{
						lang: 'docker',
						title: 'Minimal runtime Dockerfile',
						code: `FROM alpine:3.21 AS runtime
WORKDIR /app
COPY zig-out/bin/my-api /app/my-api
COPY templates /app/templates
ENV PORT=8080 BIND_ALL=true DEBUG=false
EXPOSE 8080
ENTRYPOINT ["/app/my-api"]
CMD ["serve"]`
					}
				],
				callouts: [
					{
						kind: 'warning',
						title: 'Production checklist',
						body: 'Set `.bind_all = true` (so containers accept external traffic), `.debug = false` (enables HSTS, marks auth cookies `Secure`, hides internal error names), and use a 32+ byte `JWT_SECRET`.'
					}
				]
			},
			{
				id: 'observability',
				heading: 'Structured JSON Logging, Prometheus Metrics & Probes',
				paragraphs: [
					'Switch Zig standard logging to `korent.jsonLogFn` for structured JSON logs compatible with Datadog, Loki, and CloudWatch. Enable lock-free atomic Prometheus metrics by setting `Config.metrics_path = "/metrics"`. Korent also serves built-in `/health` (liveness) and `/ready` (Postgres `SELECT 1` + Redis `PING` readiness probe) endpoints.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Enable JSON logs and Prometheus /metrics',
						code: `pub const std_options: std.Options = .{
    .logFn = korent.jsonLogFn,
};

var app = korent.Korent(.{
    .port = 8080,
    .bind_all = true,
    .debug = false,
    .metrics_path = "/metrics",
    .routes = korent.Routes(.{ ... }),
});`
					},
					{
						lang: 'bash',
						title: 'Sample Prometheus output from GET /metrics',
						code: `# HELP korent_http_requests_total Total HTTP requests handled.
# TYPE korent_http_requests_total counter
korent_http_requests_total 48210
# HELP korent_http_responses_total HTTP responses grouped by status class.
# TYPE korent_http_responses_total counter
korent_http_responses_total{class="2xx"} 47912
korent_http_responses_total{class="4xx"} 295
korent_http_responses_total{class="5xx"} 3
# HELP korent_http_requests_in_flight Current in-flight HTTP requests.
# TYPE korent_http_requests_in_flight gauge
korent_http_requests_in_flight 4`
					}
				],
				callouts: [
					{
						kind: 'info',
						title: 'Graceful Shutdown',
						body: 'On `SIGINT` or `SIGTERM` (and `Ctrl+C` on Windows), Korent stops accepting new connections, finishes in-flight requests, runs your `before_shutdown` hooks in reverse order, and cleanly closes database and Redis pools.'
					}
				]
			},
			{
				id: 'one-click-deploy',
				heading: 'One-Command Deploy Generator (`korent deploy`)',
				paragraphs: [
					'Run `korent deploy <fly|railway|vps>` (or `zig build run -- deploy <fly|railway|vps>`) to automatically generate a Zig 0.17.0 multi-stage `Dockerfile` and ready-to-deploy platform files for Fly.io, Railway, or a self-hosted VPS with Postgres, Redis, background workers, and Caddy auto-HTTPS.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Generate deploy configs for Fly.io, Railway, or VPS',
						code: `# Fly.io (Dockerfile + fly.toml with /korent migrate & /health checks)
korent deploy fly --app my-api --region iad --bin my-api

# Railway (Dockerfile + railway.toml)
korent deploy railway --bin my-api

# VPS (Dockerfile + docker-compose.prod.yml + Caddyfile auto-HTTPS)
korent deploy vps --domain api.example.com --bin my-api`
					}
				]
			},
			{
				id: 'http2-reverse-proxy',
				heading: 'HTTP/2 & TLS Reverse-Proxy Guides (Caddy, Nginx, Traefik)',
				paragraphs: [
					'In production, terminate TLS 1.3 and HTTP/2 (or HTTP/3) at Caddy, Nginx, or Traefik in front of Korent (`127.0.0.1:8080`). Disable response buffering for Server-Sent Events (`SSE`) and streaming downloads, and forward WebSocket `Upgrade` headers.'
				],
				code: [
					{
						lang: 'nginx',
						title: 'Caddyfile — Automatic HTTPS, HTTP/2 & HTTP/3',
						code: `api.example.com {
    encode zstd br gzip

    reverse_proxy 127.0.0.1:8080 {
        flush_interval -1
        header_up X-Real-IP {remote_host}
        header_up X-Forwarded-Proto {scheme}
    }
}`
					},
					{
						lang: 'nginx',
						title: 'Nginx — HTTP/2, Upstream Keep-Alive, WebSockets & SSE',
						code: `upstream korent_backend {
    server 127.0.0.1:8080;
    keepalive 64;
}

server {
    listen 443 ssl;
    http2 on;
    server_name api.example.com;
    client_max_body_size 50m;

    location / {
        proxy_pass http://korent_backend;
        proxy_http_version 1.1;
        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade           $http_upgrade;
        proxy_set_header Connection        $connection_upgrade;
        proxy_buffering off;
        proxy_read_timeout 300s;
    }
}`
					},
					{
						lang: 'yaml',
						title: 'Traefik — Docker Labels with HTTP/2 & Health Checks',
						code: `services:
  api:
    image: my-korent-app:latest
    labels:
      - "traefik.enable=true"
      - "traefik.http.routers.korent.rule=Host(\`api.example.com\`)"
      - "traefik.http.routers.korent.entrypoints=websecure"
      - "traefik.http.routers.korent.tls.certresolver=letsencrypt"
      - "traefik.http.services.korent.loadbalancer.server.port=8080"
      - "traefik.http.services.korent.loadbalancer.responseforwarding.flushinterval=100ms"
      - "traefik.http.services.korent.loadbalancer.healthcheck.path=/health"`
					}
				]
			}
		]
	}
];

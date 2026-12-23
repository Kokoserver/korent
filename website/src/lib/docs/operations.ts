import type { DocPage } from './types';

export const operationsDocs: DocPage[] = [
	{
		slug: 'testing',
		title: 'Testing & Benchmarks',
		group: 'Operations',
		description:
			'Exercise routes with `korent.TestClient` and inspect responses without opening a TCP socket.',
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
						title: 'Test a route group and a typed path parameter',
						code: `const std = @import("std");
const korent = @import("korent");

fn getItem(ctx: *korent.Context, id: u64) !void {
    try ctx.ok(.{ .id = id });
}

test "GET /api/items/42 returns the item ID" {
    const allocator = std.testing.allocator;
    const routes = korent.Routes(.{
        korent.Include("/api", korent.Routes(.{
            korent.Get("/items/:id", getItem),
        })),
    });

    var client = korent.TestClient.init(allocator, .{ .io = std.testing.io });
    const res = try client.request(routes, .GET, "/api/items/42", .{});
    defer res.deinit(allocator);

    try std.testing.expectEqual(@as(u16, 200), res.status);
    const parsed = try std.json.parseFromSlice(struct { id: u64 }, allocator, res.body, .{});
    defer parsed.deinit();
    try std.testing.expectEqual(@as(u64, 42), parsed.value.id);

    const invalid = try client.request(routes, .GET, "/api/items/nope", .{});
    defer invalid.deinit(allocator);
    try std.testing.expectEqual(@as(u16, 400), invalid.status);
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
						body: 'From a checkout of the Korent framework, run `zig build bench -Doptimize=ReleaseFast` to run its microbenchmarks.'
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
			'Build a Linux executable, package it for Docker, and configure logging, metrics, and health probes.',
		sections: [
			{
				id: 'release-and-docker',
				heading: 'Single-Binary Release & Docker',
				paragraphs: [
					'Build a static Linux executable with the musl target. Include any runtime assets your app reads from disk, such as templates and public files. Configure the database, Redis, or other services the app uses.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Cross-compile a static Linux release binary',
						code: `zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl`
					},
					{
						lang: 'docker',
						title: 'Minimal runtime Dockerfile',
						code: `FROM alpine:3.21 AS runtime
WORKDIR /app
RUN apk add --no-cache ca-certificates
COPY zig-out/bin/my-api /app/my-api
# Copy templates or static files here if your app reads them at runtime.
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
						body: 'Set `.bind_all = true` in the application configuration so the server accepts traffic from outside the container. If your app reads `BIND_ALL` or `DEBUG`, set those environment variables in the deployment environment.'
					}
				]
			},
			{
				id: 'observability',
				heading: 'Structured JSON Logging, Prometheus Metrics & Probes',
				paragraphs: [
					'Set `korent.jsonLogFn` for structured JSON logs and `Config.metrics_path = "/metrics"` for Prometheus metrics. The built-in `/health` endpoint reports liveness. The `/ready` endpoint checks the configured database and Redis and returns `503` when a check fails.'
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
				heading: 'Generate deployment configuration',
				paragraphs: [
					'Run `korent deploy <fly|railway|vps>` from your application directory to generate a multi-stage Dockerfile and platform configuration. Set `--bin` to your executable name. Review the generated configuration and supply your app’s runtime settings before deploying.'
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
					'Use Caddy, Nginx, or Traefik to handle HTTPS in front of Korent. Configure the proxy to forward WebSocket upgrades and flush streaming responses. The Traefik labels below assume an existing TLS entrypoint and certificate resolver. To use HTTP/3 with Traefik, [enable it on the entrypoint](https://doc.traefik.io/traefik/reference/install-configuration/entrypoints/#http3) and expose UDP as well as TCP.'
				],
				code: [
					{
						lang: 'nginx',
						title: 'Caddyfile: Automatic HTTPS, HTTP/2 & HTTP/3',
						code: `api.example.com {
    encode zstd gzip

    reverse_proxy 127.0.0.1:8080 {
        flush_interval -1
        header_up X-Real-IP {remote_host}
    }
}`
					},
					{
						lang: 'nginx',
						title: 'Nginx: HTTP/2, Upstream Keep-Alive, WebSockets & SSE',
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
						title: 'Traefik: Docker Labels with HTTP/2 & Health Checks',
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

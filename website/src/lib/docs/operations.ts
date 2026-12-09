import type { DocPage } from './types';

export const operationsDocs: DocPage[] = [
	{
		slug: 'testing',
		title: 'Testing',
		group: 'Operations',
		description:
			'Test route handlers, middleware, auth guards, and JSON payloads in memory with `korent.TestClient` — fast, deterministic, and without binding a TCP socket.',
		sections: [
			{
				id: 'test-client',
				heading: 'In-Memory `TestClient`',
				paragraphs: [
					'Just like FastAPI `TestClient`, `korent.TestClient` dispatches requests directly through your Korent router, extractors, middleware, and validation pipeline in memory. Run your entire test suite in milliseconds via `zig build test`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Test routes, JSON bodies, headers, and status codes',
						code: `const std = @import("std");
const korent = @import("korent");

test "POST /items validates input and returns 201" {
    var client = try korent.TestClient.init(std.testing.allocator, .{
        .routes = korent.Routes(.{
            korent.Post("/items", createItem),
        }),
    });
    defer client.deinit();

    // Valid payload -> 201 Created
    const res = try client.postJson("/items", .{
        .name = "Mechanical Keyboard",
        .price = 149,
    });
    defer res.deinit();

    try std.testing.expectEqual(@as(u16, 201), res.status);
    try std.testing.expect(std.mem.indexOf(u8, res.body, "Mechanical Keyboard") != null);

    // Invalid payload -> 422 Unprocessable Entity
    const bad = try client.postJson("/items", .{
        .name = "",
        .price = -5,
    });
    defer bad.deinit();

    try std.testing.expectEqual(@as(u16, 422), bad.status);
}`
					}
				],
				callouts: [
					{
						kind: 'tip',
						title: 'Testing authenticated endpoints',
						body: 'Pass `.auth = korent.Auth(.{ .jwt_secret = "test-secret-at-least-32-bytes-long!" })` to `TestClient.init`, sign a test JWT with `korent.jwt.sign(...)`, and attach `Authorization: Bearer <token>` via `client.withHeader(...)`.'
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
					'Because Korent compiles to native machine code with Zig, your production artifact is a single self-contained binary with zero runtime dependencies. Use a minimal `scratch` or `distroless` container image.'
				],
				code: [
					{
						lang: 'bash',
						title: 'Cross-compile a static Linux release binary',
						code: `zig build -Doptimize=ReleaseFast -Dtarget=x86_64-linux-musl`
					},
					{
						lang: 'docker',
						title: 'Multi-stage Dockerfile',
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
					'Switch Zig’s standard logger to `korent.jsonLogFn` for structured JSON logs compatible with Datadog, Loki, and CloudWatch. Enable lock-free atomic Prometheus metrics by setting `Config.metrics_path = "/metrics"`.'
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
    .routes = korent.Routes(.{
        korent.Get("/health", healthCheck),
        korent.Get("/ready", readinessCheck),
    }),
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
						body: 'On `SIGINT` or `SIGTERM`, Korent stops accepting new connections, finishes in-flight requests, runs your `before_shutdown` hooks in reverse order, and cleanly closes database and Redis pools.'
					}
				]
			}
		]
	}
];

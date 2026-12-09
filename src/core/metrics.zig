//! Lock-free atomic HTTP request metrics with Prometheus text exposition (`GET /metrics`).
//! Opt-in via `Config.metrics_path = "/metrics"`.
//!
//! Contributor notes:
//! - Uses `std.atomic.Value(u64)` with `.monotonic` ordering so recording metrics on every
//!   request adds negligible overhead and zero lock contention across worker threads.

const std = @import("std");

/// Thread-safe, lock-free HTTP metrics collector attached to `server.Handler`.
pub const Metrics = struct {
    requests_total: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    requests_2xx: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    requests_3xx: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    requests_4xx: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    requests_5xx: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    in_flight: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    duration_ms_sum: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),

    /// Marks the start of an HTTP request.
    pub fn beginRequest(self: *Metrics) void {
        _ = self.in_flight.fetchAdd(1, .monotonic);
    }

    /// Records the completion of an HTTP request with its response `status` and `elapsed_ms`.
    pub fn endRequest(self: *Metrics, status: u16, elapsed_ms: i64) void {
        _ = self.in_flight.fetchSub(1, .monotonic);
        _ = self.requests_total.fetchAdd(1, .monotonic);
        if (elapsed_ms > 0) {
            _ = self.duration_ms_sum.fetchAdd(@intCast(elapsed_ms), .monotonic);
        }
        switch (status / 100) {
            2 => _ = self.requests_2xx.fetchAdd(1, .monotonic),
            3 => _ = self.requests_3xx.fetchAdd(1, .monotonic),
            4 => _ = self.requests_4xx.fetchAdd(1, .monotonic),
            5 => _ = self.requests_5xx.fetchAdd(1, .monotonic),
            else => {},
        }
    }

    /// Formats all counters in standard Prometheus text exposition format (`0.0.4`).
    pub fn formatPrometheus(self: *const Metrics, allocator: std.mem.Allocator) ![]u8 {
        const total = self.requests_total.load(.monotonic);
        const s2 = self.requests_2xx.load(.monotonic);
        const s3 = self.requests_3xx.load(.monotonic);
        const s4 = self.requests_4xx.load(.monotonic);
        const s5 = self.requests_5xx.load(.monotonic);
        const active = self.in_flight.load(.monotonic);
        const dur_ms = self.duration_ms_sum.load(.monotonic);

        return std.fmt.allocPrint(
            allocator,
            \\# HELP korent_http_requests_total Total HTTP requests handled.
            \\# TYPE korent_http_requests_total counter
            \\korent_http_requests_total {d}
            \\# HELP korent_http_responses_total HTTP responses grouped by status class.
            \\# TYPE korent_http_responses_total counter
            \\korent_http_responses_total{{class="2xx"}} {d}
            \\korent_http_responses_total{{class="3xx"}} {d}
            \\korent_http_responses_total{{class="4xx"}} {d}
            \\korent_http_responses_total{{class="5xx"}} {d}
            \\# HELP korent_http_requests_in_flight Current in-flight HTTP requests.
            \\# TYPE korent_http_requests_in_flight gauge
            \\korent_http_requests_in_flight {d}
            \\# HELP korent_http_request_duration_ms_sum Cumulative HTTP request duration in milliseconds.
            \\# TYPE korent_http_request_duration_ms_sum counter
            \\korent_http_request_duration_ms_sum {d}
            \\
        ,
            .{ total, s2, s3, s4, s5, active, dur_ms },
        );
    }
};

//! Laravel-style fullstack error rendering with automatic HTML/JSON content negotiation.
//!
//! Contributor notes:
//! - **Content negotiation (`wantsJson`)**: API paths (`/api/...`), `Accept: application/json`,
//!   or `X-Requested-With: XMLHttpRequest` receive structured JSON (`{"detail": ...}`).
//!   Browser requests (`Accept: text/html`) receive either:
//!   1. The app's custom Kora template (`errors/404.kora.html`, `errors/500.kora.html`, or
//!      `errors/error.kora.html`) when `Config.templates` is configured and the template exists.
//!   2. In `debug == true`, a rich Ignition-style developer error page showing error name,
//!      status, request method/path, and sanitized headers (masking `Authorization`/`Cookie`).
//!   3. In `debug == false`, a clean, safe production HTML error page with no leaked internals.

const std = @import("std");
const httpz = @import("httpz");
const status_mod = @import("status.zig");
const template_mod = @import("../template/engine.zig");
const template_val = @import("../template/value.zig");

/// Returns `true` when the request expects a JSON response rather than an HTML page.
/// Checks `Accept` header, `X-Requested-With: XMLHttpRequest`, and `/api/` path prefix.
pub fn wantsJson(req: *httpz.Request) bool {
    if (req.header("accept")) |accept| {
        const has_json = std.mem.indexOf(u8, accept, "application/json") != null;
        const has_html = std.mem.indexOf(u8, accept, "text/html") != null;
        if (has_json and !has_html) return true;
        if (has_html) return false;
    }
    if (req.header("x-requested-with")) |xrw| {
        if (std.ascii.eqlIgnoreCase(xrw, "XMLHttpRequest")) return true;
    }
    if (std.mem.startsWith(u8, req.url.path, "/api/") or std.mem.eql(u8, req.url.path, "/api")) {
        return true;
    }
    // Default to JSON when no `Accept: text/html` header was sent (curl, API clients, TestClient).
    return true;
}

/// Renders a fullstack error response (HTML for browsers, JSON for API clients).
/// If `templates` is configured, tries `errors/{code}.kora.html`, `errors/{code}.html`,
/// then `errors/error.kora.html` before falling back to Korent's built-in HTML page.
pub fn sendError(
    req: *httpz.Request,
    res: *httpz.Response,
    templates: ?*const template_mod.Engine,
    debug: bool,
    code: u16,
    message: ?[]const u8,
    err_opt: ?anyerror,
) void {
    const detail = message orelse status_mod.defaultMessage(code);
    res.status = code;

    if (wantsJson(req)) {
        res.content_type = .JSON;
        if (debug) {
            if (err_opt) |err_val| {
                res.json(.{
                    .detail = detail,
                    .@"error" = @errorName(err_val),
                    .path = req.url.path,
                }, .{}) catch {
                    res.body = "{\"detail\":\"Internal Server Error\"}";
                };
                return;
            }
        }
        res.json(.{ .detail = detail }, .{}) catch {
            res.body = "{\"detail\":\"Internal Server Error\"}";
        };
        return;
    }

    // Browser request: try user's Kora error template first (e.g. `errors/404.kora.html`).
    if (templates) |eng| {
        if (renderCustomTemplate(req.arena, eng, code, detail, req.url.path, err_opt, debug)) |html| {
            res.content_type = .HTML;
            res.body = html;
            return;
        }
    }

    // Fallback: built-in Laravel-style HTML page (Ignition-style debug page when `debug == true`).
    const html = if (debug)
        renderDebugHtml(req, code, detail, err_opt) catch fallbackPlainHtml(code, detail)
    else
        renderProdHtml(req.arena, code, detail) catch fallbackPlainHtml(code, detail);

    res.content_type = .HTML;
    res.body = html;
}

fn renderCustomTemplate(
    arena: std.mem.Allocator,
    eng: *const template_mod.Engine,
    code: u16,
    detail: []const u8,
    path: []const u8,
    err_opt: ?anyerror,
    debug: bool,
) ?[]u8 {
    var name_buf: [64]u8 = undefined;
    const candidates = [_][]const u8{
        std.fmt.bufPrint(&name_buf, "errors/{d}.kora.html", .{code}) catch "errors/error.kora.html",
        "errors/error.kora.html",
    };
    const err_name: []const u8 = if (debug) (if (err_opt) |e| @errorName(e) else "") else "";
    const ctx = .{
        .status = code,
        .message = detail,
        .path = path,
        .@"error" = err_name,
        .debug = debug,
    };
    for (candidates) |tmpl_name| {
        if (eng.renderWithAllocator(arena, tmpl_name, ctx)) |html| {
            return html;
        } else |_| {}
    }
    return null;
}

fn renderProdHtml(arena: std.mem.Allocator, code: u16, detail: []const u8) ![]u8 {
    var escaped: std.ArrayList(u8) = .empty;
    try template_val.appendHtmlEscaped(arena, &escaped, detail);
    return std.fmt.allocPrint(
        arena,
        \\<!doctype html><html lang="en"><head><meta charset="utf-8">
        \\<meta name="viewport" content="width=device-width,initial-scale=1">
        \\<title>{d} — {s}</title>
        \\<style>body{{margin:0;min-height:100vh;display:grid;place-items:center;font-family:system-ui,-apple-system,sans-serif;background:#0f172a;color:#e2e8f0}}
        \\.card{{text-align:center;padding:2.5rem;max-width:460px}}
        \\.code{{font-size:4rem;font-weight:700;letter-spacing:-0.04em;margin:0;color:#38bdf8}}
        \\.msg{{font-size:1.125rem;color:#94a3b8;margin:.75rem 0 1.5rem}}
        \\a{{color:#38bdf8;text-decoration:none;font-weight:500}}a:hover{{text-decoration:underline}}</style>
        \\</head><body><main class="card"><h1 class="code">{d}</h1><p class="msg">{s}</p><a href="/">&larr; Back home</a></main></body></html>
    ,
        .{ code, escaped.items, code, escaped.items },
    );
}

fn renderDebugHtml(req: *httpz.Request, code: u16, detail: []const u8, err_opt: ?anyerror) ![]u8 {
    const arena = req.arena;
    var esc_detail: std.ArrayList(u8) = .empty;
    try template_val.appendHtmlEscaped(arena, &esc_detail, detail);

    var esc_path: std.ArrayList(u8) = .empty;
    try template_val.appendHtmlEscaped(arena, &esc_path, req.url.raw);

    const err_name: []const u8 = if (err_opt) |e| @errorName(e) else status_mod.defaultMessage(code);
    var esc_err: std.ArrayList(u8) = .empty;
    try template_val.appendHtmlEscaped(arena, &esc_err, err_name);

    // Build sanitized headers table (masking Authorization & Cookie secrets).
    var hdr_rows: std.ArrayList(u8) = .empty;
    var it = req.headers.iterator();
    while (it.next()) |kv| {
        const sensitive = std.ascii.eqlIgnoreCase(kv.key, "authorization") or
            std.ascii.eqlIgnoreCase(kv.key, "cookie");
        const val = if (sensitive) "[REDACTED]" else kv.value;
        try hdr_rows.appendSlice(arena, "<tr><td>");
        try template_val.appendHtmlEscaped(arena, &hdr_rows, kv.key);
        try hdr_rows.appendSlice(arena, "</td><td>");
        try template_val.appendHtmlEscaped(arena, &hdr_rows, val);
        try hdr_rows.appendSlice(arena, "</td></tr>");
    }

    return std.fmt.allocPrint(
        arena,
        \\<!doctype html><html lang="en"><head><meta charset="utf-8">
        \\<meta name="viewport" content="width=device-width,initial-scale=1">
        \\<title>{d} {s} — Korent Debug</title>
        \\<style>body{{margin:0;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;background:#0b1120;color:#e2e8f0;padding:2rem}}
        \\.wrap{{max-width:860px;margin:0 auto}}.badge{{display:inline-block;background:#dc2626;color:#fff;padding:.25rem .6rem;border-radius:6px;font-weight:700;font-size:.85rem}}
        \\h1{{margin:.75rem 0 .25rem;font-size:1.75rem;color:#f8fafc}}.sub{{color:#94a3b8;margin:0 0 1.5rem}}
        \\.panel{{background:#111827;border:1px solid #1f2937;border-radius:10px;padding:1.25rem;margin-bottom:1rem}}
        \\.panel h2{{margin:0 0 .75rem;font-size:.9rem;text-transform:uppercase;letter-spacing:.06em;color:#38bdf8}}
        \\table{{width:100%;border-collapse:collapse;font-size:.875rem}}td{{padding:.35rem .5rem;border-top:1px solid #1f2937;vertical-align:top}}
        \\td:first-child{{color:#94a3b8;width:200px}}</style>
        \\</head><body><div class="wrap">
        \\<span class="badge">HTTP {d} &middot; DEBUG MODE</span>
        \\<h1>{s}</h1>
        \\<p class="sub">{s}</p>
        \\<section class="panel"><h2>Request</h2><table>
        \\<tr><td>Method</td><td>{s}</td></tr>
        \\<tr><td>URL</td><td>{s}</td></tr>
        \\</table></section>
        \\<section class="panel"><h2>Headers</h2><table>{s}</table></section>
        \\</div></body></html>
    ,
        .{ code, esc_err.items, code, esc_err.items, esc_detail.items, @tagName(req.method), esc_path.items, hdr_rows.items },
    );
}

fn fallbackPlainHtml(code: u16, detail: []const u8) []const u8 {
    _ = code;
    return detail;
}

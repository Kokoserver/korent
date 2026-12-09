//! Static asset route builder with O(1) MIME-type lookup, caching headers,
//! and directory traversal protection.
//!
//! Zig 0.16.0 learning references:
//! - Slices and pointer/index bounds checking: https://ziglang.org/documentation/0.16.0/#Slices
//! - Tagged error unions & `switch`: https://ziglang.org/documentation/0.16.0/#Errors
//!
//! Assumptions & invariants:
//! - `Static` and `StaticSpa` read files directly from `root_dir` relative to the current
//!   working directory (`std.Io.Dir.cwd()`) on each request, capped at 20 MiB (`5 MiB` for
//!   SPA `index.html` fallback).
//! - Both routes guard the wildcard `filepath` parameter with `isSafeRelativePath` to block
//!   `..`, NUL bytes, backslashes, drive-letter colons, and leading `/` before joining paths.
//!   Note: `isSafeRelativePath` is lexical; symlinks inside `root_dir` are still followed by the OS.
//! - Weak ETags (`W/"<hex>"`) use non-cryptographic 64-bit `Wyhash` over the file contents
//!   for fast conditional `304 Not Modified` responses.

const std = @import("std");
const httpz = @import("httpz");
const router_mod = @import("router.zig");
const Handler = @import("server.zig").Handler;

/// Single-pass path-traversal guard for static asset relative paths.
/// Rejects `..`, NUL bytes, backslashes, colons (Windows drive letters), and leading `/`.
fn isSafeRelativePath(rel: []const u8) bool {
    if (rel.len > 0 and rel[0] == '/') return false;
    var prev_dot = false;
    for (rel) |c| {
        if (c == 0 or c == '\\' or c == ':') return false;
        if (c == '.') {
            if (prev_dot) return false;
            prev_dot = true;
        } else {
            prev_dot = false;
        }
    }
    return true;
}

/// Creates a `GET <url_prefix>/*filepath` route serving files from `root_dir`.
pub fn Static(comptime url_prefix: []const u8, comptime root_dir: []const u8) router_mod.Route {
    const action = struct {
        fn call(h: *Handler, req: *httpz.Request, res: *httpz.Response) anyerror!void {
            // Step 1: Extract wildcard path parameter.
            const rel = req.param("filepath") orelse {
                res.status = 404;
                return;
            };

            // Step 2: Reject directory traversal, null bytes, backslashes, or absolute/drive paths.
            if (rel.len == 0 or !isSafeRelativePath(rel)) {
                res.status = 403;
                return;
            }

            // Step 3: Read the file into the request arena (capped at 20 MB).
            const full_path = try std.fs.path.join(req.arena, &.{ root_dir, rel });
            const data = std.Io.Dir.cwd().readFileAlloc(h.io, full_path, req.arena, .limited(20 * 1024 * 1024)) catch |err| switch (err) {
                error.FileNotFound, error.IsDir => {
                    res.status = 404;
                    return;
                },
                else => return err,
            };

            // Step 4: Format weak ETag directly into an arena buffer and check If-None-Match.
            const etag_buf = try req.arena.create([24]u8);
            const etag = computeWeakEtag(data, etag_buf);
            res.header("ETag", etag);
            res.header("Cache-Control", "public, max-age=86400");
            if (req.header("if-none-match")) |inm| {
                if (std.mem.eql(u8, std.mem.trim(u8, inm, " \t"), etag)) {
                    res.status = 304;
                    res.body = "";
                    return;
                }
            }

            // Step 5: Set Content-Type and response body.
            res.content_type = mimeType(rel);
            res.body = data;
        }
    }.call;

    return .{ .path = .{
        .method = .GET,
        .pattern = url_prefix ++ "/*filepath",
        .action = action,
    } };
}

/// Creates a `GET /*filepath` route for Single Page Applications (Vite, React, Vue, Svelte).
/// Serves matching static assets from `root_dir`, and falls back to `index.html` for client-side routes.
pub fn StaticSpa(comptime root_dir: []const u8) router_mod.Route {
    const action = struct {
        fn call(h: *Handler, req: *httpz.Request, res: *httpz.Response) anyerror!void {
            const rel = req.param("filepath") orelse "";

            if (!isSafeRelativePath(rel)) {
                res.status = 403;
                return;
            }

            // Try serving the exact asset if a non-empty relative path was requested.
            if (rel.len > 0) {
                const full_path = try std.fs.path.join(req.arena, &.{ root_dir, rel });
                if (std.Io.Dir.cwd().readFileAlloc(h.io, full_path, req.arena, .limited(20 * 1024 * 1024))) |data| {
                    res.content_type = mimeType(rel);
                    res.header("Cache-Control", "public, max-age=86400");
                    res.body = data;
                    return;
                } else |err| switch (err) {
                    error.FileNotFound, error.IsDir => {},
                    else => return err,
                }
            }

            // Fall back to `index.html` for client-side SPA routing (e.g. `/dashboard/settings`).
            const index_path = try std.fs.path.join(req.arena, &.{ root_dir, "index.html" });
            const index_data = std.Io.Dir.cwd().readFileAlloc(h.io, index_path, req.arena, .limited(5 * 1024 * 1024)) catch |err| switch (err) {
                error.FileNotFound => {
                    res.status = 404;
                    return;
                },
                else => return err,
            };
            res.content_type = .HTML;
            res.header("Cache-Control", "no-cache");
            res.body = index_data;
        }
    }.call;

    return .{ .path = .{
        .method = .GET,
        .pattern = "/*filepath",
        .action = action,
    } };
}

/// Computes a fast weak ETag (`W/"<hex>"`) from file contents using Wyhash.
pub fn computeWeakEtag(data: []const u8, buf: *[24]u8) []const u8 {
    const hash = std.hash.Wyhash.hash(0, data);
    return std.fmt.bufPrint(buf, "W/\"{x}\"", .{hash}) catch "W/\"0\"";
}

/// Maps common file extensions to `httpz.ContentType` via a backward scan + length dispatch.
/// Case-insensitive for ASCII extensions; returns `.BINARY` for unknown or missing extensions.
pub fn mimeType(path: []const u8) httpz.ContentType {
    // Scan backwards at most 6 bytes (longest known extension `.woff2` is 6 chars).
    var i: usize = path.len;
    const min_idx: usize = if (path.len > 6) path.len - 6 else 0;
    var dot_idx: ?usize = null;
    while (i > min_idx) {
        i -= 1;
        const c = path[i];
        if (c == '.') {
            dot_idx = i;
            break;
        }
        if (c == '/' or c == '\\') return .BINARY;
    }
    const start = dot_idx orelse return .BINARY;
    const raw_ext = path[start..];
    if (raw_ext.len < 3 or raw_ext.len > 6) return .BINARY;

    // Normalize extension to lowercase on the stack so `.PNG` / `.HTML` match in O(1).
    var lower_buf: [6]u8 = undefined;
    for (raw_ext, 0..) |c, idx| {
        lower_buf[idx] = std.ascii.toLower(c);
    }
    const ext = lower_buf[0..raw_ext.len];

    return switch (ext.len) {
        3 => if (std.mem.eql(u8, ext, ".js")) .JS else .BINARY,
        4 => if (std.mem.eql(u8, ext, ".css"))
            .CSS
        else if (std.mem.eql(u8, ext, ".mjs"))
            .JS
        else if (std.mem.eql(u8, ext, ".png"))
            .PNG
        else if (std.mem.eql(u8, ext, ".jpg"))
            .JPG
        else if (std.mem.eql(u8, ext, ".svg"))
            .SVG
        else if (std.mem.eql(u8, ext, ".ico"))
            .ICO
        else if (std.mem.eql(u8, ext, ".txt"))
            .TEXT
        else if (std.mem.eql(u8, ext, ".xml"))
            .XML
        else
            .BINARY,
        5 => if (std.mem.eql(u8, ext, ".html"))
            .HTML
        else if (std.mem.eql(u8, ext, ".json"))
            .JSON
        else if (std.mem.eql(u8, ext, ".wasm"))
            .WASM
        else if (std.mem.eql(u8, ext, ".jpeg"))
            .JPG
        else if (std.mem.eql(u8, ext, ".webp"))
            .WEBP
        else
            .BINARY,
        6 => if (std.mem.eql(u8, ext, ".woff2")) .WOFF2 else .BINARY,
        else => .BINARY,
    };
}

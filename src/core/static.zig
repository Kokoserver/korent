//! Static asset route builder with O(1) MIME-type lookup, caching headers,
//! and directory traversal protection.
//!
//! Contributor notes:
//! - Both `Static` and `StaticSpa` validate wildcard paths through `isSafeRelativePath`
//!   before joining with `root_dir` to block `..`, NUL bytes, backslashes, drive letters,
//!   and leading slashes in a single pass.
//! - `mimeType` uses a comptime `std.StaticStringMap` keyed by lowercase file extension
//!   instead of chained `endsWith` scans.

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

const mime_map = std.StaticStringMap(httpz.ContentType).initComptime(.{
    .{ ".html", .HTML },
    .{ ".css", .CSS },
    .{ ".js", .JS },
    .{ ".mjs", .JS },
    .{ ".json", .JSON },
    .{ ".wasm", .WASM },
    .{ ".png", .PNG },
    .{ ".jpg", .JPG },
    .{ ".jpeg", .JPG },
    .{ ".webp", .WEBP },
    .{ ".svg", .SVG },
    .{ ".ico", .ICO },
    .{ ".woff2", .WOFF2 },
    .{ ".txt", .TEXT },
    .{ ".xml", .XML },
});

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

            // Step 4: Set weak ETag and return 304 Not Modified when If-None-Match matches.
            var etag_buf: [24]u8 = undefined;
            const etag = computeWeakEtag(data, &etag_buf);
            res.header("ETag", try req.arena.dupe(u8, etag));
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

/// Maps common file extensions to `httpz.ContentType` via a comptime static map.
pub fn mimeType(path: []const u8) httpz.ContentType {
    const ext = std.fs.path.extension(path);
    if (ext.len == 0) return .BINARY;
    return mime_map.get(ext) orelse .BINARY;
}

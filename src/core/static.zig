//! Static asset route builder with MIME-type detection, caching headers,
//! and directory traversal protection.

const std = @import("std");
const httpz = @import("httpz");
const router_mod = @import("router.zig");
const Handler = @import("server.zig").Handler;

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
            if (rel.len == 0 or
                std.mem.indexOf(u8, rel, "..") != null or
                std.mem.indexOfScalar(u8, rel, 0) != null or
                std.mem.indexOfScalar(u8, rel, '\\') != null or
                std.mem.indexOfScalar(u8, rel, ':') != null or
                std.mem.startsWith(u8, rel, "/"))
            {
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

            // Step 4: Set Content-Type, Cache-Control, and response body.
            res.content_type = mimeType(rel);
            res.header("Cache-Control", "public, max-age=86400");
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

            if (std.mem.indexOf(u8, rel, "..") != null or
                std.mem.indexOfScalar(u8, rel, 0) != null or
                std.mem.indexOfScalar(u8, rel, '\\') != null or
                std.mem.indexOfScalar(u8, rel, ':') != null or
                std.mem.startsWith(u8, rel, "/"))
            {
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

/// Maps common file extensions to `httpz.ContentType`.
pub fn mimeType(path: []const u8) httpz.ContentType {
    if (std.mem.endsWith(u8, path, ".html")) return .HTML;
    if (std.mem.endsWith(u8, path, ".css")) return .CSS;
    if (std.mem.endsWith(u8, path, ".js") or std.mem.endsWith(u8, path, ".mjs")) return .JS;
    if (std.mem.endsWith(u8, path, ".json")) return .JSON;
    if (std.mem.endsWith(u8, path, ".wasm")) return .WASM;
    if (std.mem.endsWith(u8, path, ".png")) return .PNG;
    if (std.mem.endsWith(u8, path, ".jpg") or std.mem.endsWith(u8, path, ".jpeg")) return .JPG;
    if (std.mem.endsWith(u8, path, ".webp")) return .WEBP;
    if (std.mem.endsWith(u8, path, ".svg")) return .SVG;
    if (std.mem.endsWith(u8, path, ".ico")) return .ICO;
    if (std.mem.endsWith(u8, path, ".woff2")) return .WOFF2;
    if (std.mem.endsWith(u8, path, ".txt")) return .TEXT;
    if (std.mem.endsWith(u8, path, ".xml")) return .XML;
    return .BINARY;
}

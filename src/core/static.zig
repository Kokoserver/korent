const std = @import("std");
const httpz = @import("httpz");
const router_mod = @import("router.zig");
const Handler = @import("server.zig").Handler;

pub fn Static(comptime url_prefix: []const u8, comptime root_dir: []const u8) router_mod.Route {
    const action = struct {
        fn call(h: *Handler, req: *httpz.Request, res: *httpz.Response) anyerror!void {
            const rel = req.param("filepath") orelse {
                res.status = 404;
                return;
            };

            // Block directory traversal attempts
            if (std.mem.indexOf(u8, rel, "..") != null or
                std.mem.startsWith(u8, rel, "/") or
                std.mem.startsWith(u8, rel, "\\"))
            {
                res.status = 403;
                return;
            }

            const full_path = try std.fs.path.join(req.arena, &.{ root_dir, rel });
            const data = std.Io.Dir.cwd().readFileAlloc(h.io, full_path, req.arena, .limited(20 * 1024 * 1024)) catch |err| switch (err) {
                error.FileNotFound, error.IsDir => {
                    res.status = 404;
                    return;
                },
                else => return err,
            };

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

pub fn mimeType(path: []const u8) httpz.ContentType {
    if (std.mem.endsWith(u8, path, ".html")) return .HTML;
    if (std.mem.endsWith(u8, path, ".css")) return .CSS;
    if (std.mem.endsWith(u8, path, ".js")) return .JS;
    if (std.mem.endsWith(u8, path, ".json")) return .JSON;
    if (std.mem.endsWith(u8, path, ".png")) return .PNG;
    if (std.mem.endsWith(u8, path, ".jpg") or std.mem.endsWith(u8, path, ".jpeg")) return .JPG;
    if (std.mem.endsWith(u8, path, ".svg")) return .SVG;
    if (std.mem.endsWith(u8, path, ".ico")) return .ICO;
    return .BINARY;
}

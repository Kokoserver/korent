const std = @import("std");

pub const Env = struct {
    allocator: std.mem.Allocator,
    os_env: ?*const std.process.Environ.Map = null,
    map: std.StringHashMap([]const u8),

    /// Load a `.env` file (optional if missing) and layer it beneath the OS environment from `init`.
    pub fn load(init: std.process.Init, path: []const u8) !Env {
        return loadWith(init.gpa, init.io, init.environ_map, path);
    }

    pub fn loadWith(
        allocator: std.mem.Allocator,
        io: std.Io,
        os_env: ?*const std.process.Environ.Map,
        path: []const u8,
    ) !Env {
        var env = Env{
            .allocator = allocator,
            .os_env = os_env,
            .map = std.StringHashMap([]const u8).init(allocator),
        };
        errdefer env.deinit();

        const content = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(1024 * 1024)) catch |err| switch (err) {
            error.FileNotFound => return env, // .env is optional in production
            else => return err,
        };
        defer allocator.free(content);

        try env.parseContent(content);
        return env;
    }

    pub fn parseContent(self: *Env, content: []const u8) !void {
        var lines = std.mem.splitScalar(u8, content, '\n');
        while (lines.next()) |raw_line| {
            const line = std.mem.trim(u8, raw_line, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;

            const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const key = std.mem.trim(u8, line[0..eq], " \t");
            if (key.len == 0) continue;
            var val = std.mem.trim(u8, line[eq + 1 ..], " \t");

            // Strip optional surrounding quotes
            if (val.len >= 2 and ((val[0] == '"' and val[val.len - 1] == '"') or
                (val[0] == '\'' and val[val.len - 1] == '\'')))
            {
                val = val[1 .. val.len - 1];
            }

            const v_dup = try self.allocator.dupe(u8, val);
            errdefer self.allocator.free(v_dup);

            const gop = try self.map.getOrPut(key);
            if (gop.found_existing) {
                self.allocator.free(gop.value_ptr.*);
                gop.value_ptr.* = v_dup;
            } else {
                const k_dup = try self.allocator.dupe(u8, key);
                gop.key_ptr.* = k_dup;
                gop.value_ptr.* = v_dup;
            }
        }
    }

    pub fn deinit(self: *Env) void {
        var it = self.map.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.map.deinit();
    }

    /// Reads OS env first, then `.env` file, then returns `default`.
    pub fn get(self: *const Env, key: []const u8, default: []const u8) []const u8 {
        if (self.os_env) |os| {
            if (os.get(key)) |v| return v;
        }
        return self.map.get(key) orelse default;
    }

    /// Fails fast at startup if a required secret (e.g. `JWT_SECRET`) is missing.
    pub fn require(self: *const Env, key: []const u8) ![]const u8 {
        if (self.os_env) |os| {
            if (os.get(key)) |v| return v;
        }
        return self.map.get(key) orelse {
            if (!@import("builtin").is_test) {
                std.log.err("Missing required environment variable: {s}", .{key});
            }
            return error.MissingEnvVar;
        };
    }

    pub fn getInt(self: *const Env, comptime T: type, key: []const u8, default: T) T {
        const raw = self.get(key, "");
        if (raw.len == 0) return default;
        return std.fmt.parseInt(T, raw, 10) catch default;
    }
};

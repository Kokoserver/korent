//! 12-factor environment configuration loader.
//! Reads optional `.env` files while always giving precedence to real OS environment variables.

const std = @import("std");

/// Layered environment reader backed by the process environment map and an optional `.env` file.
pub const Env = struct {
    allocator: std.mem.Allocator,
    os_env: ?*const std.process.Environ.Map = null,
    map: std.StringHashMap([]const u8),

    /// Loads `path` (if present) using the allocator, IO, and environment from `std.process.Init`.
    pub fn load(init: std.process.Init, path: []const u8) !Env {
        return loadWith(init.gpa, init.io, init.environ_map, path);
    }

    /// Loads `path` with explicit allocator, IO, and optional OS environment map (useful in tests).
    pub fn loadWith(
        allocator: std.mem.Allocator,
        io: std.Io,
        os_env: ?*const std.process.Environ.Map,
        path: []const u8,
    ) !Env {
        // Step 1: Initialize the empty key-value map.
        var env = Env{
            .allocator = allocator,
            .os_env = os_env,
            .map = std.StringHashMap([]const u8).init(allocator),
        };
        errdefer env.deinit();

        // Step 2: Read the `.env` file if it exists; missing files are allowed in production.
        const content = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(1024 * 1024)) catch |err| switch (err) {
            error.FileNotFound => return env,
            else => return err,
        };
        defer allocator.free(content);

        // Step 3: Parse lines into the internal map.
        try env.parseContent(content);
        return env;
    }

    /// Parses `.env` text (`KEY=VALUE`), ignoring comments/blank lines and stripping matching quotes.
    pub fn parseContent(self: *Env, content: []const u8) !void {
        var lines = std.mem.splitScalar(u8, content, '\n');
        while (lines.next()) |raw_line| {
            // Step 1: Trim whitespace and skip empty lines or `#` comments.
            const line = std.mem.trim(u8, raw_line, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;

            // Step 2: Split on the first `=` into key and value.
            const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const key = std.mem.trim(u8, line[0..eq], " \t");
            if (key.len == 0) continue;
            var val = std.mem.trim(u8, line[eq + 1 ..], " \t");

            // Step 3: Strip matching single or double quotes around the value.
            if (val.len >= 2 and ((val[0] == '"' and val[val.len - 1] == '"') or
                (val[0] == '\'' and val[val.len - 1] == '\'')))
            {
                val = val[1 .. val.len - 1];
            }

            // Step 4: Store owned copies, freeing any previous value if the key repeats.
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

    /// Frees all owned keys and values loaded from `.env`.
    pub fn deinit(self: *Env) void {
        var it = self.map.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.map.deinit();
    }

    /// Looks up `key` in OS env first, then `.env`, falling back to `default`.
    pub fn get(self: *const Env, key: []const u8, default: []const u8) []const u8 {
        if (self.os_env) |os| {
            if (os.get(key)) |v| return v;
        }
        return self.map.get(key) orelse default;
    }

    /// Looks up a required key, returning `error.MissingEnvVar` if unset in both OS env and `.env`.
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

    /// Parses an integer environment variable, falling back to `default` if unset or invalid.
    pub fn getInt(self: *const Env, comptime T: type, key: []const u8, default: T) T {
        const raw = self.get(key, "");
        if (raw.len == 0) return default;
        return std.fmt.parseInt(T, raw, 10) catch default;
    }
};

//! Server-side session store (`Session`) backed by any `korent.Cache` (`MemoryCache` or `RedisCache`).
//!
//! Stores session state (`user_id`, per-session `csrf_token`, and arbitrary key-value entries)
//! as JSON in `ctx.cache` under `<key_prefix><sid>` and sends only an opaque `HttpOnly` session
//! ID cookie to the browser. Supports instant server-side revocation (`destroy`) and session
//! fixation protection (`regenerate`).
//!
//! Example:
//! ```zig
//! fn login(ctx: *korent.Context) !void {
//!     var sess = try ctx.session();
//!     try sess.regenerate();
//!     sess.setUserId("user-42");
//!     try sess.set("theme", "dark");
//!     try sess.save();
//!     try ctx.ok(.{ .csrf = sess.csrfToken() });
//! }
//! ```

const std = @import("std");
const cache_mod = @import("../cache/cache.zig");
const config = @import("config.zig");
const utils = @import("utils.zig");

/// Configuration for server-side `Session` cookies and cache storage.
pub const SessionConfig = struct {
    /// Cookie name storing the opaque session ID (default `"korent_sid"`).
    cookie_name: []const u8 = "korent_sid",
    /// Cache key prefix (default `"korent:sess:"`).
    key_prefix: []const u8 = "korent:sess:",
    /// Session idle TTL in seconds (default 7 days).
    ttl_seconds: u64 = 7 * 24 * 3600,
    /// Cookie `Path` attribute (default `"/"`).
    cookie_path: []const u8 = "/",
    /// Cookie `SameSite` attribute (default `.lax`).
    cookie_same_site: config.SameSite = .lax,
    /// Override `Secure` cookie attribute (`null` auto-sets `!ctx.debug`).
    cookie_secure: ?bool = null,
};

/// Key-value pair stored inside a server-side `Session`.
pub const Entry = struct {
    key: []const u8,
    value: []const u8,
};

/// JSON-serializable session payload stored in `Cache`.
pub const SessionPayload = struct {
    csrf_token: []const u8,
    user_id: ?[]const u8 = null,
    entries: []const Entry = &.{},
};

/// Validates that a session ID cookie contains only safe hex characters (32..128 bytes).
pub fn isValidSessionId(sid: []const u8) bool {
    if (sid.len < 32 or sid.len > 128) return false;
    for (sid) |c| {
        if (!std.ascii.isHex(c)) return false;
    }
    return true;
}

/// Constant-time CSRF token verification against `expected`.
pub fn verifyCsrfToken(expected: []const u8, submitted: []const u8) bool {
    if (expected.len == 0 or expected.len != submitted.len) return false;
    var diff: u8 = 0;
    for (expected, submitted) |a, b| {
        diff |= a ^ b;
    }
    return diff == 0;
}

/// Generates a fresh 256-bit (64 hex char) cryptographically random session ID or CSRF token.
pub fn generateToken(io: std.Io, allocator: std.mem.Allocator) ![]u8 {
    return utils.randomHex(io, allocator, 32);
}

/// Renders an HTML hidden input tag for CSRF form protection:
/// `<input type="hidden" name="<field_name>" value="<escaped_token>">`
pub fn renderCsrfFieldHtml(
    allocator: std.mem.Allocator,
    field_name: []const u8,
    token: []const u8,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "<input type=\"hidden\" name=\"");
    try appendEscapedAttr(allocator, &out, field_name);
    try out.appendSlice(allocator, "\" value=\"");
    try appendEscapedAttr(allocator, &out, token);
    try out.appendSlice(allocator, "\">");
    return out.toOwnedSlice(allocator);
}

fn appendEscapedAttr(allocator: std.mem.Allocator, out: *std.ArrayList(u8), input: []const u8) !void {
    for (input) |c| {
        switch (c) {
            '&' => try out.appendSlice(allocator, "&amp;"),
            '"' => try out.appendSlice(allocator, "&quot;"),
            '<' => try out.appendSlice(allocator, "&lt;"),
            '>' => try out.appendSlice(allocator, "&gt;"),
            '\'' => try out.appendSlice(allocator, "&#x27;"),
            else => try out.append(allocator, c),
        }
    }
}

/// Per-request server-side session handle backed by `korent.Cache` and `ctx.arena`.
pub const Session = struct {
    io: std.Io,
    arena: std.mem.Allocator,
    cache: cache_mod.Cache,
    cfg: SessionConfig,
    cookie_setter: *const fn (*anyopaque, []const u8, []const u8, u64, []const u8, config.SameSite, bool) void,
    cookie_clearer: *const fn (*anyopaque, []const u8, []const u8) void,
    csrf_sink: *?[]const u8,
    ctx_ptr: *anyopaque,
    debug: bool,

    id: []const u8,
    is_new: bool,
    csrf_token: []const u8,
    user_id: ?[]const u8 = null,
    entries: std.ArrayList(Entry) = .empty,

    /// Loads an existing session from `cache` using `existing_sid` (if valid), or initializes a new one.
    pub fn load(
        io: std.Io,
        arena: std.mem.Allocator,
        cache: cache_mod.Cache,
        cfg: SessionConfig,
        existing_sid: ?[]const u8,
        debug: bool,
        ctx_ptr: *anyopaque,
        csrf_sink: *?[]const u8,
        cookie_setter: *const fn (*anyopaque, []const u8, []const u8, u64, []const u8, config.SameSite, bool) void,
        cookie_clearer: *const fn (*anyopaque, []const u8, []const u8) void,
    ) !Session {
        if (existing_sid) |sid| {
            if (isValidSessionId(sid)) {
                const key = try std.fmt.allocPrint(arena, "{s}{s}", .{ cfg.key_prefix, sid });
                if (try cache.get(arena, key)) |raw_json| {
                    if (std.json.parseFromSliceLeaky(SessionPayload, arena, raw_json, .{
                        .ignore_unknown_fields = true,
                    })) |parsed| {
                        var entries: std.ArrayList(Entry) = .empty;
                        try entries.appendSlice(arena, parsed.entries);
                        csrf_sink.* = parsed.csrf_token;
                        return .{
                            .io = io,
                            .arena = arena,
                            .cache = cache,
                            .cfg = cfg,
                            .cookie_setter = cookie_setter,
                            .cookie_clearer = cookie_clearer,
                            .csrf_sink = csrf_sink,
                            .ctx_ptr = ctx_ptr,
                            .debug = debug,
                            .id = try arena.dupe(u8, sid),
                            .is_new = false,
                            .csrf_token = parsed.csrf_token,
                            .user_id = parsed.user_id,
                            .entries = entries,
                        };
                    } else |_| {}
                }
            }
        }

        const new_id = try generateToken(io, arena);
        const new_csrf = try generateToken(io, arena);
        csrf_sink.* = new_csrf;
        return .{
            .io = io,
            .arena = arena,
            .cache = cache,
            .cfg = cfg,
            .cookie_setter = cookie_setter,
            .cookie_clearer = cookie_clearer,
            .csrf_sink = csrf_sink,
            .ctx_ptr = ctx_ptr,
            .debug = debug,
            .id = new_id,
            .is_new = true,
            .csrf_token = new_csrf,
        };
    }

    /// Returns the session's per-session CSRF token (also exposed in Kora as `{csrf_token}` and `{! csrf_field() !}`).
    pub fn csrfToken(self: *const Session) []const u8 {
        return self.csrf_token;
    }

    /// Constant-time check verifying a submitted form/header CSRF token against this session.
    pub fn verifyCsrf(self: *const Session, submitted: []const u8) bool {
        return verifyCsrfToken(self.csrf_token, submitted);
    }

    /// Sets the authenticated user ID associated with this session.
    pub fn setUserId(self: *Session, uid: ?[]const u8) void {
        self.user_id = uid;
    }

    /// Returns the value stored under `key`, or `null` if absent.
    pub fn get(self: *const Session, key: []const u8) ?[]const u8 {
        for (self.entries.items) |entry| {
            if (std.mem.eql(u8, entry.key, key)) return entry.value;
        }
        return null;
    }

    /// Sets or overwrites `key` in this session (call `save()` to persist to cache).
    pub fn set(self: *Session, key: []const u8, value: []const u8) !void {
        for (self.entries.items) |*entry| {
            if (std.mem.eql(u8, entry.key, key)) {
                entry.value = try self.arena.dupe(u8, value);
                return;
            }
        }
        try self.entries.append(self.arena, .{
            .key = try self.arena.dupe(u8, key),
            .value = try self.arena.dupe(u8, value),
        });
    }

    /// Removes `key` from this session if present.
    pub fn remove(self: *Session, key: []const u8) void {
        for (self.entries.items, 0..) |entry, i| {
            if (std.mem.eql(u8, entry.key, key)) {
                _ = self.entries.swapRemove(i);
                return;
            }
        }
    }

    /// Persists session state to `Cache` and sends the `HttpOnly` session cookie.
    pub fn save(self: *Session) !void {
        const key = try std.fmt.allocPrint(self.arena, "{s}{s}", .{ self.cfg.key_prefix, self.id });
        const json = try std.json.Stringify.valueAlloc(self.arena, SessionPayload{
            .csrf_token = self.csrf_token,
            .user_id = self.user_id,
            .entries = self.entries.items,
        }, .{});
        try self.cache.set(self.arena, key, json, self.cfg.ttl_seconds);
        self.is_new = false;
        self.csrf_sink.* = self.csrf_token;

        const secure = self.cfg.cookie_secure orelse !self.debug;
        self.cookie_setter(
            self.ctx_ptr,
            self.cfg.cookie_name,
            self.id,
            self.cfg.ttl_seconds,
            self.cfg.cookie_path,
            self.cfg.cookie_same_site,
            secure,
        );
    }

    /// Rotates the session ID and CSRF token (call on login/privilege change to prevent session fixation).
    pub fn regenerate(self: *Session) !void {
        if (!self.is_new) {
            const old_key = try std.fmt.allocPrint(self.arena, "{s}{s}", .{ self.cfg.key_prefix, self.id });
            self.cache.del(self.arena, old_key) catch {};
        }
        self.id = try generateToken(self.io, self.arena);
        self.csrf_token = try generateToken(self.io, self.arena);
        self.csrf_sink.* = self.csrf_token;
        try self.save();
    }

    /// Deletes the session from `Cache` immediately and clears the browser cookie.
    pub fn destroy(self: *Session) !void {
        const key = try std.fmt.allocPrint(self.arena, "{s}{s}", .{ self.cfg.key_prefix, self.id });
        try self.cache.del(self.arena, key);
        self.entries.clearRetainingCapacity();
        self.user_id = null;
        self.csrf_sink.* = null;
        self.cookie_clearer(self.ctx_ptr, self.cfg.cookie_name, self.cfg.cookie_path);
    }
};

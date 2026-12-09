//! Laravel-style one-request flash messages, validation error bags, and old form input
//! stored in a tamper-proof HMAC-SHA256 signed `HttpOnly` cookie (`korent_flash`).
//!
//! Zig 0.16.0 learning references:
//! - `std.Io.Writer.fixed`: https://ziglang.org/documentation/0.16.0/std/#std.Io.Writer.fixed
//! - `std.crypto.timing_safe.eql`: https://ziglang.org/documentation/0.16.0/std/#std.crypto.timing_safe
//! - `std.json.parseFromSliceLeaky`: https://ziglang.org/documentation/0.16.0/std/#std.json.parseFromSliceLeaky
//!
//! Assumptions & invariants:
//! - `decode` allocates decoded JSON buffer + strings into `allocator` using
//!   `parseFromSliceLeaky` (zero-copy/arena-friendly); pass a request arena such as `ctx.arena`.
//! - Signatures are compared with constant-time `std.crypto.timing_safe.eql`.
//! - Payloads exceeding `max_cookie_bytes` (4096 bytes) are rejected safely on decode.
//!
//! Contributor notes:
//! - Cookie format: `<base64url(json)>.<base64url(hmac_sha256)>` (or plain `<base64url(json)>`
//!   when no `secret` is configured in dev/test).
//! - Automatically decoded and cleared on the next `ctx.render(...)` call so Kora templates
//!   can read `{ flash.success }`, `{ flash.error }`, `{ errors.email }`, and `{ old.email }`
//!   with zero database or Redis dependency.

const std = @import("std");
const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
const b64url = std.base64.url_safe_no_pad;
const validation = @import("../validation/fields.zig");

pub const cookie_name = "korent_flash";
const max_cookie_bytes: usize = 4096;

pub const KeyValue = struct {
    key: []const u8,
    value: []const u8,
};

/// Decoded flash payload surviving across a single POST-Redirect-GET hop.
pub const FlashBag = struct {
    messages: []const KeyValue = &.{},
    errors: []const KeyValue = &.{},
    old: []const KeyValue = &.{},

    pub fn isEmpty(self: FlashBag) bool {
        return self.messages.len == 0 and self.errors.len == 0 and self.old.len == 0;
    }

    pub fn getMessage(self: FlashBag, key: []const u8) ?[]const u8 {
        for (self.messages) |kv| {
            if (std.mem.eql(u8, kv.key, key)) return kv.value;
        }
        return null;
    }

    pub fn getError(self: FlashBag, field: []const u8) ?[]const u8 {
        for (self.errors) |kv| {
            if (std.mem.eql(u8, kv.key, field)) return kv.value;
        }
        return null;
    }

    pub fn getOld(self: FlashBag, field: []const u8) ?[]const u8 {
        for (self.old) |kv| {
            if (std.mem.eql(u8, kv.key, field)) return kv.value;
        }
        return null;
    }
};

/// Encodes and optionally HMAC-SHA256 signs a `FlashBag` into a cookie-safe string.
pub fn encode(allocator: std.mem.Allocator, bag: FlashBag, secret: ?[]const u8) ![]u8 {
    var stack_json: [1024]u8 = undefined;
    var fixed_writer = std.Io.Writer.fixed(&stack_json);
    var heap_json: ?[]u8 = null;
    defer if (heap_json) |buf| allocator.free(buf);

    const json: []const u8 = if (std.json.Stringify.value(bag, .{}, &fixed_writer))
        fixed_writer.buffered()
    else |_| blk: {
        const allocated = try std.json.Stringify.valueAlloc(allocator, bag, .{});
        heap_json = allocated;
        break :blk allocated;
    };

    const payload_len = b64url.Encoder.calcSize(json.len);
    if (secret) |sec| {
        if (sec.len > 0) {
            const sig_len = b64url.Encoder.calcSize(HmacSha256.mac_length);
            const out = try allocator.alloc(u8, payload_len + 1 + sig_len);
            errdefer allocator.free(out);

            _ = b64url.Encoder.encode(out[0..payload_len], json);
            var mac: [HmacSha256.mac_length]u8 = undefined;
            HmacSha256.create(&mac, out[0..payload_len], sec);
            out[payload_len] = '.';
            _ = b64url.Encoder.encode(out[payload_len + 1 ..], &mac);
            return out;
        }
    }

    const out = try allocator.alloc(u8, payload_len);
    _ = b64url.Encoder.encode(out, json);
    return out;
}

/// Verifies (when `secret` is non-empty) and decodes a `korent_flash` cookie into `allocator`.
/// Returns an empty `FlashBag` on any tampering, malformed input, or oversized cookie.
pub fn decode(allocator: std.mem.Allocator, raw_cookie: []const u8, secret: ?[]const u8) FlashBag {
    if (raw_cookie.len == 0 or raw_cookie.len > max_cookie_bytes) return .{};

    var payload_b64 = raw_cookie;
    if (secret) |sec| {
        if (sec.len > 0) {
            const dot = std.mem.indexOfScalar(u8, raw_cookie, '.') orelse return .{};
            payload_b64 = raw_cookie[0..dot];
            const sig_b64 = raw_cookie[dot + 1 ..];

            const dec_sig_len = b64url.Decoder.calcSizeForSlice(sig_b64) catch return .{};
            if (dec_sig_len != HmacSha256.mac_length) return .{};
            var actual_mac: [HmacSha256.mac_length]u8 = undefined;
            b64url.Decoder.decode(&actual_mac, sig_b64) catch return .{};

            var expected_mac: [HmacSha256.mac_length]u8 = undefined;
            HmacSha256.create(&expected_mac, payload_b64, sec);
            if (!std.crypto.timing_safe.eql([HmacSha256.mac_length]u8, expected_mac, actual_mac)) {
                return .{};
            }
        }
    } else if (std.mem.indexOfScalar(u8, raw_cookie, '.')) |dot| {
        payload_b64 = raw_cookie[0..dot];
    }

    const decoded_len = b64url.Decoder.calcSizeForSlice(payload_b64) catch return .{};
    const json_bytes = allocator.alloc(u8, decoded_len) catch return .{};
    b64url.Decoder.decode(json_bytes, payload_b64) catch return .{};

    return std.json.parseFromSliceLeaky(FlashBag, allocator, json_bytes, .{
        .ignore_unknown_fields = true,
    }) catch .{};
}

/// Converts a slice of `validation.FieldError` into `[]const KeyValue` for flashing.
pub fn fromValidationErrors(allocator: std.mem.Allocator, errs: []const validation.FieldError) ![]const KeyValue {
    const out = try allocator.alloc(KeyValue, errs.len);
    for (errs, 0..) |e, i| {
        out[i] = .{ .key = e.field, .value = e.message };
    }
    return out;
}

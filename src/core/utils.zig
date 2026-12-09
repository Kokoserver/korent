//! Everyday fullstack web utilities (`korent.utils`):
//! URL slugification, cryptographically secure random tokens, email masking,
//! string truncation, and open-redirect URL safety checks.
//!
//! Zig 0.16.0 learning references:
//! - Cryptographic randomness (`std.Io.random`): https://ziglang.org/documentation/0.16.0/std/#std.Io.random
//! - `std.base64.url_safe_no_pad`: https://ziglang.org/documentation/0.16.0/std/#std.base64
//!
//! Assumptions & invariants:
//! - `randomHex` and `randomToken` use OS CSPRNG entropy via `io.random` and avoid
//!   temporary heap allocations on the stack when `n_bytes <= 64`.
//! - All returned `[]u8` slices are owned by the caller unless an arena allocator is used.

const std = @import("std");
const encoding = @import("encoding.zig");
const b64url = std.base64.url_safe_no_pad;

/// Converts arbitrary text into a lowercase URL-safe slug (`"Hello, World! 2026"` -> `"hello-world-2026"`).
/// Collapses consecutive separators and trims leading/trailing hyphens.
pub fn slugify(allocator: std.mem.Allocator, input: []const u8) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, input.len);

    var last_was_hyphen = true; // prevents leading hyphen
    for (input) |c| {
        if (std.ascii.isAlphanumeric(c)) {
            out.appendAssumeCapacity(std.ascii.toLower(c));
            last_was_hyphen = false;
        } else if (!last_was_hyphen and (c == ' ' or c == '-' or c == '_' or c == '/' or c == '.')) {
            out.appendAssumeCapacity('-');
            last_was_hyphen = true;
        }
    }
    while (out.items.len > 0 and out.items[out.items.len - 1] == '-') {
        _ = out.pop();
    }
    return out.toOwnedSlice(allocator);
}

/// Truncates `input` to at most `max_len` bytes, appending `"..."` when shortened.
pub fn truncate(allocator: std.mem.Allocator, input: []const u8, max_len: usize) std.mem.Allocator.Error![]u8 {
    if (input.len <= max_len) return allocator.dupe(u8, input);
    if (max_len <= 3) return allocator.dupe(u8, input[0..max_len]);

    const keep = max_len - 3;
    const out = try allocator.alloc(u8, max_len);
    @memcpy(out[0..keep], input[0..keep]);
    @memcpy(out[keep..], "...");
    return out;
}

/// Masks the local part of an email address for safe UI/log display (`"ada@korent.dev"` -> `"a**@korent.dev"`).
pub fn maskEmail(allocator: std.mem.Allocator, email: []const u8) std.mem.Allocator.Error![]u8 {
    const at = std.mem.indexOfScalar(u8, email, '@') orelse return allocator.dupe(u8, "***");
    const domain = email[at..];
    if (at == 0) return std.fmt.allocPrint(allocator, "***{s}", .{domain});
    return std.fmt.allocPrint(allocator, "{c}**{s}", .{ email[0], domain });
}

/// Generates `n_bytes` of OS CSPRNG entropy encoded as lowercase hex (`2 * n_bytes` chars).
/// Useful for password-reset tokens, email verification codes, and API keys.
pub fn randomHex(io: std.Io, allocator: std.mem.Allocator, n_bytes: usize) std.mem.Allocator.Error![]u8 {
    var stack_raw: [64]u8 = undefined;
    const heap_raw = if (n_bytes > stack_raw.len) try allocator.alloc(u8, n_bytes) else null;
    defer if (heap_raw) |buf| allocator.free(buf);
    const raw = if (heap_raw) |buf| buf else stack_raw[0..n_bytes];
    io.random(raw);

    const out = try allocator.alloc(u8, n_bytes * 2);
    for (raw, 0..) |b, i| {
        out[i * 2 ..][0..2].* = encoding.hex_pairs_lower[b];
    }
    return out;
}

/// Generates `n_bytes` of OS CSPRNG entropy encoded as unpadded URL-safe base64.
pub fn randomToken(io: std.Io, allocator: std.mem.Allocator, n_bytes: usize) std.mem.Allocator.Error![]u8 {
    var stack_raw: [64]u8 = undefined;
    const heap_raw = if (n_bytes > stack_raw.len) try allocator.alloc(u8, n_bytes) else null;
    defer if (heap_raw) |buf| allocator.free(buf);
    const raw = if (heap_raw) |buf| buf else stack_raw[0..n_bytes];
    io.random(raw);

    const out = try allocator.alloc(u8, b64url.Encoder.calcSize(n_bytes));
    _ = b64url.Encoder.encode(out, raw);
    return out;
}

/// Returns `true` only if `target` is a safe relative redirect path (prevents open-redirect attacks).
/// Accepts `"/dashboard"` or `"/items?page=2"`, rejects `"https://evil.com"`, `"//evil.com"`,
/// backslashes, and control characters.
pub fn isSafeRedirectUrl(target: []const u8) bool {
    if (target.len == 0 or target[0] != '/') return false;
    if (target.len > 1 and (target[1] == '/' or target[1] == '\\')) return false;
    for (target) |c| {
        if (c < 0x20 or c == 0x7f or c == '\\') return false;
    }
    return true;
}

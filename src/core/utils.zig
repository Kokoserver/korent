//! Everyday fullstack web utilities (`korent.utils`):
//! URL slugification, cryptographically secure random tokens, email masking,
//! string truncation, and open-redirect URL safety checks.

const std = @import("std");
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
            try out.append(allocator, std.ascii.toLower(c));
            last_was_hyphen = false;
        } else if (!last_was_hyphen and (c == ' ' or c == '-' or c == '_' or c == '/' or c == '.')) {
            try out.append(allocator, '-');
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
    const hex = "0123456789abcdef";
    const raw = try allocator.alloc(u8, n_bytes);
    defer allocator.free(raw);
    io.random(raw);

    const out = try allocator.alloc(u8, n_bytes * 2);
    for (raw, 0..) |b, i| {
        out[i * 2] = hex[b >> 4];
        out[i * 2 + 1] = hex[b & 0x0f];
    }
    return out;
}

/// Generates `n_bytes` of OS CSPRNG entropy encoded as unpadded URL-safe base64.
pub fn randomToken(io: std.Io, allocator: std.mem.Allocator, n_bytes: usize) std.mem.Allocator.Error![]u8 {
    const raw = try allocator.alloc(u8, n_bytes);
    defer allocator.free(raw);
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

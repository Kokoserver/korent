//! Ergonomic string utilities (`korent.str`) that replace verbose `std.mem` / `std.ascii`
//! boilerplate in handlers, services, and templates.
//!
//! Contributor notes:
//! - Comparison, search, and trimming helpers are zero-allocation and inline-friendly.
//! - Transforming helpers (`lower`, `upper`, `replace`, `join`, `split`, `concat`) accept
//!   an allocator (typically `ctx.arena` in route handlers).

const std = @import("std");
const utils = @import("utils.zig");

const ascii_whitespace = " \t\r\n";

// ============================================================================
// Comparisons & Predicates (Zero-Allocation)
// ============================================================================

/// Returns `true` if `a` and `b` have identical bytes (`std.mem.eql(u8, a, b)`).
pub inline fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Alias for `eql(a, b)`.
pub inline fn equal(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Returns `true` if `a` and `b` match ignoring ASCII case.
pub inline fn eqlIgnoreCase(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

/// Returns `true` if `s` has length 0.
pub inline fn isEmpty(s: []const u8) bool {
    return s.len == 0;
}

/// Returns `true` if `s` is empty or contains only ASCII whitespace (`' '`, `'\t'`, `'\r'`, `'\n'`).
pub inline fn isBlank(s: []const u8) bool {
    return trim(s).len == 0;
}

/// Returns `true` if `s` begins with `prefix`.
pub inline fn startsWith(s: []const u8, prefix: []const u8) bool {
    return std.mem.startsWith(u8, s, prefix);
}

/// Returns `true` if `s` ends with `suffix`.
pub inline fn endsWith(s: []const u8, suffix: []const u8) bool {
    return std.mem.endsWith(u8, s, suffix);
}

/// Returns `true` if `needle` appears anywhere inside `s`.
pub inline fn contains(s: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, s, needle) != null;
}

/// Returns `true` if `needle` appears anywhere inside `s` (ASCII case-insensitive).
pub fn containsIgnoreCase(s: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > s.len) return false;
    var i: usize = 0;
    while (i + needle.len <= s.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(s[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// Returns the byte index of the first occurrence of `needle` in `s`, or `null`.
pub inline fn indexOf(s: []const u8, needle: []const u8) ?usize {
    return std.mem.indexOf(u8, s, needle);
}

/// Returns the byte index of the last occurrence of `needle` in `s`, or `null`.
pub inline fn lastIndexOf(s: []const u8, needle: []const u8) ?usize {
    return std.mem.lastIndexOf(u8, s, needle);
}

/// Counts non-overlapping occurrences of `needle` inside `s`.
pub inline fn count(s: []const u8, needle: []const u8) usize {
    return std.mem.count(u8, s, needle);
}

// ============================================================================
// Trimming & Slicing (Zero-Allocation)
// ============================================================================

/// Trims leading and trailing ASCII whitespace (`" \t\r\n"`).
pub inline fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, ascii_whitespace);
}

/// Trims leading ASCII whitespace.
pub inline fn trimLeft(s: []const u8) []const u8 {
    return std.mem.trimStart(u8, s, ascii_whitespace);
}

/// Trims trailing ASCII whitespace.
pub inline fn trimRight(s: []const u8) []const u8 {
    return std.mem.trimEnd(u8, s, ascii_whitespace);
}

/// Trims any bytes in `chars` from both ends of `s`.
pub inline fn trimChars(s: []const u8, chars: []const u8) []const u8 {
    return std.mem.trim(u8, s, chars);
}

/// Removes `prefix` from the start of `s` if present, otherwise returns `s` unchanged.
pub inline fn stripPrefix(s: []const u8, prefix: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, s, prefix)) s[prefix.len..] else s;
}

/// Removes `suffix` from the end of `s` if present, otherwise returns `s` unchanged.
pub inline fn stripSuffix(s: []const u8, suffix: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, s, suffix)) s[0 .. s.len - suffix.len] else s;
}

/// Returns the slice before the first occurrence of `delim`, or `null` if `delim` is absent.
pub inline fn before(s: []const u8, delim: []const u8) ?[]const u8 {
    const idx = std.mem.indexOf(u8, s, delim) orelse return null;
    return s[0..idx];
}

/// Returns the slice after the first occurrence of `delim`, or `null` if `delim` is absent.
pub inline fn after(s: []const u8, delim: []const u8) ?[]const u8 {
    const idx = std.mem.indexOf(u8, s, delim) orelse return null;
    return s[idx + delim.len ..];
}

// ============================================================================
// Transforming & Building (Allocator-Backed, Ideal with `ctx.arena`)
// ============================================================================

/// Returns an ASCII-lowercased copy of `s`.
pub fn lower(allocator: std.mem.Allocator, s: []const u8) std.mem.Allocator.Error![]u8 {
    const out = try allocator.alloc(u8, s.len);
    for (s, 0..) |c, i| out[i] = std.ascii.toLower(c);
    return out;
}

/// Returns an ASCII-uppercased copy of `s`.
pub fn upper(allocator: std.mem.Allocator, s: []const u8) std.mem.Allocator.Error![]u8 {
    const out = try allocator.alloc(u8, s.len);
    for (s, 0..) |c, i| out[i] = std.ascii.toUpper(c);
    return out;
}

/// Capitalizes the first ASCII byte and lowercases the rest (`"hELLO"` -> `"Hello"`).
pub fn capitalize(allocator: std.mem.Allocator, s: []const u8) std.mem.Allocator.Error![]u8 {
    const out = try allocator.alloc(u8, s.len);
    if (s.len == 0) return out;
    out[0] = std.ascii.toUpper(s[0]);
    for (s[1..], 1..) |c, i| out[i] = std.ascii.toLower(c);
    return out;
}

/// Replaces all non-overlapping occurrences of `needle` in `s` with `replacement`.
pub fn replace(allocator: std.mem.Allocator, s: []const u8, needle: []const u8, replacement: []const u8) std.mem.Allocator.Error![]u8 {
    if (needle.len == 0) return allocator.dupe(u8, s);
    return std.mem.replaceOwned(u8, allocator, s, needle, replacement);
}

/// Joins `parts` with `sep` in a single exact allocation.
pub fn join(allocator: std.mem.Allocator, sep: []const u8, parts: []const []const u8) std.mem.Allocator.Error![]u8 {
    return std.mem.join(allocator, sep, parts);
}

/// Concatenates `parts` with no separator in a single exact allocation.
pub fn concat(allocator: std.mem.Allocator, parts: []const []const u8) std.mem.Allocator.Error![]u8 {
    return std.mem.concat(allocator, u8, parts);
}

/// Splits `s` by `delim` into an allocated slice of sub-slices (no copying of element bytes).
pub fn split(allocator: std.mem.Allocator, s: []const u8, delim: []const u8) std.mem.Allocator.Error![][]const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    errdefer list.deinit(allocator);
    var it = std.mem.splitSequence(u8, s, delim);
    while (it.next()) |part| {
        try list.append(allocator, part);
    }
    return list.toOwnedSlice(allocator);
}

/// Repeats `s` `n` times in a single exact allocation.
pub fn repeat(allocator: std.mem.Allocator, s: []const u8, n: usize) std.mem.Allocator.Error![]u8 {
    const out = try allocator.alloc(u8, s.len * n);
    for (0..n) |i| {
        @memcpy(out[i * s.len .. (i + 1) * s.len], s);
    }
    return out;
}

/// Re-exports from `korent.utils` for one-stop string convenience.
pub const slugify = utils.slugify;
pub const truncate = utils.truncate;
pub const maskEmail = utils.maskEmail;

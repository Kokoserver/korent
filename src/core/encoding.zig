//! Shared zero-allocation encoding, lookup tables, and integer formatting helpers.
//!
//! Used across Korent's hot paths (`Uuid`, `Query.buildSql`, `S3Backend`, `HttpClient`,
//! `oauth2`, `Kora`, `router.urlDecodeForm`) to eliminate duplicated hex tables,
//! byte-by-byte `ArrayList` percent-encoding loops, and `std.fmt` overhead.
//!
//! Zig 0.17.0 learning references:
//! - Compile-time evaluation (`comptime`): https://ziglang.org/documentation/0.17.0/#comptime
//! - Fixed-size arrays (`[N]T`): https://ziglang.org/documentation/0.17.0/#Arrays
//! - Slices (`[]const T`): https://ziglang.org/documentation/0.17.0/#Slices
//! - Loop unrolling (`inline for`): https://ziglang.org/documentation/0.17.0/#inline-for
//!
//! Assumptions & invariants:
//! - Lookup tables (`hex_nibble`, `hex_pairs_lower`, `hex_pairs_upper`) are materialized
//!   once in `.rodata` at compile time so runtime lookups are single-instruction indexed loads.
//! - `appendPercentEncoded` follows RFC 3986 unreserved characters (`ALPHA / DIGIT / "-" / "." / "_" / "~"`).
//!   When `encode_slash == false` (S3 object keys), `'/'` is preserved verbatim.
//! - `formatUintBuf` / `formatIntBuf` format base-10 ASCII directly into caller stack buffers
//!   without locale or `std.Io.Writer` formatting overhead.

const std = @import("std");

/// Sentinel stored in `hex_nibble` for any non-hexadecimal byte.
pub const invalid_hex_nibble: u8 = 0xff;

/// Comptime 256-byte ASCII hex-nibble lookup table (`0..15` for valid hex, `0xff` otherwise).
/// Indexing by any `u8` avoids branches for `'0'..'9'`, `'a'..'f'`, `'A'..'F'`.
pub const hex_nibble: [256]u8 = blk: {
    var table: [256]u8 = @splat(invalid_hex_nibble);
    for ('0'..('9' + 1)) |c| table[c] = @intCast(c - '0');
    for ('a'..('f' + 1)) |c| table[c] = @intCast(c - 'a' + 10);
    for ('A'..('F' + 1)) |c| table[c] = @intCast(c - 'A' + 10);
    break :blk table;
};

/// Comptime lookup table mapping every byte `0..255` to its 2-character lowercase hex pair.
/// Allows 2-byte `@memcpy` / array assignment instead of two nibble shifts per byte.
pub const hex_pairs_lower: [256][2]u8 = buildHexPairs("0123456789abcdef");

/// Comptime lookup table mapping every byte `0..255` to its 2-character uppercase hex pair.
pub const hex_pairs_upper: [256][2]u8 = buildHexPairs("0123456789ABCDEF");

fn buildHexPairs(comptime alphabet: *const [16]u8) [256][2]u8 {
    @setEvalBranchQuota(2000);
    var table: [256][2]u8 = undefined;
    for (0..256) |b| {
        table[b] = .{ alphabet[b >> 4], alphabet[b & 0x0f] };
    }
    return table;
}

/// Comptime lookup table marking RFC 3986 unreserved bytes (`A-Z`, `a-z`, `0-9`, `-`, `_`, `.`, `~`).
const unreserved_table: [256]bool = blk: {
    var table: [256]bool = @splat(false);
    for ('A'..('Z' + 1)) |c| table[c] = true;
    for ('a'..('z' + 1)) |c| table[c] = true;
    for ('0'..('9' + 1)) |c| table[c] = true;
    table['-'] = true;
    table['_'] = true;
    table['.'] = true;
    table['~'] = true;
    break :blk table;
};

/// Appends `input` to `out` using RFC 3986 percent-encoding (`%XX` uppercase).
///
/// Performance & memory behavior:
/// - Pre-reserves at least `input.len` bytes once up front.
/// - Scans contiguous unreserved spans and copies each span in bulk via `appendSlice`
///   instead of calling `out.append` byte-by-byte.
/// - Pass `encode_slash = true` for query/form values and `encode_slash = false` for S3 URI paths.
pub fn appendPercentEncoded(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    input: []const u8,
    encode_slash: bool,
) std.mem.Allocator.Error!void {
    if (input.len == 0) return;
    try out.ensureUnusedCapacity(allocator, input.len);

    var chunk_start: usize = 0;
    for (input, 0..) |c, i| {
        const keep = unreserved_table[c] or (!encode_slash and c == '/');
        if (!keep) {
            if (i > chunk_start) {
                try out.appendSlice(allocator, input[chunk_start..i]);
            }
            const hex = hex_pairs_upper[c];
            try out.appendSlice(allocator, &.{ '%', hex[0], hex[1] });
            chunk_start = i + 1;
        }
    }
    if (chunk_start < input.len) {
        try out.appendSlice(allocator, input[chunk_start..]);
    }
}

/// Formats an unsigned 64-bit integer as base-10 ASCII into `buf` with zero heap allocations.
/// Returned slice is a sub-slice of `buf` (`buf[start..20]`).
///
/// Assumption: `20` bytes is always sufficient because `std.math.maxInt(u64) == 18446744073709551615`
/// has exactly 20 decimal digits.
pub fn formatUintBuf(buf: *[20]u8, value: u64) []const u8 {
    var v = value;
    var i: usize = buf.len;
    while (true) {
        i -= 1;
        buf[i] = @intCast('0' + (v % 10));
        v /= 10;
        if (v == 0) break;
    }
    return buf[i..];
}

/// Formats a signed 64-bit integer as base-10 ASCII into `buf` with zero heap allocations.
/// Safely handles `std.math.minInt(i64)` (`-9223372036854775808`) via `@abs(value)` without overflow.
pub fn formatIntBuf(buf: *[21]u8, value: i64) []const u8 {
    const mag: u64 = @abs(value);
    var mag_v = mag;
    var i: usize = buf.len;
    while (true) {
        i -= 1;
        buf[i] = @intCast('0' + (mag_v % 10));
        mag_v /= 10;
        if (mag_v == 0) break;
    }
    if (value < 0) {
        i -= 1;
        buf[i] = '-';
    }
    return buf[i..];
}

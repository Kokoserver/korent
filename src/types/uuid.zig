//! RFC 4122 UUID value type with v4 generation, fast hyphenated string parsing,
//! formatting, validation integration, and JSON serialization.
//!
//! Contributor notes:
//! - `is_validated_field = true` and `openapi_format = "uuid"` opt `Uuid` into
//!   Korent's comptime validation (`src/validation/fields.zig`) and OpenAPI/TS
//!   schema generation (`src/core/router.zig`, `src/docs/`).
//! - `parse` uses a comptime 256-byte lookup table instead of `std.fmt.parseInt`
//!   because UUID parsing runs on every `:id` route parameter and DB row decode.

const std = @import("std");

/// Comptime ASCII hex-nibble lookup table (`0xFF` marks an invalid hex digit).
const hex_nibble: [256]u8 = blk: {
    var table = [_]u8{0xff} ** 256;
    for ('0'..'9' + 1) |c| table[c] = @intCast(c - '0');
    for ('a'..'f' + 1) |c| table[c] = @intCast(c - 'a' + 10);
    for ('A'..'F' + 1) |c| table[c] = @intCast(c - 'A' + 10);
    break :blk table;
};

/// Byte offsets of each hex pair in a canonical 36-char hyphenated UUID string.
const uuid_hex_offsets = [_]usize{ 0, 2, 4, 6, 9, 11, 14, 16, 19, 21, 24, 26, 28, 30, 32, 34 };

/// 128-bit UUID stored as 16 raw bytes.
pub const Uuid = struct {
    /// Marker read at comptime by `router.zig` and `validation/fields.zig`.
    pub const is_validated_field = true;
    /// OpenAPI 3.1 format hint emitted for UUID parameters and schema fields.
    pub const openapi_format: ?[]const u8 = "uuid";
    bytes: [16]u8,

    /// Generates a cryptographically random UUIDv4 using `io`.
    pub fn v4(io: std.Io) Uuid {
        // Step 1: Fill 16 random bytes from the OS CSPRNG.
        var b: [16]u8 = undefined;
        io.random(&b);

        // Step 2: Set RFC 4122 version (4 -> 0100xxxx) and variant (10xxxxxx) bits.
        b[6] = (b[6] & 0x0f) | 0x40;
        b[8] = (b[8] & 0x3f) | 0x80;
        return .{ .bytes = b };
    }

    /// Parses a standard 36-character hyphenated UUID string (`xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx`).
    /// Accepts both lowercase and uppercase hex digits with zero heap allocations.
    pub fn parse(s: []const u8) !Uuid {
        // Step 1: Validate length and hyphen positions before indexing hex pairs.
        if (s.len != 36 or s[8] != '-' or s[13] != '-' or s[18] != '-' or s[23] != '-') {
            return error.InvalidUuid;
        }

        // Step 2: Decode all 16 byte pairs via direct table lookup (avoids 16 `parseInt` calls).
        var b: [16]u8 = undefined;
        inline for (uuid_hex_offsets, 0..) |pos, i| {
            const hi = hex_nibble[s[pos]];
            const lo = hex_nibble[s[pos + 1]];
            if ((hi | lo) == 0xff) return error.InvalidUuid;
            b[i] = (hi << 4) | lo;
        }
        return .{ .bytes = b };
    }

    /// Formats the UUID as a lowercase 36-character hyphenated string inside `buf`.
    pub fn toString(self: Uuid, buf: *[36]u8) []const u8 {
        const hex = "0123456789abcdef";
        buf[8] = '-';
        buf[13] = '-';
        buf[18] = '-';
        buf[23] = '-';
        inline for (uuid_hex_offsets, 0..) |pos, i| {
            const byte = self.bytes[i];
            buf[pos] = hex[byte >> 4];
            buf[pos + 1] = hex[byte & 0x0f];
        }
        return buf[0..36];
    }

    /// Always succeeds once parsed into a `Uuid` value.
    pub fn validate(_: Uuid) ?[]const u8 {
        return null;
    }

    /// Custom JSON parser accepting a standard 36-character UUID string.
    pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !Uuid {
        const raw = try std.json.innerParse([]const u8, allocator, source, options);
        return Uuid.parse(raw) catch return error.UnexpectedToken;
    }

    /// Custom JSON serializer emitting a lowercase hyphenated UUID string.
    pub fn jsonStringify(self: Uuid, jw: anytype) !void {
        var buf: [36]u8 = undefined;
        try jw.write(self.toString(&buf));
    }
};

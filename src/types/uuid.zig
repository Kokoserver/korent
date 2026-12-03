const std = @import("std");

pub const Uuid = struct {
    pub const is_validated_field = true;
    pub const openapi_format: ?[]const u8 = "uuid";
    bytes: [16]u8,

    pub fn v4(io: std.Io) Uuid {
        var b: [16]u8 = undefined;
        io.random(&b);
        b[6] = (b[6] & 0x0f) | 0x40;
        b[8] = (b[8] & 0x3f) | 0x80;
        return .{ .bytes = b };
    }

    pub fn parse(s: []const u8) !Uuid {
        if (s.len != 36 or s[8] != '-' or s[13] != '-' or s[18] != '-' or s[23] != '-') {
            return error.InvalidUuid;
        }
        var b: [16]u8 = undefined;
        const offsets = [_]usize{ 0, 2, 4, 6, 9, 11, 14, 16, 19, 21, 24, 26, 28, 30, 32, 34 };
        for (offsets, 0..) |pos, i| {
            b[i] = std.fmt.parseInt(u8, s[pos .. pos + 2], 16) catch return error.InvalidUuid;
        }
        return .{ .bytes = b };
    }

    pub fn toString(self: Uuid, buf: *[36]u8) []const u8 {
        const hex = "0123456789abcdef";
        const groups = [_]usize{ 4, 2, 2, 2, 6 };
        var i: usize = 0;
        var out: usize = 0;
        for (groups, 0..) |g, gi| {
            if (gi > 0) {
                buf[out] = '-';
                out += 1;
            }
            for (0..g) |_| {
                buf[out] = hex[self.bytes[i] >> 4];
                buf[out + 1] = hex[self.bytes[i] & 0x0f];
                out += 2;
                i += 1;
            }
        }
        return buf[0..36];
    }

    pub fn validate(_: Uuid) ?[]const u8 {
        return null;
    }

    pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !Uuid {
        const raw = try std.json.innerParse([]const u8, allocator, source, options);
        return Uuid.parse(raw) catch return error.UnexpectedToken;
    }

    pub fn jsonStringify(self: Uuid, jw: anytype) !void {
        var buf: [36]u8 = undefined;
        try jw.write(self.toString(&buf));
    }
};

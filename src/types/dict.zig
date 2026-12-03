//! Dynamic JSON object builder backed by `std.json.ObjectMap`.
//! Designed for quick ad-hoc JSON responses using the per-request arena allocator.

const std = @import("std");

/// Arena-friendly dynamic key-value dictionary that serializes directly to a JSON object.
pub const Dict = struct {
    allocator: std.mem.Allocator,
    map: std.json.ObjectMap,

    /// Initializes an empty `Dict` backed by `allocator`.
    pub fn init(allocator: std.mem.Allocator) Dict {
        return .{
            .allocator = allocator,
            .map = .empty,
        };
    }

    /// Inserts or replaces `key` with a Zig primitive, string, `null`, or nested `Dict`.
    pub fn set(self: *Dict, key: []const u8, value: anytype) !void {
        try self.map.put(self.allocator, key, toJsonValue(value));
    }

    /// Looks up a previously stored JSON value by key.
    pub fn get(self: *const Dict, key: []const u8) ?std.json.Value {
        return self.map.get(key);
    }

    /// Custom JSON serializer used by `std.json.Stringify`.
    pub fn jsonStringify(self: Dict, jw: anytype) !void {
        try jw.write(std.json.Value{ .object = self.map });
    }
};

fn toJsonValue(value: anytype) std.json.Value {
    const T = @TypeOf(value);
    if (T == Dict) return .{ .object = value.map };
    if (T == bool) return .{ .bool = value };
    if (T == []const u8 or T == []u8) return .{ .string = value };

    return switch (@typeInfo(T)) {
        .comptime_int, .int => .{ .integer = @intCast(value) },
        .comptime_float, .float => .{ .float = @floatCast(value) },
        .pointer => |p| if (p.size == .one and @typeInfo(p.child) == .array and @typeInfo(p.child).array.child == u8)
            .{ .string = value }
        else
            @compileError("Unsupported Dict value type: " ++ @typeName(T)),
        .null => .null,
        else => @compileError("Unsupported Dict value type: " ++ @typeName(T)),
    };
}

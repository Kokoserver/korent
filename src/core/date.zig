//! Everyday UTC date and time utilities (`korent.date` / `korent.DateTime`).
//! Covers current timestamps, ISO-8601 parsing & formatting, Carbon-style date arithmetic,
//! expiry checks, calendar helpers, and human-readable relative time (`diffForHumans`).
//!
//! Contributor notes:
//! - Calendar conversions use Howard Hinnant's O(1) civil-from-days / days-from-civil
//!   algorithms, avoiding loops over years/months and supporting dates before 1970.
//! - Zero-allocation formatting (`formatDateBuf`, `formatIso8601Buf`) writes directly
//!   into caller-provided stack buffers; allocating variants are ideal with `ctx.arena`.

const std = @import("std");

pub const seconds_per_minute: i64 = 60;
pub const seconds_per_hour: i64 = 3_600;
pub const seconds_per_day: i64 = 86_400;
pub const seconds_per_week: i64 = 604_800;

pub const Weekday = enum(u3) {
    sunday = 0,
    monday = 1,
    tuesday = 2,
    wednesday = 3,
    thursday = 4,
    friday = 5,
    saturday = 6,
};

pub const ParseError = error{
    InvalidFormat,
    InvalidDate,
    InvalidTime,
    InvalidOffset,
};

/// Returns `true` if `year` is a Gregorian leap year.
pub fn isLeapYear(year: i64) bool {
    return (@mod(year, 4) == 0 and @mod(year, 100) != 0) or (@mod(year, 400) == 0);
}

/// Returns the number of calendar days in `(year, month)` (`month` in `1..12`).
pub fn daysInMonth(year: i64, month: u8) u8 {
    return switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        2 => if (isLeapYear(year)) 29 else 28,
        else => 0,
    };
}

/// Returns the current Unix timestamp in whole seconds (UTC).
pub fn nowTimestamp(io: std.Io) i64 {
    return std.Io.Clock.real.now(io).toSeconds();
}

/// Returns the current Unix timestamp in milliseconds (UTC).
pub fn nowMillis(io: std.Io) i64 {
    return std.Io.Clock.real.now(io).toMilliseconds();
}

/// Returns the current UTC `DateTime`.
pub fn now(io: std.Io) DateTime {
    return DateTime.fromTimestamp(nowTimestamp(io));
}

/// UTC calendar date & time with ISO-8601 parsing/formatting, arithmetic, and JSON support.
pub const DateTime = struct {
    year: i32,
    month: u8, // 1..12
    day: u8, // 1..31
    hour: u8 = 0, // 0..23
    minute: u8 = 0, // 0..59
    second: u8 = 0, // 0..59

    /// Converts a Unix timestamp (seconds since 1970-01-01T00:00:00Z) to a UTC `DateTime`.
    pub fn fromTimestamp(unix_seconds: i64) DateTime {
        const days = @divFloor(unix_seconds, seconds_per_day);
        const secs_of_day: u64 = @intCast(@mod(unix_seconds, seconds_per_day));

        // Howard Hinnant's civil_from_days algorithm (epoch shifted to 0000-03-01).
        const z = days + 719468;
        const era = @divFloor(z, 146097);
        const doe: u64 = @intCast(z - era * 146097); // [0, 146096]
        const yoe: u64 = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365; // [0, 399]
        const y_raw: i64 = @as(i64, @intCast(yoe)) + era * 400;
        const doy: u64 = doe - (365 * yoe + yoe / 4 - yoe / 100); // [0, 365]
        const mp: u64 = (5 * doy + 2) / 153; // [0, 11]
        const d: u8 = @intCast(doy - (153 * mp + 2) / 5 + 1); // [1, 31]
        const m: u8 = @intCast(if (mp < 10) mp + 3 else mp - 9); // [1, 12]
        const y: i32 = @intCast(if (m <= 2) y_raw + 1 else y_raw);

        return .{
            .year = y,
            .month = m,
            .day = d,
            .hour = @intCast(secs_of_day / 3600),
            .minute = @intCast((secs_of_day % 3600) / 60),
            .second = @intCast(secs_of_day % 60),
        };
    }

    /// Converts this UTC `DateTime` to a Unix timestamp in seconds.
    pub fn toTimestamp(self: DateTime) i64 {
        // Howard Hinnant's days_from_civil algorithm.
        const y: i64 = if (self.month <= 2) @as(i64, self.year) - 1 else @as(i64, self.year);
        const era = @divFloor(y, 400);
        const yoe: u64 = @intCast(y - era * 400);
        const m: u64 = self.month;
        const doy: u64 = (153 * (if (m > 2) m - 3 else m + 9) + 2) / 5 + self.day - 1;
        const doe: u64 = yoe * 365 + yoe / 4 - yoe / 100 + doy;
        const days: i64 = era * 146097 + @as(i64, @intCast(doe)) - 719468;

        return days * seconds_per_day +
            @as(i64, self.hour) * seconds_per_hour +
            @as(i64, self.minute) * seconds_per_minute +
            @as(i64, self.second);
    }

    /// Parses an ISO-8601 date string (`"YYYY-MM-DD"`) and validates calendar bounds.
    pub fn parseDate(s: []const u8) ParseError!DateTime {
        if (s.len != 10 or s[4] != '-' or s[7] != '-') return error.InvalidFormat;
        const year = std.fmt.parseInt(i32, s[0..4], 10) catch return error.InvalidDate;
        const month = std.fmt.parseInt(u8, s[5..7], 10) catch return error.InvalidDate;
        const day = std.fmt.parseInt(u8, s[8..10], 10) catch return error.InvalidDate;
        if (month < 1 or month > 12) return error.InvalidDate;
        if (day < 1 or day > daysInMonth(year, month)) return error.InvalidDate;
        return .{ .year = year, .month = month, .day = day };
    }

    /// Parses an ISO-8601 timestamp (`"YYYY-MM-DDTHH:MM:SSZ"`, `"YYYY-MM-DD HH:MM:SS"`,
    /// optional fractional seconds, and optional `±HH:MM` UTC offset) and normalizes to UTC.
    pub fn parseIso8601(s: []const u8) ParseError!DateTime {
        if (s.len == 10) return parseDate(s);
        if (s.len < 19) return error.InvalidFormat;
        if (s[10] != 'T' and s[10] != 't' and s[10] != ' ') return error.InvalidFormat;
        if (s[13] != ':' or s[16] != ':') return error.InvalidFormat;

        var dt = try parseDate(s[0..10]);
        dt.hour = std.fmt.parseInt(u8, s[11..13], 10) catch return error.InvalidTime;
        dt.minute = std.fmt.parseInt(u8, s[14..16], 10) catch return error.InvalidTime;
        dt.second = std.fmt.parseInt(u8, s[17..19], 10) catch return error.InvalidTime;
        if (dt.hour > 23 or dt.minute > 59 or dt.second > 59) return error.InvalidTime;

        var rest = s[19..];
        // Skip optional fractional seconds (e.g. `.123456`).
        if (rest.len > 0 and rest[0] == '.') {
            var i: usize = 1;
            while (i < rest.len and std.ascii.isDigit(rest[i])) : (i += 1) {}
            if (i == 1) return error.InvalidFormat;
            rest = rest[i..];
        }

        if (rest.len == 0 or (rest.len == 1 and (rest[0] == 'Z' or rest[0] == 'z'))) {
            return dt;
        }
        if (rest.len == 6 and (rest[0] == '+' or rest[0] == '-') and rest[3] == ':') {
            const oh = std.fmt.parseInt(i64, rest[1..3], 10) catch return error.InvalidOffset;
            const om = std.fmt.parseInt(i64, rest[4..6], 10) catch return error.InvalidOffset;
            if (oh > 23 or om > 59) return error.InvalidOffset;
            const offset_secs = oh * seconds_per_hour + om * seconds_per_minute;
            const utc_ts = if (rest[0] == '+') dt.toTimestamp() - offset_secs else dt.toTimestamp() + offset_secs;
            return fromTimestamp(utc_ts);
        }
        return error.InvalidFormat;
    }

    /// Formats as `"YYYY-MM-DD"` into `buf` with zero heap allocations.
    pub fn formatDateBuf(self: DateTime, buf: *[10]u8) []const u8 {
        const y: u32 = @intCast(@max(0, self.year));
        return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{ y, self.month, self.day }) catch unreachable;
    }

    /// Formats as `"YYYY-MM-DDTHH:MM:SSZ"` into `buf` with zero heap allocations.
    pub fn formatIso8601Buf(self: DateTime, buf: *[20]u8) []const u8 {
        const y: u32 = @intCast(@max(0, self.year));
        return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
            y, self.month, self.day, self.hour, self.minute, self.second,
        }) catch unreachable;
    }

    /// Allocates and returns `"YYYY-MM-DD"`.
    pub fn formatDate(self: DateTime, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        const buf = try allocator.create([10]u8);
        return @constCast(self.formatDateBuf(buf));
    }

    /// Allocates and returns `"YYYY-MM-DDTHH:MM:SSZ"`.
    pub fn formatIso8601(self: DateTime, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        const buf = try allocator.create([20]u8);
        return @constCast(self.formatIso8601Buf(buf));
    }

    /// Returns a new `DateTime` shifted by `n` seconds (negative values subtract).
    pub fn addSeconds(self: DateTime, n: i64) DateTime {
        return fromTimestamp(self.toTimestamp() + n);
    }

    pub fn addMinutes(self: DateTime, n: i64) DateTime {
        return self.addSeconds(n * seconds_per_minute);
    }

    pub fn addHours(self: DateTime, n: i64) DateTime {
        return self.addSeconds(n * seconds_per_hour);
    }

    pub fn addDays(self: DateTime, n: i64) DateTime {
        return self.addSeconds(n * seconds_per_day);
    }

    pub fn addWeeks(self: DateTime, n: i64) DateTime {
        return self.addSeconds(n * seconds_per_week);
    }

    /// Returns `self - other` in seconds.
    pub fn diffSeconds(self: DateTime, other: DateTime) i64 {
        return self.toTimestamp() - other.toTimestamp();
    }

    pub fn isBefore(self: DateTime, other: DateTime) bool {
        return self.toTimestamp() < other.toTimestamp();
    }

    pub fn isAfter(self: DateTime, other: DateTime) bool {
        return self.toTimestamp() > other.toTimestamp();
    }

    pub fn isExpired(self: DateTime, io: std.Io) bool {
        return self.toTimestamp() <= nowTimestamp(io);
    }

    pub fn isExpiredAt(self: DateTime, now_sec: i64) bool {
        return self.toTimestamp() <= now_sec;
    }

    /// Returns `00:00:00` on the same UTC calendar date.
    pub fn startOfDay(self: DateTime) DateTime {
        return .{ .year = self.year, .month = self.month, .day = self.day, .hour = 0, .minute = 0, .second = 0 };
    }

    /// Returns `23:59:59` on the same UTC calendar date.
    pub fn endOfDay(self: DateTime) DateTime {
        return .{ .year = self.year, .month = self.month, .day = self.day, .hour = 23, .minute = 59, .second = 59 };
    }

    /// Returns the UTC day of week (`sunday`..`saturday`).
    pub fn weekday(self: DateTime) Weekday {
        const days = @divFloor(self.toTimestamp(), seconds_per_day);
        // 1970-01-01 was a Thursday (4).
        const idx: u3 = @intCast(@mod(days + 4, 7));
        return @fromBackingInt(idx);
    }

    /// Custom JSON parser accepting an ISO-8601 string or Unix integer timestamp.
    pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !DateTime {
        const val = try std.json.Value.jsonParse(allocator, source, options);
        return switch (val) {
            .string => |s| DateTime.parseIso8601(s) catch return error.UnexpectedToken,
            .integer => |n| DateTime.fromTimestamp(n),
            else => error.UnexpectedToken,
        };
    }

    /// Custom JSON serializer emitting `"YYYY-MM-DDTHH:MM:SSZ"`.
    pub fn jsonStringify(self: DateTime, jw: anytype) !void {
        var buf: [20]u8 = undefined;
        try jw.write(self.formatIso8601Buf(&buf));
    }
};

/// Formats a human-readable relative time string like Laravel Carbon's `diffForHumans`
/// (e.g. `"just now"`, `"5 minutes ago"`, `"2 hours ago"`, `"in 3 days"`).
pub fn diffForHumans(allocator: std.mem.Allocator, target_ts: i64, now_ts: i64) std.mem.Allocator.Error![]u8 {
    const diff = now_ts - target_ts;
    const is_past = diff >= 0;
    const abs_sec: u64 = @intCast(if (diff >= 0) diff else -diff);

    if (abs_sec < 10) return allocator.dupe(u8, "just now");

    const Unit = struct { count: u64, singular: []const u8, plural: []const u8 };
    const u: Unit = if (abs_sec < 60)
        .{ .count = abs_sec, .singular = "second", .plural = "seconds" }
    else if (abs_sec < 3600)
        .{ .count = abs_sec / 60, .singular = "minute", .plural = "minutes" }
    else if (abs_sec < 86400)
        .{ .count = abs_sec / 3600, .singular = "hour", .plural = "hours" }
    else if (abs_sec < 86400 * 30)
        .{ .count = abs_sec / 86400, .singular = "day", .plural = "days" }
    else if (abs_sec < 86400 * 365)
        .{ .count = abs_sec / (86400 * 30), .singular = "month", .plural = "months" }
    else
        .{ .count = abs_sec / (86400 * 365), .singular = "year", .plural = "years" };

    const label = if (u.count == 1) u.singular else u.plural;
    if (is_past) {
        return std.fmt.allocPrint(allocator, "{d} {s} ago", .{ u.count, label });
    }
    return std.fmt.allocPrint(allocator, "in {d} {s}", .{ u.count, label });
}

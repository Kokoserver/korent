//! Pure-Zig Zstandard (RFC 8878) compressor for HTTP `Content-Encoding: zstd`.
//!
//! Uses a fast 4-byte hash-table LZ77 match finder with RFC 8878 predefined FSE
//! sequence tables (`Predefined_Mode`) and raw literal blocks, falling back to
//! uncompressed raw blocks when a block does not shrink. Zero external C
//! dependencies; verified round-trip against Zig's `std.compress.zstd.Decompress`.

const std = @import("std");
const CompressionLevel = @import("config.zig").CompressionLevel;

const zstd_magic: u32 = 0xFD2FB528;
const max_block_size: usize = 128 * 1024;
const min_match: usize = 4;

// RFC 8878 Section 3.1.1.3.2.2 predefined distribution tables.
const ll_default_norm = [_]i16{
    4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1,
    -1, -1, -1, -1,
};
const ll_accuracy_log: u5 = 6;

const ml_default_norm = [_]i16{
    1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1,
    -1, -1, -1, -1, -1,
};
const ml_accuracy_log: u5 = 6;

const of_default_norm = [_]i16{
    1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1,
};
const of_accuracy_log: u5 = 5;

const FseEncodeEntry = struct {
    delta_nb_bits: u32,
    delta_find_state: i32,
};

fn FseCTable(comptime norm: []const i16, comptime accuracy_log: u5) type {
    const table_size: usize = @as(usize, 1) << accuracy_log;
    const max_sym: usize = norm.len;

    return struct {
        state_table: [table_size]u16,
        symbol_tt: [max_sym]FseEncodeEntry,
        first_state: [max_sym]u16,

        const Self = @This();

        fn build() Self {
            @setEvalBranchQuota(50000);
            var self: Self = undefined;
            var cumul: [max_sym + 1]u32 = @splat(0);
            var high_threshold: usize = table_size - 1;

            for (norm, 0..) |n, s| {
                if (n == -1) {
                    cumul[s + 1] = cumul[s] + 1;
                } else {
                    cumul[s + 1] = cumul[s] + @as(u32, @intCast(n));
                }
            }

            // Spread symbols into table_symbol using RFC 8878 step formula.
            var table_symbol: [table_size]u8 = @splat(0);
            for (norm, 0..) |n, s| {
                if (n == -1) {
                    table_symbol[high_threshold] = @intCast(s);
                    high_threshold -%= 1;
                }
            }
            const step: usize = (table_size >> 1) + (table_size >> 3) + 3;
            const mask: usize = table_size - 1;
            var pos: usize = 0;
            for (norm, 0..) |n, s| {
                if (n <= 0) continue;
                var count: i16 = 0;
                while (count < n) : (count += 1) {
                    table_symbol[pos] = @intCast(s);
                    pos = (pos + step) & mask;
                    while (pos > high_threshold) {
                        pos = (pos + step) & mask;
                    }
                }
            }

            // Build state_table (sorted by symbol) and record a valid initial state for each symbol.
            var next_cumul = cumul;
            self.first_state = @splat(0);
            var has_first: [max_sym]bool = @splat(false);
            for (0..table_size) |i| {
                const s = table_symbol[i];
                if (!has_first[s]) {
                    self.first_state[s] = @intCast(i);
                    has_first[s] = true;
                }
                self.state_table[next_cumul[s]] = @intCast(table_size + i);
                next_cumul[s] += 1;
            }

            // Build symbol compression transform table (symbol_tt).
            var total: u32 = 0;
            for (norm, 0..) |n, s| {
                const freq: u32 = if (n == -1) 1 else @intCast(n);
                if (freq == 0) {
                    self.symbol_tt[s] = .{ .delta_nb_bits = 0, .delta_find_state = 0 };
                } else if (freq == 1) {
                    self.symbol_tt[s] = .{
                        .delta_nb_bits = (@as(u32, accuracy_log) << 16) - (@as(u32, 1) << accuracy_log),
                        .delta_find_state = @as(i32, @intCast(total)) - 1,
                    };
                    total += 1;
                } else {
                    const max_bits_out: u32 = @as(u32, accuracy_log) - @as(u32, @intCast(31 - @clz(freq - 1)));
                    const min_state_plus: u32 = freq << @intCast(max_bits_out);
                    self.symbol_tt[s] = .{
                        .delta_nb_bits = (max_bits_out << 16) - min_state_plus,
                        .delta_find_state = @as(i32, @intCast(total)) - @as(i32, @intCast(freq)),
                    };
                    total += freq;
                }
            }

            return self;
        }

        fn initState(self: *const Self, sym: u8) u16 {
            return @intCast(table_size + self.first_state[sym]);
        }

        fn encode(self: *const Self, state: *u16, sym: u8, bw: *BitWriter) !void {
            const tt = self.symbol_tt[sym];
            const nb_bits_out: u5 = @intCast((@as(u32, state.*) + tt.delta_nb_bits) >> 16);
            if (nb_bits_out > 0) {
                const mask: u32 = (@as(u32, 1) << nb_bits_out) - 1;
                try bw.writeBits(@as(u32, state.*) & mask, nb_bits_out);
            }
            const shifted: i32 = @intCast(@as(u32, state.*) >> nb_bits_out);
            const idx: usize = @intCast(shifted + tt.delta_find_state);
            state.* = self.state_table[idx];
        }
    };
}

const ll_table = FseCTable(&ll_default_norm, ll_accuracy_log).build();
const ml_table = FseCTable(&ml_default_norm, ml_accuracy_log).build();
const of_table = FseCTable(&of_default_norm, of_accuracy_log).build();

const BitWriter = struct {
    allocator: std.mem.Allocator,
    bytes: std.ArrayList(u8) = .empty,
    bit_container: u64 = 0,
    bit_pos: u6 = 0,

    fn deinit(self: *BitWriter) void {
        self.bytes.deinit(self.allocator);
    }

    fn writeBits(self: *BitWriter, value: u64, num_bits: u6) !void {
        if (num_bits == 0) return;
        const mask: u64 = if (num_bits == 64) std.math.maxInt(u64) else (@as(u64, 1) << num_bits) - 1;
        self.bit_container |= (value & mask) << self.bit_pos;
        self.bit_pos += num_bits;
        while (self.bit_pos >= 8) {
            try self.bytes.append(self.allocator, @truncate(self.bit_container));
            self.bit_container >>= 8;
            self.bit_pos -= 8;
        }
    }

    fn finish(self: *BitWriter) !void {
        // RFC 8878 sentinel 1-bit followed by zero padding to byte boundary.
        try self.writeBits(1, 1);
        if (self.bit_pos > 0) {
            try self.bytes.append(self.allocator, @truncate(self.bit_container));
            self.bit_container = 0;
            self.bit_pos = 0;
        }
    }
};

const CodeBits = struct {
    code: u8,
    extra: u32,
    nb_bits: u6,
};

// RFC 8878 Table 3: Literals Length Codes
fn encodeLitLen(len: u32) CodeBits {
    if (len <= 15) return .{ .code = @intCast(len), .extra = 0, .nb_bits = 0 };
    const baselines = [_]u32{
        16,    18,    20,    22,    24,    28,    32,    40,
        48,    64,    128,   256,   512,   1024,  2048,  4096,
        8192,  16384, 32768, 65536,
    };
    const bits = [_]u6{
        1, 1, 1, 1, 2, 2, 3, 3,
        4, 6, 7, 8, 9, 10, 11, 12,
        13, 14, 15, 16,
    };
    var i: usize = baselines.len;
    while (i > 0) {
        i -= 1;
        if (len >= baselines[i]) {
            return .{
                .code = @intCast(16 + i),
                .extra = len - baselines[i],
                .nb_bits = bits[i],
            };
        }
    }
    unreachable;
}

// RFC 8878 Table 4: Match Length Codes (input is actual match_len >= 3)
fn encodeMatchLen(match_len: u32) CodeBits {
    const ml = match_len - 3;
    if (ml <= 31) return .{ .code = @intCast(ml), .extra = 0, .nb_bits = 0 };
    const baselines = [_]u32{
        32,    34,    36,    38,    40,    44,    48,    56,
        64,    80,    96,    128,   256,   512,   1024,  2048,
        4096,  8192,  16384, 32768, 65536,
    };
    const bits = [_]u6{
        1, 1, 1, 1, 2, 2, 3, 3,
        4, 4, 5, 7, 8, 9, 10, 11,
        12, 13, 14, 15, 16,
    };
    var i: usize = baselines.len;
    while (i > 0) {
        i -= 1;
        if (ml >= baselines[i]) {
            return .{
                .code = @intCast(32 + i),
                .extra = ml - baselines[i],
                .nb_bits = bits[i],
            };
        }
    }
    unreachable;
}

// RFC 8878 Offset Codes: offset_value = offset + 3 (no repeat-offset shortcuts needed)
fn encodeOffset(offset_value: u32) CodeBits {
    const log2: u6 = @intCast(31 - @clz(offset_value));
    const base: u32 = @as(u32, 1) << @intCast(log2);
    return .{
        .code = @intCast(log2),
        .extra = offset_value - base,
        .nb_bits = log2,
    };
}

const Sequence = struct {
    lit_len: u32,
    offset_value: u32,
    match_len: u32,
};

inline fn hash4(bytes: []const u8, comptime hash_bits: u5) usize {
    const v = std.mem.readInt(u32, bytes[0..4], .little);
    const shift: u5 = @intCast(32 - @as(u6, hash_bits));
    return @intCast((v *% 2654435761) >> shift);
}

fn findMatches(
    allocator: std.mem.Allocator,
    block: []const u8,
    level: CompressionLevel,
    literals: *std.ArrayList(u8),
    sequences: *std.ArrayList(Sequence),
) !void {
    if (block.len < min_match + 4) {
        try literals.appendSlice(allocator, block);
        return;
    }

    const hash_bits: u5 = 14;
    const hash_size: usize = @as(usize, 1) << hash_bits;
    const table = try allocator.alloc(u32, hash_size);
    defer allocator.free(table);
    @memset(table, std.math.maxInt(u32));

    const max_step_shift: u4 = switch (level) {
        .fastest => 5,
        .default => 6,
        .best => 7,
    };

    var anchor: usize = 0;
    var ip: usize = 0;
    const limit = block.len - min_match;

    while (ip < limit) {
        const h = hash4(block[ip .. ip + 4], hash_bits);
        const cand = table[h];
        table[h] = @intCast(ip);

        if (cand != std.math.maxInt(u32) and ip > cand and (ip - cand) <= max_block_size and
            std.mem.eql(u8, block[cand .. cand + 4], block[ip .. ip + 4]))
        {
            var mlen: usize = 4;
            const max_ml = @min(block.len - ip, 65536 + 3);
            while (mlen < max_ml and block[cand + mlen] == block[ip + mlen]) {
                mlen += 1;
            }

            const lit_len = ip - anchor;
            if (lit_len > 0) {
                try literals.appendSlice(allocator, block[anchor..ip]);
            }
            const offset: u32 = @intCast(ip - cand);
            try sequences.append(allocator, .{
                .lit_len = @intCast(lit_len),
                .offset_value = offset + 3,
                .match_len = @intCast(mlen),
            });

            ip += mlen;
            anchor = ip;
            if (ip < limit) {
                // Index one position near the end of the match for better chaining.
                const prev_h = hash4(block[ip - 2 .. ip + 2], hash_bits);
                table[prev_h] = @intCast(ip - 2);
            }
        } else {
            const step = 1 + ((ip - anchor) >> max_step_shift);
            ip += step;
        }
    }

    if (anchor < block.len) {
        try literals.appendSlice(allocator, block[anchor..]);
    }
}

fn writeBlockHeader(out: *std.ArrayList(u8), allocator: std.mem.Allocator, last: bool, block_type: u2, size: usize) !void {
    const hdr: u24 = @as(u24, @intFromBool(last)) |
        (@as(u24, block_type) << 1) |
        (@as(u24, @intCast(size)) << 3);
    try out.appendSlice(allocator, &.{
        @truncate(hdr),
        @truncate(hdr >> 8),
        @truncate(hdr >> 16),
    });
}

fn encodeCompressedBlock(
    allocator: std.mem.Allocator,
    block: []const u8,
    level: CompressionLevel,
) !?[]u8 {
    var literals: std.ArrayList(u8) = .empty;
    defer literals.deinit(allocator);
    var sequences: std.ArrayList(Sequence) = .empty;
    defer sequences.deinit(allocator);

    try findMatches(allocator, block, level, &literals, &sequences);
    if (sequences.items.len == 0) return null;

    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);

    // 1. Raw_Literals_Block header + literal bytes
    const lit_len = literals.items.len;
    if (lit_len < 32) {
        try buf.append(allocator, @intCast((lit_len << 3)));
    } else if (lit_len < 4096) {
        const v: u16 = @intCast((lit_len << 4) | 0b0100);
        try buf.appendSlice(allocator, &.{ @truncate(v), @truncate(v >> 8) });
    } else {
        const v: u24 = @intCast((lit_len << 4) | 0b1100);
        try buf.appendSlice(allocator, &.{ @truncate(v), @truncate(v >> 8), @truncate(v >> 16) });
    }
    try buf.appendSlice(allocator, literals.items);

    // 2. Sequences section header
    const n_seq = sequences.items.len;
    if (n_seq < 128) {
        try buf.append(allocator, @intCast(n_seq));
    } else if (n_seq < 0x7F00) {
        try buf.append(allocator, @intCast((n_seq >> 8) + 0x80));
        try buf.append(allocator, @intCast(n_seq & 0xFF));
    } else {
        const rem: u16 = @intCast(n_seq - 0x7F00);
        try buf.appendSlice(allocator, &.{ 0xFF, @truncate(rem), @truncate(rem >> 8) });
    }

    // Compression mode byte: 0x00 = Predefined_Mode for LL, OF, ML.
    try buf.append(allocator, 0x00);

    // 3. Sequences backward bitstream
    var bw = BitWriter{ .allocator = allocator };
    defer bw.deinit();

    const last_seq = sequences.items[n_seq - 1];
    const last_ll = encodeLitLen(last_seq.lit_len);
    const last_ml = encodeMatchLen(last_seq.match_len);
    const last_of = encodeOffset(last_seq.offset_value);

    var ll_state = ll_table.initState(last_ll.code);
    var ml_state = ml_table.initState(last_ml.code);
    var of_state = of_table.initState(last_of.code);

    // Extra bits for the last sequence (written in reverse of decoder read order: LL, ML, OF)
    try bw.writeBits(last_ll.extra, last_ll.nb_bits);
    try bw.writeBits(last_ml.extra, last_ml.nb_bits);
    try bw.writeBits(last_of.extra, last_of.nb_bits);

    var idx: usize = n_seq - 1;
    while (idx > 0) {
        idx -= 1;
        const seq = sequences.items[idx];
        const ll = encodeLitLen(seq.lit_len);
        const ml = encodeMatchLen(seq.match_len);
        const of = encodeOffset(seq.offset_value);

        // State update bits (reverse of decoder read order LL -> ML -> OF => write OF, ML, LL)
        try of_table.encode(&of_state, of.code, &bw);
        try ml_table.encode(&ml_state, ml.code, &bw);
        try ll_table.encode(&ll_state, ll.code, &bw);

        // Extra bits (reverse of decoder read order OF -> ML -> LL => write LL, ML, OF)
        try bw.writeBits(ll.extra, ll.nb_bits);
        try bw.writeBits(ml.extra, ml.nb_bits);
        try bw.writeBits(of.extra, of.nb_bits);
    }

    // Initial states for decoder (reverse of decoder read order LL -> OF -> ML => write ML, OF, LL)
    try bw.writeBits(ml_state - (@as(u16, 1) << ml_accuracy_log), ml_accuracy_log);
    try bw.writeBits(of_state - (@as(u16, 1) << of_accuracy_log), of_accuracy_log);
    try bw.writeBits(ll_state - (@as(u16, 1) << ll_accuracy_log), ll_accuracy_log);
    try bw.finish();

    try buf.appendSlice(allocator, bw.bytes.items);

    if (buf.items.len >= block.len) {
        buf.deinit(allocator);
        return null;
    }
    return try buf.toOwnedSlice(allocator);
}

/// Compresses `input` into a standard RFC 8878 Zstandard frame owned by `allocator`.
pub fn compress(
    allocator: std.mem.Allocator,
    input: []const u8,
    level: CompressionLevel,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, @max(input.len / 2, 64));

    // Frame magic
    var magic_bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &magic_bytes, zstd_magic, .little);
    try out.appendSlice(allocator, &magic_bytes);

    // Frame header descriptor (Single_Segment_Flag = 1) + Frame_Content_Size
    if (input.len < 256) {
        try out.append(allocator, 0x20);
        try out.append(allocator, @intCast(input.len));
    } else if (input.len <= 65535 + 256) {
        try out.append(allocator, 0x60);
        var fcs: [2]u8 = undefined;
        std.mem.writeInt(u16, &fcs, @intCast(input.len - 256), .little);
        try out.appendSlice(allocator, &fcs);
    } else {
        try out.append(allocator, 0xA0);
        var fcs: [4]u8 = undefined;
        std.mem.writeInt(u32, &fcs, @intCast(input.len), .little);
        try out.appendSlice(allocator, &fcs);
    }

    if (input.len == 0) {
        try writeBlockHeader(&out, allocator, true, 0, 0);
        return out.toOwnedSlice(allocator);
    }

    var offset: usize = 0;
    while (offset < input.len) {
        const end = @min(offset + max_block_size, input.len);
        const block = input[offset..end];
        const is_last = end == input.len;

        if (try encodeCompressedBlock(allocator, block, level)) |comp_block| {
            defer allocator.free(comp_block);
            try writeBlockHeader(&out, allocator, is_last, 2, comp_block.len);
            try out.appendSlice(allocator, comp_block);
        } else {
            try writeBlockHeader(&out, allocator, is_last, 0, block.len);
            try out.appendSlice(allocator, block);
        }
        offset = end;
    }

    return out.toOwnedSlice(allocator);
}

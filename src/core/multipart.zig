//! Zero-dependency RFC 7578 `multipart/form-data` parser for browser `FormData` file uploads.
//!
//! Zig 0.17.0 learning references:
//! - Slices & zero-copy parsing: https://ziglang.org/documentation/0.17.0/#Slices
//! - Error handling & `errdefer`: https://ziglang.org/documentation/0.17.0/#errdefer
//!
//! Assumptions & invariants:
//! - Returned `Field.name`, `Field.value`, and `MultipartFile` slices borrow directly from
//!   `content_type` and `body` (zero copy), so callers must keep `body` alive (e.g. `req.body()`).
//! - RFC 2046 limits multipart boundaries to 70 bytes; boundaries up to 128 bytes use a stack
//!   delimiter buffer with heap fallback for non-standard larger boundaries.

const std = @import("std");

pub const Field = struct {
    name: []const u8,
    value: []const u8,
};

pub const ParseOptions = struct {
    /// Maximum bytes allowed per uploaded file (default 10 MB).
    max_file_bytes: usize = 10 * 1024 * 1024,
    /// Allowed MIME types (case-insensitive; supports exact matches like `"image/png"`,
    /// wildcard prefixes like `"image/*"`, or `"*/*"`). Empty allows any MIME type.
    allowed_types: []const []const u8 = &.{},
    /// Allowed filename extensions (case-insensitive; accepts `".png"` or `"png"`).
    /// Empty allows any extension.
    allowed_extensions: []const []const u8 = &.{},
};

pub const MultipartFile = struct {
    name: []const u8,
    filename: []const u8,
    content_type: []const u8,
    data: []const u8,

    /// Returns `true` when `self.content_type` matches `allowed_types` (or `allowed_types` is empty).
    pub fn matchesTypes(self: MultipartFile, allowed_types: []const []const u8) bool {
        return isAllowedType(self.content_type, allowed_types);
    }

    /// Returns `true` when `self.filename`'s extension matches `allowed_extensions` (or `allowed_extensions` is empty).
    pub fn matchesExtensions(self: MultipartFile, allowed_extensions: []const []const u8) bool {
        return isAllowedExtension(self.filename, allowed_extensions);
    }

    /// Validates `self` against `opts.max_file_bytes`, `opts.allowed_types`, and `opts.allowed_extensions`.
    pub fn validate(self: MultipartFile, opts: ParseOptions) ParseError!void {
        if (self.data.len > opts.max_file_bytes) return error.FileTooLarge;
        if (!self.matchesTypes(opts.allowed_types)) return error.UnsupportedFileType;
        if (!self.matchesExtensions(opts.allowed_extensions)) return error.UnsupportedFileType;
    }
};

pub const MultipartForm = struct {
    fields: []const Field,
    files: []const MultipartFile,

    /// Returns the first text field matching `name`.
    pub fn field(self: MultipartForm, name: []const u8) ?[]const u8 {
        for (self.fields) |f| {
            if (std.mem.eql(u8, f.name, name)) return f.value;
        }
        return null;
    }

    /// Returns the first uploaded file matching form field `name`.
    pub fn file(self: MultipartForm, name: []const u8) ?MultipartFile {
        for (self.files) |f| {
            if (std.mem.eql(u8, f.name, name)) return f;
        }
        return null;
    }

    /// Returns the first uploaded file matching `name` after validating size, MIME type, and extension.
    pub fn fileChecked(self: MultipartForm, name: []const u8, opts: ParseOptions) ParseError!?MultipartFile {
        const found = self.file(name) orelse return null;
        try found.validate(opts);
        return found;
    }
};

pub const ParseError = error{
    InvalidContentType,
    MissingBoundary,
    MalformedMultipart,
    FileTooLarge,
    UnsupportedFileType,
    OutOfMemory,
};

/// Returns `true` if `content_type` matches any entry in `allowed_types` (or if `allowed_types` is empty).
/// Strips optional MIME parameters (e.g. `; charset=utf-8`) and supports wildcards like `"image/*"` or `"*/*"`.
pub fn isAllowedType(content_type: []const u8, allowed_types: []const []const u8) bool {
    if (allowed_types.len == 0) return true;
    const raw_media = if (std.mem.indexOfScalar(u8, content_type, ';')) |idx|
        content_type[0..idx]
    else
        content_type;
    const media = std.mem.trim(u8, raw_media, " \t");
    if (media.len == 0) return false;

    for (allowed_types) |raw_allowed| {
        const allowed = std.mem.trim(u8, raw_allowed, " \t");
        if (allowed.len == 0) continue;
        if (std.mem.eql(u8, allowed, "*/*") or std.mem.eql(u8, allowed, "*")) return true;
        if (std.mem.endsWith(u8, allowed, "/*")) {
            const prefix = allowed[0 .. allowed.len - 1]; // includes trailing '/'
            if (std.ascii.startsWithIgnoreCase(media, prefix)) return true;
        } else if (std.ascii.eqlIgnoreCase(media, allowed)) {
            return true;
        }
    }
    return false;
}

/// Returns `true` if `filename` has an extension matching any entry in `allowed_extensions`
/// (case-insensitive; entries may be written with or without a leading `.`, e.g. `".png"` or `"png"`).
pub fn isAllowedExtension(filename: []const u8, allowed_extensions: []const []const u8) bool {
    if (allowed_extensions.len == 0) return true;
    // Strip any path prefix before checking the extension.
    const slash = std.mem.lastIndexOfAny(u8, filename, "/\\");
    const base = if (slash) |idx| filename[idx + 1 ..] else filename;
    const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse return false;
    const ext = base[dot + 1 ..];
    if (ext.len == 0) return false;

    for (allowed_extensions) |raw_allowed| {
        const trimmed = std.mem.trim(u8, raw_allowed, " \t");
        const clean = std.mem.trimStart(u8, trimmed, ".");
        if (clean.len > 0 and std.ascii.eqlIgnoreCase(ext, clean)) return true;
    }
    return false;
}

/// Extracts the `boundary=...` parameter from a `Content-Type: multipart/form-data; boundary=...` header.
pub fn extractBoundary(content_type: []const u8) ParseError![]const u8 {
    if (!std.ascii.startsWithIgnoreCase(content_type, "multipart/form-data")) {
        return error.InvalidContentType;
    }
    var it = std.mem.splitScalar(u8, content_type, ';');
    _ = it.next();
    while (it.next()) |raw_part| {
        const part = std.mem.trim(u8, raw_part, " \t");
        if (std.ascii.startsWithIgnoreCase(part, "boundary=")) {
            var b = part["boundary=".len..];
            if (b.len >= 2 and b[0] == '"' and b[b.len - 1] == '"') {
                b = b[1 .. b.len - 1];
            }
            if (b.len == 0 or b.len > 128) return error.MissingBoundary;
            return b;
        }
    }
    return error.MissingBoundary;
}

/// Parses a `multipart/form-data` request body into text fields and uploaded files.
/// Slices in the returned `MultipartForm` reference `body` directly (zero copy).
pub fn parse(
    allocator: std.mem.Allocator,
    content_type: []const u8,
    body: []const u8,
    max_file_bytes: usize,
) ParseError!MultipartForm {
    return parseWithOptions(allocator, content_type, body, .{ .max_file_bytes = max_file_bytes });
}

/// Parses a `multipart/form-data` request body with size, MIME type, and file extension restrictions.
/// Slices in the returned `MultipartForm` reference `body` directly (zero copy).
pub fn parseWithOptions(
    allocator: std.mem.Allocator,
    content_type: []const u8,
    body: []const u8,
    opts: ParseOptions,
) ParseError!MultipartForm {
    const boundary = try extractBoundary(content_type);
    var stack_delim: [130]u8 = undefined;
    const heap_delim = if (boundary.len + 2 > stack_delim.len)
        try std.fmt.allocPrint(allocator, "--{s}", .{boundary})
    else
        null;
    defer if (heap_delim) |d| allocator.free(d);
    const delim: []const u8 = if (heap_delim) |d| d else blk: {
        stack_delim[0] = '-';
        stack_delim[1] = '-';
        @memcpy(stack_delim[2 .. 2 + boundary.len], boundary);
        break :blk stack_delim[0 .. 2 + boundary.len];
    };

    var fields_list: std.ArrayList(Field) = .empty;
    errdefer fields_list.deinit(allocator);
    var files_list: std.ArrayList(MultipartFile) = .empty;
    errdefer files_list.deinit(allocator);

    var pos: usize = std.mem.indexOf(u8, body, delim) orelse return error.MalformedMultipart;
    pos += delim.len;

    while (pos < body.len) {
        // Closing boundary `--<boundary>--`
        if (pos + 2 <= body.len and std.mem.eql(u8, body[pos .. pos + 2], "--")) break;

        // Expect CRLF (or LF) after boundary
        if (pos + 2 <= body.len and std.mem.eql(u8, body[pos .. pos + 2], "\r\n")) {
            pos += 2;
        } else if (body[pos] == '\n') {
            pos += 1;
        } else {
            return error.MalformedMultipart;
        }

        // Find end of part headers (`\r\n\r\n` or `\n\n`)
        const hdr_end_rel = std.mem.indexOf(u8, body[pos..], "\r\n\r\n");
        const sep_len: usize = if (hdr_end_rel != null) 4 else 2;
        const hdr_end = pos + (hdr_end_rel orelse (std.mem.indexOf(u8, body[pos..], "\n\n") orelse return error.MalformedMultipart));

        const headers_block = body[pos..hdr_end];
        const data_start = hdr_end + sep_len;

        // Find next boundary
        const next_delim_rel = std.mem.indexOf(u8, body[data_start..], delim) orelse return error.MalformedMultipart;
        var data_end = data_start + next_delim_rel;
        // Strip the single trailing CRLF/LF before the boundary delimiter
        if (data_end >= data_start + 2 and std.mem.eql(u8, body[data_end - 2 .. data_end], "\r\n")) {
            data_end -= 2;
        } else if (data_end >= data_start + 1 and body[data_end - 1] == '\n') {
            data_end -= 1;
        }

        const part_data = body[data_start..data_end];
        var part_name: ?[]const u8 = null;
        var part_filename: ?[]const u8 = null;
        var part_ct: []const u8 = "application/octet-stream";

        var hdr_lines = std.mem.splitScalar(u8, headers_block, '\n');
        while (hdr_lines.next()) |raw_line| {
            const line = std.mem.trimEnd(u8, raw_line, "\r");
            if (std.ascii.startsWithIgnoreCase(line, "content-disposition:")) {
                const val = std.mem.trim(u8, line["content-disposition:".len..], " \t");
                part_name = extractDispositionParam(val, "name");
                part_filename = extractDispositionParam(val, "filename");
            } else if (std.ascii.startsWithIgnoreCase(line, "content-type:")) {
                part_ct = std.mem.trim(u8, line["content-type:".len..], " \t");
            }
        }

        if (part_name) |name| {
            if (part_filename) |fname| {
                const uploaded = MultipartFile{
                    .name = name,
                    .filename = fname,
                    .content_type = part_ct,
                    .data = part_data,
                };
                try uploaded.validate(opts);
                try files_list.append(allocator, uploaded);
            } else {
                try fields_list.append(allocator, .{
                    .name = name,
                    .value = part_data,
                });
            }
        }

        pos = data_start + next_delim_rel + delim.len;
    }

    return .{
        .fields = try fields_list.toOwnedSlice(allocator),
        .files = try files_list.toOwnedSlice(allocator),
    };
}

fn extractDispositionParam(header_val: []const u8, param_name: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, header_val, ';');
    _ = it.next();
    while (it.next()) |raw_part| {
        const part = std.mem.trim(u8, raw_part, " \t");
        if (part.len > param_name.len + 1 and
            std.ascii.eqlIgnoreCase(part[0..param_name.len], param_name) and
            part[param_name.len] == '=')
        {
            var v = part[param_name.len + 1 ..];
            if (v.len >= 2 and v[0] == '"' and v[v.len - 1] == '"') {
                v = v[1 .. v.len - 1];
            }
            return v;
        }
    }
    return null;
}

// ============================================================================
// Streaming Multipart Upload to Disk (`streamToDir`)
// ============================================================================

/// Metadata for a file streamed directly to disk by `streamToDir`.
pub const SavedFile = struct {
    name: []u8,
    filename: []u8,
    saved_path: []u8,
    content_type: []u8,
    size: usize,
};

/// Owned text field parsed during `streamToDir`.
pub const OwnedField = struct {
    name: []u8,
    value: []u8,
};

/// Options controlling streaming multipart uploads to disk.
pub const StreamSaveOptions = struct {
    max_file_bytes: usize = 50 * 1024 * 1024,
    max_total_bytes: usize = 100 * 1024 * 1024,
    max_field_bytes: usize = 1 * 1024 * 1024,
    allowed_types: []const []const u8 = &.{},
    allowed_extensions: []const []const u8 = &.{},
};

/// Result returned by `streamToDir`. Call `deinit(allocator)` when done.
pub const StreamResult = struct {
    fields: []OwnedField,
    files: []SavedFile,

    pub fn field(self: StreamResult, name: []const u8) ?[]const u8 {
        for (self.fields) |f| {
            if (std.mem.eql(u8, f.name, name)) return f.value;
        }
        return null;
    }

    pub fn file(self: StreamResult, name: []const u8) ?SavedFile {
        for (self.files) |f| {
            if (std.mem.eql(u8, f.name, name)) return f;
        }
        return null;
    }

    pub fn deinit(self: StreamResult, allocator: std.mem.Allocator) void {
        for (self.fields) |f| {
            allocator.free(f.name);
            allocator.free(f.value);
        }
        allocator.free(self.fields);
        for (self.files) |f| {
            allocator.free(f.name);
            allocator.free(f.filename);
            allocator.free(f.saved_path);
            allocator.free(f.content_type);
        }
        allocator.free(self.files);
    }
};

fn sanitizeFilename(allocator: std.mem.Allocator, raw: []const u8) ![]u8 {
    const base = std.fs.path.basename(raw);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (base) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '.' or c == '-' or c == '_') {
            try out.append(allocator, c);
        } else {
            try out.append(allocator, '_');
        }
    }
    if (out.items.len == 0 or std.mem.eql(u8, out.items, ".") or std.mem.eql(u8, out.items, "..")) {
        out.clearRetainingCapacity();
        try out.appendSlice(allocator, "upload.bin");
    }
    return out.toOwnedSlice(allocator);
}

/// Streams a `multipart/form-data` payload from `reader` directly to files in `dest_dir`
/// in fixed chunks without buffering full uploaded files in memory.
pub fn streamToDir(
    io: std.Io,
    allocator: std.mem.Allocator,
    content_type_header: []const u8,
    reader: *std.Io.Reader,
    dest_dir: []const u8,
    opts: StreamSaveOptions,
) !StreamResult {
    const boundary = try extractBoundary(content_type_header);
    if (boundary.len == 0 or boundary.len > 128) return error.MissingBoundary;

    try std.Io.Dir.cwd().createDirPath(io, dest_dir);

    var delim_buf: [134]u8 = undefined;
    const delim = std.fmt.bufPrint(&delim_buf, "--{s}", .{boundary}) catch return error.MissingBoundary;

    var fields_list: std.ArrayList(OwnedField) = .empty;
    errdefer {
        for (fields_list.items) |f| {
            allocator.free(f.name);
            allocator.free(f.value);
        }
        fields_list.deinit(allocator);
    }
    var files_list: std.ArrayList(SavedFile) = .empty;
    errdefer {
        for (files_list.items) |f| {
            std.Io.Dir.cwd().deleteFile(io, f.saved_path) catch {};
            allocator.free(f.name);
            allocator.free(f.filename);
            allocator.free(f.saved_path);
            allocator.free(f.content_type);
        }
        files_list.deinit(allocator);
    }

    // Incremental sliding buffer (holds at most ~64 KiB + boundary tail while streaming file parts to disk).
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(allocator);
    var total_read: usize = 0;
    var eof = false;

    const fillBuf = struct {
        fn fill(
            r: *std.Io.Reader,
            alloc: std.mem.Allocator,
            b: *std.ArrayList(u8),
            total: *usize,
            max_total: usize,
            at_eof: *bool,
        ) !void {
            if (at_eof.*) return;
            var tmp: [16 * 1024]u8 = undefined;
            const n = r.readSliceShort(&tmp) catch |err| switch (err) {
                error.ReadFailed => return err,
            };
            if (n == 0) {
                at_eof.* = true;
                return;
            }
            total.* += n;
            if (total.* > max_total) return error.BodyTooLarge;
            try b.appendSlice(alloc, tmp[0..n]);
        }
    }.fill;

    // Seek first boundary
    while (std.mem.indexOf(u8, buf.items, delim) == null) {
        if (eof) return error.MalformedMultipart;
        try fillBuf(reader, allocator, &buf, &total_read, opts.max_total_bytes, &eof);
    }
    const first_pos = std.mem.indexOf(u8, buf.items, delim).? + delim.len;
    std.mem.copyForwards(u8, buf.items[0 .. buf.items.len - first_pos], buf.items[first_pos..]);
    buf.items.len -= first_pos;

    var part_counter: usize = 0;
    while (true) {
        while (buf.items.len < 2 and !eof) {
            try fillBuf(reader, allocator, &buf, &total_read, opts.max_total_bytes, &eof);
        }
        if (buf.items.len >= 2 and std.mem.eql(u8, buf.items[0..2], "--")) break;

        // Consume CRLF or LF after boundary
        const skip_nl: usize = if (buf.items.len >= 2 and buf.items[0] == '\r' and buf.items[1] == '\n')
            2
        else if (buf.items.len >= 1 and buf.items[0] == '\n')
            1
        else
            0;
        if (skip_nl > 0) {
            std.mem.copyForwards(u8, buf.items[0 .. buf.items.len - skip_nl], buf.items[skip_nl..]);
            buf.items.len -= skip_nl;
        }

        // Read until end of part headers (\r\n\r\n or \n\n)
        var hdr_end_idx: ?usize = null;
        var sep_len: usize = 4;
        while (hdr_end_idx == null) {
            if (std.mem.indexOf(u8, buf.items, "\r\n\r\n")) |idx| {
                hdr_end_idx = idx;
                sep_len = 4;
            } else if (std.mem.indexOf(u8, buf.items, "\n\n")) |idx| {
                hdr_end_idx = idx;
                sep_len = 2;
            } else {
                if (eof) return error.MalformedMultipart;
                try fillBuf(reader, allocator, &buf, &total_read, opts.max_total_bytes, &eof);
            }
        }

        const headers_slice = buf.items[0..hdr_end_idx.?];
        var part_name: ?[]u8 = null;
        errdefer if (part_name) |n| allocator.free(n);
        var part_filename: ?[]u8 = null;
        errdefer if (part_filename) |fnm| allocator.free(fnm);
        var part_ct: []u8 = try allocator.dupe(u8, "application/octet-stream");
        errdefer allocator.free(part_ct);

        var hlines = std.mem.splitScalar(u8, headers_slice, '\n');
        while (hlines.next()) |raw_line| {
            const line = std.mem.trimEnd(u8, raw_line, "\r");
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            const hname = std.mem.trim(u8, line[0..colon], " \t");
            const hval = std.mem.trim(u8, line[colon + 1 ..], " \t");
            if (std.ascii.eqlIgnoreCase(hname, "content-disposition")) {
                if (extractDispositionParam(hval, "name")) |n| {
                    if (part_name) |old| allocator.free(old);
                    part_name = try allocator.dupe(u8, n);
                }
                if (extractDispositionParam(hval, "filename")) |fnm| {
                    if (part_filename) |old| allocator.free(old);
                    part_filename = try allocator.dupe(u8, fnm);
                }
            } else if (std.ascii.eqlIgnoreCase(hname, "content-type")) {
                allocator.free(part_ct);
                part_ct = try allocator.dupe(u8, hval);
            }
        }

        const body_start = hdr_end_idx.? + sep_len;
        std.mem.copyForwards(u8, buf.items[0 .. buf.items.len - body_start], buf.items[body_start..]);
        buf.items.len -= body_start;

        const keep_tail = delim.len + 2; // preserve "\r\n--boundary" split across reads

        if (part_filename) |raw_fname| {
            // Validate MIME type & extension upfront before writing to disk
            const dummy_check = MultipartFile{
                .name = part_name orelse "file",
                .filename = raw_fname,
                .content_type = part_ct,
                .data = &.{},
            };
            try dummy_check.validate(.{
                .max_file_bytes = opts.max_file_bytes,
                .allowed_types = opts.allowed_types,
                .allowed_extensions = opts.allowed_extensions,
            });

            const safe_name = try sanitizeFilename(allocator, raw_fname);
            defer allocator.free(safe_name);
            part_counter += 1;
            const unique_name = try std.fmt.allocPrint(allocator, "{d}_{s}", .{ part_counter, safe_name });
            defer allocator.free(unique_name);
            const saved_path = try std.fs.path.join(allocator, &.{ dest_dir, unique_name });
            errdefer {
                std.Io.Dir.cwd().deleteFile(io, saved_path) catch {};
                allocator.free(saved_path);
            }

            var out_file = try std.Io.Dir.cwd().createFile(io, saved_path, .{ .truncate = true });
            var file_closed = false;
            errdefer if (!file_closed) out_file.close(io);

            var written_bytes: usize = 0;
            while (true) {
                if (std.mem.indexOf(u8, buf.items, delim)) |dpos| {
                    var data_end = dpos;
                    if (data_end >= 2 and buf.items[data_end - 2] == '\r' and buf.items[data_end - 1] == '\n') {
                        data_end -= 2;
                    } else if (data_end >= 1 and buf.items[data_end - 1] == '\n') {
                        data_end -= 1;
                    }
                    written_bytes += data_end;
                    if (written_bytes > opts.max_file_bytes) return error.FileTooLarge;
                    if (data_end > 0) try out_file.writeStreamingAll(io, buf.items[0..data_end]);

                    const after_delim = dpos + delim.len;
                    std.mem.copyForwards(u8, buf.items[0 .. buf.items.len - after_delim], buf.items[after_delim..]);
                    buf.items.len -= after_delim;
                    break;
                }
                if (buf.items.len > keep_tail) {
                    const flush_len = buf.items.len - keep_tail;
                    written_bytes += flush_len;
                    if (written_bytes > opts.max_file_bytes) return error.FileTooLarge;
                    try out_file.writeStreamingAll(io, buf.items[0..flush_len]);
                    std.mem.copyForwards(u8, buf.items[0..keep_tail], buf.items[flush_len..]);
                    buf.items.len = keep_tail;
                }
                if (eof) return error.MalformedMultipart;
                try fillBuf(reader, allocator, &buf, &total_read, opts.max_total_bytes, &eof);
            }
            out_file.close(io);
            file_closed = true;

            try files_list.append(allocator, .{
                .name = part_name orelse try allocator.dupe(u8, "file"),
                .filename = raw_fname,
                .saved_path = saved_path,
                .content_type = part_ct,
                .size = written_bytes,
            });
            part_name = null;
            part_filename = null;
            part_ct = &.{};
        } else {
            allocator.free(part_ct);
            part_ct = &.{};
            var field_val: std.ArrayList(u8) = .empty;
            errdefer field_val.deinit(allocator);

            while (true) {
                if (std.mem.indexOf(u8, buf.items, delim)) |dpos| {
                    var data_end = dpos;
                    if (data_end >= 2 and buf.items[data_end - 2] == '\r' and buf.items[data_end - 1] == '\n') {
                        data_end -= 2;
                    } else if (data_end >= 1 and buf.items[data_end - 1] == '\n') {
                        data_end -= 1;
                    }
                    if (field_val.items.len + data_end > opts.max_field_bytes) return error.BodyTooLarge;
                    if (data_end > 0) try field_val.appendSlice(allocator, buf.items[0..data_end]);

                    const after_delim = dpos + delim.len;
                    std.mem.copyForwards(u8, buf.items[0 .. buf.items.len - after_delim], buf.items[after_delim..]);
                    buf.items.len -= after_delim;
                    break;
                }
                if (buf.items.len > keep_tail) {
                    const flush_len = buf.items.len - keep_tail;
                    if (field_val.items.len + flush_len > opts.max_field_bytes) return error.BodyTooLarge;
                    try field_val.appendSlice(allocator, buf.items[0..flush_len]);
                    std.mem.copyForwards(u8, buf.items[0..keep_tail], buf.items[flush_len..]);
                    buf.items.len = keep_tail;
                }
                if (eof) return error.MalformedMultipart;
                try fillBuf(reader, allocator, &buf, &total_read, opts.max_total_bytes, &eof);
            }

            if (part_name) |pname| {
                try fields_list.append(allocator, .{
                    .name = pname,
                    .value = try field_val.toOwnedSlice(allocator),
                });
                part_name = null;
            } else {
                field_val.deinit(allocator);
            }
        }
    }

    return .{
        .fields = try fields_list.toOwnedSlice(allocator),
        .files = try files_list.toOwnedSlice(allocator),
    };
}

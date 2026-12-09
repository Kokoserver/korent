//! Zero-dependency RFC 7578 `multipart/form-data` parser for browser `FormData` file uploads.
//!
//! Zig 0.16.0 learning references:
//! - Slices & zero-copy parsing: https://ziglang.org/documentation/0.16.0/#Slices
//! - Error handling & `errdefer`: https://ziglang.org/documentation/0.16.0/#errdefer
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

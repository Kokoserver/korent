//! Zero-dependency RFC 7578 `multipart/form-data` parser for browser `FormData` file uploads.

const std = @import("std");

pub const Field = struct {
    name: []const u8,
    value: []const u8,
};

pub const MultipartFile = struct {
    name: []const u8,
    filename: []const u8,
    content_type: []const u8,
    data: []const u8,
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
};

pub const ParseError = error{
    InvalidContentType,
    MissingBoundary,
    MalformedMultipart,
    FileTooLarge,
    OutOfMemory,
};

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
    const boundary = try extractBoundary(content_type);
    const delim = try std.fmt.allocPrint(allocator, "--{s}", .{boundary});
    defer allocator.free(delim);

    var fields_list: std.ArrayList(Field) = .empty;
    var files_list: std.ArrayList(MultipartFile) = .empty;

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
                if (part_data.len > max_file_bytes) return error.FileTooLarge;
                try files_list.append(allocator, .{
                    .name = name,
                    .filename = fname,
                    .content_type = part_ct,
                    .data = part_data,
                });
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

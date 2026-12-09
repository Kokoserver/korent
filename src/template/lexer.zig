//! Single-pass Kora template markup lexer.
//!
//! Performance & complexity notes:
//! - Tracks `line_start` incrementally while scanning forward, eliminating O(N^2) backward
//!   newline scans on minified single-line templates.
//! - Caches lookahead marker tokens in `pending` so emitting preceding `.text` does not
//!   re-scan the same directive/tag/comment a second time.
//! - Zero heap allocations: all emitted `Token.content` / `Token.name` fields are slices
//!   into `source`.

const std = @import("std");

pub const Error = error{
    UnclosedInterpolation,
    UnclosedComment,
};

pub const Kind = enum {
    text,
    escaped_at,
    escaped_open_brace,
    escaped_close_brace,
    output,
    raw_output,
    directive,
    comment,
    block_close,
    component_open,
    component_close,
    slot_open,
    slot_close,
    named_slot_open,
    named_slot_close,
};

pub const Token = struct {
    kind: Kind,
    start: usize,
    end: usize,
    content: []const u8 = "",
    name: []const u8 = "",
    self_closing: bool = false,
    line_only: bool = false,
};

pub const Lexer = struct {
    source: []const u8,
    pos: usize = 0,
    line_start: usize = 0,
    named_slot_depth: usize = 0,
    pending: ?Token = null,

    pub fn init(source: []const u8) Lexer {
        return .{ .source = source };
    }

    pub fn next(self: *Lexer) Error!?Token {
        if (self.pending) |tok| {
            self.pending = null;
            self.applyTokenState(tok);
            self.advanceTo(tok.end);
            return tok;
        }
        if (self.pos >= self.source.len) return null;

        var i = self.pos;
        var cur_line_start = self.line_start;
        while (i < self.source.len) : (i += 1) {
            if (try self.markerAt(i, cur_line_start)) |token| {
                if (i > self.pos) {
                    const text = Token{
                        .kind = .text,
                        .start = self.pos,
                        .end = i,
                        .content = self.source[self.pos..i],
                    };
                    self.pending = token;
                    self.pos = i;
                    self.line_start = cur_line_start;
                    return text;
                }
                self.applyTokenState(token);
                self.advanceTo(token.end);
                return token;
            }
            if (self.source[i] == '\n') {
                cur_line_start = i + 1;
            }
        }

        const text = Token{
            .kind = .text,
            .start = self.pos,
            .end = self.source.len,
            .content = self.source[self.pos..],
        };
        self.pos = self.source.len;
        self.line_start = cur_line_start;
        return text;
    }

    fn advanceTo(self: *Lexer, end: usize) void {
        if (end > self.pos) {
            if (std.mem.lastIndexOfScalar(u8, self.source[self.pos..end], '\n')) |rel| {
                self.line_start = self.pos + rel + 1;
            }
            self.pos = end;
        }
    }

    fn applyTokenState(self: *Lexer, token: Token) void {
        switch (token.kind) {
            .named_slot_open => self.named_slot_depth += 1,
            .named_slot_close => self.named_slot_depth -= 1,
            else => {},
        }
    }

    fn markerAt(self: *const Lexer, pos: usize, cur_line_start: usize) Error!?Token {
        const source = self.source;
        if (pos >= source.len) return null;

        switch (source[pos]) {
            '{' => {
                if (pos + 1 < source.len and source[pos + 1] == '{') return .{ .kind = .escaped_open_brace, .start = pos, .end = pos + 2 };
                if (pos + 1 < source.len and source[pos + 1] == '!') {
                    const close = findRawClose(source, pos + 2) orelse return error.UnclosedInterpolation;
                    return .{
                        .kind = .raw_output,
                        .start = pos,
                        .end = close + 2,
                        .content = source[pos + 2 .. close],
                    };
                }
                const close = findBraceClose(source, pos + 1) orelse return error.UnclosedInterpolation;
                return .{
                    .kind = .output,
                    .start = pos,
                    .end = close + 1,
                    .content = source[pos + 1 .. close],
                };
            },
            '}' => {
                if (pos + 1 < source.len and source[pos + 1] == '}') return .{ .kind = .escaped_close_brace, .start = pos, .end = pos + 2 };
                const line_end = lineEnd(source, pos + 1);
                const line_only = isWhitespace(source[cur_line_start..pos]) and isWhitespace(source[pos + 1 .. line_end]);
                return .{
                    .kind = .block_close,
                    .start = pos,
                    .end = if (line_only and line_end < source.len) line_end + 1 else pos + 1,
                    .line_only = line_only,
                };
            },
            '@' => {
                if (pos + 1 < source.len and source[pos + 1] == '@') return .{ .kind = .escaped_at, .start = pos, .end = pos + 2 };
                if (pos + 1 < source.len and source[pos + 1] == '*') {
                    const close = std.mem.indexOfPos(u8, source, pos + 2, "*@") orelse return error.UnclosedComment;
                    const line_end = lineEnd(source, close + 2);
                    const line_only = isWhitespace(source[cur_line_start..pos]) and isWhitespace(source[close + 2 .. line_end]);
                    return .{
                        .kind = .comment,
                        .start = pos,
                        .end = if (line_only and line_end < source.len) line_end + 1 else close + 2,
                        .content = source[pos + 2 .. close],
                        .line_only = line_only,
                    };
                }
                if (directiveAt(source, pos, cur_line_start)) |token| return token;
            },
            '<' => {
                if (htmlTagAt(source, pos)) |token| {
                    // A stray `</template>` with no matching `<template slot="...">` is plain text.
                    if (token.kind == .named_slot_close and self.named_slot_depth == 0) return null;
                    return token;
                }
            },
            else => {},
        }
        return null;
    }
};

fn directiveAt(source: []const u8, start: usize, line_start: usize) ?Token {
    const rest = source[start + 1 ..];
    if (start > 0 and isIdentifierChar(source[start - 1])) return null;
    const names = [_][]const u8{ "else", "props", "include", "with", "for", "set", "if", "raw" };
    var directive_name: ?[]const u8 = null;
    for (names) |name| {
        if (!std.mem.startsWith(u8, rest, name)) continue;
        const after = rest[name.len..];
        if (after.len > 0 and isIdentifierChar(after[0])) continue;
        directive_name = name;
        break;
    }
    const name = directive_name orelse return null;
    const content_start = start + 1;
    const keyword_end = content_start + name.len;

    if (isLineDirective(name)) {
        const line_end = std.mem.indexOfScalarPos(u8, source, keyword_end, '\n') orelse source.len;
        const content_end = if (line_end > keyword_end and source[line_end - 1] == '\r') line_end - 1 else line_end;
        const line_only = isWhitespace(source[line_start..start]) and isWhitespace(source[content_end..line_end]);
        return .{
            .kind = .directive,
            .start = start,
            .end = if (line_only and line_end < source.len) line_end + 1 else content_end,
            .content = std.mem.trim(u8, source[content_start..content_end], " \t\r\n"),
            .name = name,
            .line_only = line_only,
        };
    }

    const open = findDirectiveBodyOpen(source, keyword_end, name) orelse return null;
    const line_end = lineEnd(source, open + 1);
    const line_only = isWhitespace(source[line_start..start]) and isWhitespace(source[open + 1 .. line_end]);
    return .{
        .kind = .directive,
        .start = start,
        .end = if (line_only and line_end < source.len) line_end + 1 else open + 1,
        .content = std.mem.trim(u8, source[content_start..open], " \t\r\n"),
        .name = name,
        .line_only = line_only,
    };
}

fn isLineDirective(name: []const u8) bool {
    return std.mem.eql(u8, name, "props") or
        std.mem.eql(u8, name, "set") or
        std.mem.eql(u8, name, "include");
}

fn findDirectiveBodyOpen(source: []const u8, from: usize, name: []const u8) ?usize {
    var i = from;
    var paren_depth: usize = 0;
    var brace_depth: usize = 0;
    var quote: u8 = 0;

    if (std.mem.eql(u8, name, "raw")) {
        while (i < source.len and source[i] != '{' and source[i] != '\n') : (i += 1) {}
        return if (i < source.len and source[i] == '{') i else null;
    }

    while (i < source.len) : (i += 1) {
        const c = source[i];
        if (quote != 0) {
            if (c == '\\' and i + 1 < source.len) {
                i += 1;
                continue;
            }
            if (c == quote) quote = 0;
            continue;
        }
        if (c == '\'' or c == '"') {
            quote = c;
        } else if (c == '(') {
            paren_depth += 1;
        } else if (c == ')' and paren_depth > 0) {
            paren_depth -= 1;
        } else if (c == '{' and paren_depth == 0 and brace_depth == 0) {
            return i;
        } else if (c == '{') {
            brace_depth += 1;
        } else if (c == '}' and brace_depth > 0) {
            brace_depth -= 1;
        }
    }
    return null;
}

fn htmlTagAt(source: []const u8, start: usize) ?Token {
    if (start + 1 >= source.len) return null;
    if (source[start + 1] == '/') {
        const name_start = start + 2;
        const close = findTagEnd(source, name_start) orelse return null;
        const raw_name = source[name_start..close];
        const name = std.mem.trim(u8, raw_name, " \t\r\n");
        if (std.mem.eql(u8, name, "slot")) return .{ .kind = .slot_close, .start = start, .end = close + 1, .name = "slot" };
        if (std.mem.eql(u8, name, "template")) return .{ .kind = .named_slot_close, .start = start, .end = close + 1, .name = "template" };
        if (name.len > 0 and std.ascii.isUpper(name[0]) and isComponentName(name)) {
            return .{ .kind = .component_close, .start = start, .end = close + 1, .name = name };
        }
        return null;
    }

    if (std.mem.startsWith(u8, source[start + 1 ..], "slot") and isTagBoundary(source, start + 5)) {
        const close = findTagEnd(source, start + 5) orelse return null;
        const attrs = std.mem.trimEnd(u8, source[start + 5 .. close], " \t\r\n/");
        const raw = std.mem.trimEnd(u8, source[start + 5 .. close], " \t\r\n");
        return .{
            .kind = .slot_open,
            .start = start,
            .end = close + 1,
            .content = attrs,
            .name = "slot",
            .self_closing = raw.len > 0 and raw[raw.len - 1] == '/',
        };
    }

    if (std.mem.startsWith(u8, source[start + 1 ..], "template") and isTagBoundary(source, start + 9)) {
        const close = findTagEnd(source, start + 9) orelse return null;
        const attrs = source[start + 9 .. close];
        if (hasSlotAttribute(attrs)) {
            return .{ .kind = .named_slot_open, .start = start, .end = close + 1, .content = attrs, .name = "template" };
        }
        return null;
    }

    if (start + 1 >= source.len or !std.ascii.isUpper(source[start + 1])) return null;
    const close = findTagEnd(source, start + 1) orelse return null;
    const content = source[start + 1 .. close];
    var name_end: usize = 0;
    while (name_end < content.len and isTagNameChar(content[name_end])) : (name_end += 1) {}
    if (name_end == 0 or !isComponentName(content[0..name_end])) return null;
    const trimmed = std.mem.trimEnd(u8, content, " \t\r\n");
    return .{
        .kind = .component_open,
        .start = start,
        .end = close + 1,
        .name = content[0..name_end],
        .content = std.mem.trim(u8, content[name_end..], " \t\r\n/"),
        .self_closing = trimmed.len > 0 and trimmed[trimmed.len - 1] == '/',
    };
}

fn findTagEnd(source: []const u8, from: usize) ?usize {
    var quote: u8 = 0;
    var braces: usize = 0;
    var i = from;
    while (i < source.len) : (i += 1) {
        const c = source[i];
        if (quote != 0) {
            if (c == '\\' and i + 1 < source.len) {
                i += 1;
                continue;
            }
            if (c == quote) quote = 0;
            continue;
        }
        if (c == '\'' or c == '"') {
            quote = c;
        } else if (c == '{') {
            braces += 1;
        } else if (c == '}' and braces > 0) {
            braces -= 1;
        } else if (c == '>' and braces == 0) {
            return i;
        }
    }
    return null;
}

fn findBraceClose(source: []const u8, from: usize) ?usize {
    var depth: usize = 0;
    var quote: u8 = 0;
    var i = from;
    while (i < source.len) : (i += 1) {
        const c = source[i];
        if (quote != 0) {
            if (c == '\\' and i + 1 < source.len) {
                i += 1;
                continue;
            }
            if (c == quote) quote = 0;
            continue;
        }
        if (c == '\'' or c == '"') {
            quote = c;
        } else if (c == '{') {
            depth += 1;
        } else if (c == '}') {
            if (depth == 0) return i;
            depth -= 1;
        }
    }
    return null;
}

fn findRawClose(source: []const u8, from: usize) ?usize {
    var quote: u8 = 0;
    var braces: usize = 0;
    var i = from;
    while (i + 1 < source.len) : (i += 1) {
        const c = source[i];
        if (quote != 0) {
            if (c == '\\' and i + 1 < source.len) {
                i += 1;
                continue;
            }
            if (c == quote) quote = 0;
            continue;
        }
        if (c == '\'' or c == '"') {
            quote = c;
        } else if (c == '{') {
            braces += 1;
        } else if (c == '}' and braces > 0) {
            braces -= 1;
        } else if (c == '!' and source[i + 1] == '}' and braces == 0) {
            return i;
        }
    }
    return null;
}

fn isComponentName(name: []const u8) bool {
    if (name.len == 0 or !std.ascii.isUpper(name[0])) return false;
    for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return false;
    }
    return true;
}

fn isTagNameChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '-';
}

fn isTagBoundary(source: []const u8, pos: usize) bool {
    return pos >= source.len or std.ascii.isWhitespace(source[pos]) or source[pos] == '>' or source[pos] == '/';
}

fn hasSlotAttribute(attrs: []const u8) bool {
    var i: usize = 0;
    while (i < attrs.len) {
        if (std.mem.startsWith(u8, attrs[i..], "slot")) {
            const after = i + 4;
            if (after < attrs.len and (attrs[after] == '=' or std.ascii.isWhitespace(attrs[after]))) return true;
        }
        i += 1;
    }
    return false;
}

fn isIdentifierChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn isWhitespace(text: []const u8) bool {
    for (text) |c| {
        if (!std.ascii.isWhitespace(c)) return false;
    }
    return true;
}

fn lineEnd(source: []const u8, pos: usize) usize {
    return std.mem.indexOfScalarPos(u8, source, pos, '\n') orelse source.len;
}

//! Recursive-descent Kora template parser (`lexer.zig` tokens -> `ast.zig` tree).
//!
//! Memory & performance assumptions:
//! - AST node slices live inside `allocator` (either the per-render arena or `Engine.ast_arena`).
//! - The temporary token array is freed at the end of `parse` via `defer tokens.deinit(allocator)`
//!   so precompiled AST caches never retain dead token buffers.
//! - All string slices inside AST nodes point directly into `source` (zero string copies).

const std = @import("std");
const ast = @import("ast.zig");
const lexer_mod = @import("lexer.zig");

pub const Error = lexer_mod.Error || error{
    InvalidTemplateSyntax,
    UnexpectedTemplateToken,
    UnclosedBlock,
    UnclosedComponent,
    OutOfMemory,
};

const Stop = enum {
    eof,
    block_close,
    else_directive,
    component_close,
    slot_close,
    named_slot_close,
};

const ParsedNodes = struct {
    nodes: []const ast.Node,
    stop: Stop,
};

const Parser = struct {
    allocator: std.mem.Allocator,
    source: []const u8,
    tokens: []const lexer_mod.Token,
    index: usize = 0,

    fn parseDocument(self: *Parser) Error!ast.Document {
        var props: []const []const u8 = &.{};
        const original_index = self.index;
        var before_props: std.ArrayList(ast.Node) = .empty;
        defer before_props.deinit(self.allocator);

        while (self.index < self.tokens.len) {
            const token = self.tokens[self.index];
            if (token.kind == .comment) {
                self.index += 1;
                continue;
            }
            if (token.kind == .text and isWhitespace(token.content)) {
                try before_props.append(self.allocator, .{ .text = token.content });
                self.index += 1;
                continue;
            }
            if (token.kind == .directive and std.mem.eql(u8, token.name, "props")) {
                self.trimControlLine(&before_props);
                props = try self.parseProps(token.content);
                self.index += 1;
                break;
            }
            self.index = original_index;
            before_props.clearRetainingCapacity();
            break;
        }

        const parsed = try self.parseNodes(null);
        if (parsed.stop != .eof) return error.UnexpectedTemplateToken;

        if (before_props.items.len == 0) {
            return .{ .props = props, .nodes = parsed.nodes, .source_len = self.source.len };
        }

        var nodes = std.ArrayList(ast.Node).empty;
        try nodes.ensureTotalCapacity(self.allocator, before_props.items.len + parsed.nodes.len);
        nodes.appendSliceAssumeCapacity(before_props.items);
        nodes.appendSliceAssumeCapacity(parsed.nodes);
        return .{ .props = props, .nodes = try nodes.toOwnedSlice(self.allocator), .source_len = self.source.len };
    }

    fn parseNodes(self: *Parser, closing_component: ?[]const u8) Error!ParsedNodes {
        var nodes: std.ArrayList(ast.Node) = .empty;
        while (self.index < self.tokens.len) {
            const token = self.tokens[self.index];

            switch (token.kind) {
                .text => {
                    try nodes.append(self.allocator, .{ .text = token.content });
                    self.index += 1;
                },
                .escaped_at => {
                    try nodes.append(self.allocator, .escaped_at);
                    self.index += 1;
                },
                .escaped_open_brace => {
                    try nodes.append(self.allocator, .escaped_open_brace);
                    self.index += 1;
                },
                .escaped_close_brace => {
                    try nodes.append(self.allocator, .escaped_close_brace);
                    self.index += 1;
                },
                .output => {
                    try nodes.append(self.allocator, .{ .output = .{ .expression = token.content } });
                    self.index += 1;
                },
                .raw_output => {
                    try nodes.append(self.allocator, .{ .raw_output = .{ .expression = token.content } });
                    self.index += 1;
                },
                .comment => {
                    if (token.line_only) self.trimControlLine(&nodes);
                    self.index += 1;
                },
                .block_close => {
                    self.index += 1;
                    if (token.line_only) self.trimControlLine(&nodes);
                    return .{ .nodes = try nodes.toOwnedSlice(self.allocator), .stop = .block_close };
                },
                .directive => {
                    if (std.mem.eql(u8, token.name, "else")) {
                        if (token.line_only) self.trimControlLine(&nodes);
                        return .{ .nodes = try nodes.toOwnedSlice(self.allocator), .stop = .else_directive };
                    }
                    if (token.line_only) self.trimControlLine(&nodes);
                    try nodes.append(self.allocator, try self.parseDirective(token));
                },
                .component_open => try nodes.append(self.allocator, try self.parseComponent(token)),
                .component_close => {
                    if (closing_component) |expected| {
                        if (!std.mem.eql(u8, expected, token.name)) return error.UnexpectedTemplateToken;
                        self.index += 1;
                        return .{ .nodes = try nodes.toOwnedSlice(self.allocator), .stop = .component_close };
                    }
                    return error.UnexpectedTemplateToken;
                },
                .slot_open => try nodes.append(self.allocator, try self.parseSlot(token)),
                .slot_close => {
                    self.index += 1;
                    return .{ .nodes = try nodes.toOwnedSlice(self.allocator), .stop = .slot_close };
                },
                .named_slot_open => try nodes.append(self.allocator, try self.parseNamedSlot(token)),
                .named_slot_close => {
                    self.index += 1;
                    return .{ .nodes = try nodes.toOwnedSlice(self.allocator), .stop = .named_slot_close };
                },
            }
        }
        if (closing_component != null) return error.UnclosedComponent;
        return .{ .nodes = try nodes.toOwnedSlice(self.allocator), .stop = .eof };
    }

    fn parseDirective(self: *Parser, token: lexer_mod.Token) Error!ast.Node {
        if (std.mem.eql(u8, token.name, "if")) return self.parseIf(token);
        if (std.mem.eql(u8, token.name, "for")) return self.parseFor(token);
        if (std.mem.eql(u8, token.name, "with")) return self.parseWith(token);
        if (std.mem.eql(u8, token.name, "set")) {
            self.index += 1;
            return .{ .set = try parseAssignment(token.content["set".len..]) };
        }
        if (std.mem.eql(u8, token.name, "include")) {
            self.index += 1;
            return .{ .include = .{ .path_expression = try unwrapParens(std.mem.trim(u8, token.content["include".len..], " \t\r\n")) } };
        }
        if (std.mem.eql(u8, token.name, "props")) return error.InvalidTemplateSyntax;
        if (std.mem.eql(u8, token.name, "raw")) return self.parseRawBlock(token);
        return error.InvalidTemplateSyntax;
    }

    fn parseIf(self: *Parser, first: lexer_mod.Token) Error!ast.Node {
        var branches: std.ArrayList(ast.IfBranch) = .empty;
        const first_condition = try unwrapParens(std.mem.trim(u8, first.content["if".len..], " \t\r\n"));
        self.index += 1;
        var body = try self.parseNodes(null);
        if (body.stop != .block_close) return error.UnclosedBlock;
        try branches.append(self.allocator, .{ .condition = first_condition, .body = body.nodes });

        var else_body: []const ast.Node = &.{};
        while (self.index < self.tokens.len) {
            const else_index = self.followingElseIndex() orelse break;
            self.index = else_index;
            const next = self.tokens[self.index];
            const rest = std.mem.trim(u8, next.content["else".len..], " \t\r\n");
            self.index += 1;
            if (std.mem.startsWith(u8, rest, "if")) {
                const condition = try unwrapParens(std.mem.trim(u8, rest["if".len..], " \t\r\n"));
                body = try self.parseNodes(null);
                if (body.stop != .block_close) return error.UnclosedBlock;
                try branches.append(self.allocator, .{ .condition = condition, .body = body.nodes });
                continue;
            }
            body = try self.parseNodes(null);
            if (body.stop != .block_close) return error.UnclosedBlock;
            else_body = body.nodes;
            break;
        }

        return .{ .if_block = .{
            .branches = try branches.toOwnedSlice(self.allocator),
            .else_body = else_body,
        } };
    }

    fn parseFor(self: *Parser, token: lexer_mod.Token) Error!ast.Node {
        const header = try unwrapParens(std.mem.trim(u8, token.content["for".len..], " \t\r\n"));
        const in_index = findTopLevelIn(header) orelse return error.InvalidTemplateSyntax;
        var target = std.mem.trim(u8, header[0..in_index], " \t\r\n");
        const iterable = std.mem.trim(u8, header[in_index + 4 ..], " \t\r\n");
        var key_name: ?[]const u8 = null;
        if (std.mem.indexOfScalar(u8, target, ',')) |comma| {
            key_name = std.mem.trim(u8, target[0..comma], " \t\r\n");
            target = std.mem.trim(u8, target[comma + 1 ..], " \t\r\n");
            if (!isIdentifier(key_name.?)) return error.InvalidTemplateSyntax;
        }
        if (!isIdentifier(target) or iterable.len == 0) return error.InvalidTemplateSyntax;

        self.index += 1;
        const body = try self.parseNodes(null);
        if (body.stop != .block_close) return error.UnclosedBlock;

        var empty_body: []const ast.Node = &.{};
        if (self.followingElseIndex()) |else_index| {
            self.index = else_index + 1;
            const empty = try self.parseNodes(null);
            if (empty.stop != .block_close) return error.UnclosedBlock;
            empty_body = empty.nodes;
        }

        return .{ .for_block = .{
            .name = target,
            .key_name = key_name,
            .iterable = iterable,
            .body = body.nodes,
            .empty_body = empty_body,
        } };
    }

    fn parseWith(self: *Parser, token: lexer_mod.Token) Error!ast.Node {
        const raw = try unwrapParens(std.mem.trim(u8, token.content["with".len..], " \t\r\n"));
        var assignments: std.ArrayList(ast.Assignment) = .empty;
        var splitter = CommaSplitter{ .input = raw };
        while (splitter.next()) |piece| {
            const trimmed = std.mem.trim(u8, piece, " \t\r\n");
            if (trimmed.len > 0) try assignments.append(self.allocator, try parseAssignment(trimmed));
        }

        self.index += 1;
        const body = try self.parseNodes(null);
        if (body.stop != .block_close) return error.UnclosedBlock;
        return .{ .with_block = .{
            .assignments = try assignments.toOwnedSlice(self.allocator),
            .body = body.nodes,
        } };
    }

    fn parseRawBlock(self: *Parser, token: lexer_mod.Token) Error!ast.Node {
        self.index += 1;
        const start = token.end;
        // `findExpressionClose` counts nested braces and ignores braces inside quotes, so raw
        // blocks can contain CSS rules or JavaScript objects like `{ body { color: red; } }`.
        const close = findExpressionClose(self.source, start) orelse return error.UnclosedBlock;
        while (self.index < self.tokens.len and self.tokens[self.index].start <= close) : (self.index += 1) {}
        return .{ .raw_block = self.source[start..close] };
    }

    fn parseComponent(self: *Parser, token: lexer_mod.Token) Error!ast.Node {
        const attributes = try self.parseAttributes(token.content);
        self.index += 1;
        if (token.self_closing) {
            return .{ .component = .{ .name = token.name, .attributes = attributes, .self_closing = true } };
        }
        const children = try self.parseNodes(token.name);
        if (children.stop != .component_close) return error.UnclosedComponent;
        return .{ .component = .{
            .name = token.name,
            .attributes = attributes,
            .children = children.nodes,
        } };
    }

    fn parseSlot(self: *Parser, token: lexer_mod.Token) Error!ast.Node {
        const attrs = try self.parseAttributes(token.content);
        var name: []const u8 = "default";
        for (attrs) |attr| {
            if (std.mem.eql(u8, attr.name, "name")) {
                name = attr.literal orelse return error.InvalidTemplateSyntax;
                break;
            }
        }
        self.index += 1;
        if (token.self_closing) return .{ .slot = .{ .name = name } };
        const children = try self.parseNodes(null);
        if (children.stop != .slot_close) return error.UnclosedComponent;
        return .{ .slot = .{ .name = name, .fallback = children.nodes } };
    }

    fn parseNamedSlot(self: *Parser, token: lexer_mod.Token) Error!ast.Node {
        const attrs = try self.parseAttributes(token.content);
        var name: ?[]const u8 = null;
        for (attrs) |attr| {
            if (std.mem.eql(u8, attr.name, "slot")) name = attr.literal;
        }
        const slot_name = name orelse return error.InvalidTemplateSyntax;
        self.index += 1;
        const children = try self.parseNodes(null);
        if (children.stop != .named_slot_close) return error.UnclosedComponent;
        return .{ .named_slot = .{ .name = slot_name, .children = children.nodes } };
    }

    fn parseAttributes(self: *Parser, input: []const u8) Error![]const ast.Attribute {
        var attrs: std.ArrayList(ast.Attribute) = .empty;
        var i: usize = 0;
        while (i < input.len) {
            while (i < input.len and std.ascii.isWhitespace(input[i])) : (i += 1) {}
            if (i >= input.len) break;

            const name_start = i;
            while (i < input.len and isAttributeNameChar(input[i])) : (i += 1) {}
            if (i == name_start) return error.InvalidTemplateSyntax;
            const name = input[name_start..i];
            while (i < input.len and std.ascii.isWhitespace(input[i])) : (i += 1) {}

            var attr = ast.Attribute{ .name = name };
            if (i < input.len and input[i] == '=') {
                i += 1;
                while (i < input.len and std.ascii.isWhitespace(input[i])) : (i += 1) {}
                if (i >= input.len) return error.InvalidTemplateSyntax;

                if (input[i] == '{') {
                    const close = findExpressionClose(input, i + 1) orelse return error.InvalidTemplateSyntax;
                    attr.expression = input[i + 1 .. close];
                    i = close + 1;
                } else if (input[i] == '"' or input[i] == '\'') {
                    const quote = input[i];
                    i += 1;
                    const value_start = i;
                    while (i < input.len and input[i] != quote) : (i += 1) {}
                    if (i >= input.len) return error.InvalidTemplateSyntax;
                    attr.literal = input[value_start..i];
                    i += 1;
                } else {
                    const value_start = i;
                    while (i < input.len and !std.ascii.isWhitespace(input[i])) : (i += 1) {}
                    attr.literal = input[value_start..i];
                }
            } else {
                attr.literal = "true";
            }
            try attrs.append(self.allocator, attr);
        }
        return attrs.toOwnedSlice(self.allocator);
    }

    fn parseProps(self: *Parser, content: []const u8) Error![]const []const u8 {
        const raw = try unwrapParens(std.mem.trim(u8, content["props".len..], " \t\r\n"));
        var names: std.ArrayList([]const u8) = .empty;
        var splitter = CommaSplitter{ .input = raw };
        while (splitter.next()) |piece| {
            const name = std.mem.trim(u8, piece, " \t\r\n");
            if (name.len == 0 or !isIdentifier(name)) return error.InvalidTemplateSyntax;
            for (names.items) |existing| {
                if (std.mem.eql(u8, existing, name)) return error.InvalidTemplateSyntax;
            }
            try names.append(self.allocator, name);
        }
        return names.toOwnedSlice(self.allocator);
    }

    fn trimControlLine(self: *Parser, nodes: *std.ArrayList(ast.Node)) void {
        _ = self;
        if (nodes.items.len == 0) return;
        const last = &nodes.items[nodes.items.len - 1];
        if (last.* != .text) return;
        const text = last.text;
        const last_newline = std.mem.lastIndexOfScalar(u8, text, '\n') orelse {
            // The directive starts the file or follows another tag; drop its indentation.
            if (isWhitespace(text)) last.* = .{ .text = "" };
            return;
        };
        // Strip the directive line's leading indentation but keep the previous line's newline.
        if (isWhitespace(text[last_newline + 1 ..])) last.* = .{ .text = text[0 .. last_newline + 1] };
    }

    fn followingElseIndex(self: *const Parser) ?usize {
        var index = self.index;
        while (index < self.tokens.len) {
            const token = self.tokens[index];
            if (token.kind == .comment or (token.kind == .text and isWhitespace(token.content))) {
                index += 1;
                continue;
            }
            if (token.kind == .directive and std.mem.eql(u8, token.name, "else")) return index;
            return null;
        }
        return null;
    }
};

pub fn parse(allocator: std.mem.Allocator, source: []const u8) Error!ast.Document {
    var tokens: std.ArrayList(lexer_mod.Token) = .empty;
    defer tokens.deinit(allocator);

    var lexer = lexer_mod.Lexer.init(source);
    while (try lexer.next()) |token| {
        try tokens.append(allocator, token);
    }
    var parser = Parser{
        .allocator = allocator,
        .source = source,
        .tokens = tokens.items,
    };
    return parser.parseDocument();
}

fn parseAssignment(source: []const u8) Error!ast.Assignment {
    const eq = std.mem.indexOfScalar(u8, source, '=') orelse return error.InvalidTemplateSyntax;
    const name = std.mem.trim(u8, source[0..eq], " \t\r\n");
    var expression = std.mem.trim(u8, source[eq + 1 ..], " \t\r\n");
    if (std.mem.endsWith(u8, expression, ";")) expression = std.mem.trimEnd(u8, expression[0 .. expression.len - 1], " \t\r\n");
    if (!isIdentifier(name) or expression.len == 0) return error.InvalidTemplateSyntax;
    return .{ .name = name, .expression = expression };
}

fn unwrapParens(source: []const u8) Error![]const u8 {
    const text = std.mem.trim(u8, source, " \t\r\n");
    if (text.len < 2 or text[0] != '(' or text[text.len - 1] != ')') return error.InvalidTemplateSyntax;
    return std.mem.trim(u8, text[1 .. text.len - 1], " \t\r\n");
}

fn findTopLevelIn(source: []const u8) ?usize {
    var depth: usize = 0;
    var quote: u8 = 0;
    var i: usize = 0;
    while (i + 4 <= source.len) : (i += 1) {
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
        } else if (c == '(' or c == '[' or c == '{') {
            depth += 1;
        } else if ((c == ')' or c == ']' or c == '}') and depth > 0) {
            depth -= 1;
        } else if (depth == 0 and std.mem.startsWith(u8, source[i..], " in ")) {
            return i;
        }
    }
    return null;
}

fn findExpressionClose(source: []const u8, start: usize) ?usize {
    var depth: usize = 0;
    var quote: u8 = 0;
    var i = start;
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

fn isIdentifier(source: []const u8) bool {
    if (source.len == 0 or (!std.ascii.isAlphabetic(source[0]) and source[0] != '_')) return false;
    for (source[1..]) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    }
    return true;
}

fn isAttributeNameChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == ':';
}

fn isWhitespace(text: []const u8) bool {
    for (text) |c| {
        if (!std.ascii.isWhitespace(c)) return false;
    }
    return true;
}

const CommaSplitter = struct {
    input: []const u8,
    pos: usize = 0,

    fn next(self: *CommaSplitter) ?[]const u8 {
        if (self.pos >= self.input.len) return null;
        const start = self.pos;
        var depth: usize = 0;
        var quote: u8 = 0;
        while (self.pos < self.input.len) : (self.pos += 1) {
            const c = self.input[self.pos];
            if (quote != 0) {
                if (c == '\\' and self.pos + 1 < self.input.len) {
                    self.pos += 1;
                    continue;
                }
                if (c == quote) quote = 0;
                continue;
            }
            if (c == '\'' or c == '"') {
                quote = c;
            } else if (c == '(' or c == '[' or c == '{') {
                depth += 1;
            } else if ((c == ')' or c == ']' or c == '}') and depth > 0) {
                depth -= 1;
            } else if (c == ',' and depth == 0) {
                const part = self.input[start..self.pos];
                self.pos += 1;
                return part;
            }
        }
        const part = self.input[start..self.pos];
        return part;
    }
};

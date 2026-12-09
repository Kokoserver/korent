//! Kora expression lexer, recursive-descent parser, and evaluator.
//! Built-in filters (`| title`, `| escape`, `| json`, etc.) live in `filters.zig`.
//!
//! Zig 0.16.0 learning references:
//! - `@call(.never_inline, ...)`: https://ziglang.org/documentation/0.16.0/#call
//! - `std.StaticStringMap`: comptime keyword & test-name lookup
//! - Checked integer arithmetic (`std.math.add`/`sub`/`mul`/`negate`):
//!   https://ziglang.org/documentation/0.16.0/#Integer-Overflow
//!
//! Assumptions & invariants:
//! - **Zero-tokenize fast path**: Plain identifiers (`{ item }`) and dotted lookups
//!   (`{ user.name }`, `{ loop.last }`) bypass tokenization completely and run with a tiny
//!   stack frame (`evaluateComplex` with its `[512]Token` buffer is `@call(.never_inline)`).
//! - **Token cap**: Complex expressions are limited to 512 tokens (`error.TooManyTokens`).
//! - **Eager evaluation**: `or`, `and`, and `a if cond else b` parse/evaluate operands
//!   eagerly in the current recursive-descent evaluator (except `x is defined` which is
//!   handled in `parsePrimary` via `isDefinedTest`).
//! - **Arena allocator contract**: Escaped strings, list/dict literals, and filter outputs
//!   allocate into `env.allocator` (the per-render arena).

const std = @import("std");
const val_mod = @import("value.zig");
const filters_mod = @import("filters.zig");

const Value = val_mod.Value;
const Field = val_mod.Field;

pub const KwArg = val_mod.KwArg;
pub const CallArgs = val_mod.CallArgs;

pub const Error = filters_mod.FilterError || error{
    UnexpectedTag,
    UnclosedBlock,
    TemplateNotFound,
    InvalidTemplateName,
    RouteNotFound,
    MissingRouteParam,
    MaxTemplateDepthExceeded,
    TooManyTokens,
    UndefinedVariable,
    UndefinedProperty,
    MissingTemplateProp,
    ComponentNotFound,
    InvalidTemplateSyntax,
    UnclosedInterpolation,
    UnclosedComment,
    UnclosedComponent,
    UnexpectedTemplateToken,
};

/// Callback hooks supplied by `Engine` so expressions can resolve lexical variables
/// and invoke built-in functions (e.g. `url_for`, `range`) or custom Zig helpers.
pub const EvalEnv = struct {
    allocator: std.mem.Allocator,
    ctx_ptr: *anyopaque,
    resolve_var: *const fn (ctx_ptr: *anyopaque, name: []const u8) ?Value,
    call_fn: *const fn (ctx_ptr: *anyopaque, namespace: ?[]const u8, name: []const u8, args: CallArgs) Error!Value,
};

pub const Kind = enum {
    ident,
    string,
    integer,
    float,
    lparen,
    rparen,
    lbracket,
    rbracket,
    lbrace,
    rbrace,
    comma,
    colon,
    dot,
    pipe,
    assign,
    eq,
    ne,
    gt,
    lt,
    ge,
    le,
    plus,
    minus,
    star,
    slash,
    percent,
    tilde,
    kw_or,
    kw_and,
    kw_not,
    kw_in,
    kw_is,
    kw_if,
    kw_else,
    kw_none,
    kw_true,
    kw_false,
};

pub const Token = struct {
    kind: Kind,
    text: []const u8 = "",
    int: i64 = 0,
    flt: f64 = 0,
};

const keyword_map = std.StaticStringMap(Kind).initComptime(.{
    .{ "or", .kw_or },
    .{ "and", .kw_and },
    .{ "not", .kw_not },
    .{ "in", .kw_in },
    .{ "is", .kw_is },
    .{ "if", .kw_if },
    .{ "else", .kw_else },
    .{ "none", .kw_none },
    .{ "None", .kw_none },
    .{ "true", .kw_true },
    .{ "True", .kw_true },
    .{ "false", .kw_false },
    .{ "False", .kw_false },
});

const TestKind = enum {
    defined,
    undefined,
    even,
    odd,
    empty,
    string,
    number,
    iterable,
};

const test_kind_map = std.StaticStringMap(TestKind).initComptime(.{
    .{ "defined", .defined },
    .{ "undefined", .undefined },
    .{ "even", .even },
    .{ "odd", .odd },
    .{ "empty", .empty },
    .{ "string", .string },
    .{ "number", .number },
    .{ "iterable", .iterable },
});

fn isPlainIdent(s: []const u8) bool {
    if (s.len == 0) return false;
    if (!std.ascii.isAlphabetic(s[0]) and s[0] != '_') return false;
    for (s[1..]) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    }
    return true;
}

/// Evaluates a Kora expression string in `env`.
/// Plain identifiers and dotted member paths (`user.name`) hit a zero-tokenize fast path.
pub fn evaluate(env: EvalEnv, expression: []const u8) Error!Value {
    const trimmed = std.mem.trim(u8, expression, " \t\r\n");
    if (trimmed.len == 0) return .null;

    // Fast path: bare identifier or dotted identifier path (`a`, `a.b.c`) with no operators/calls.
    if (std.mem.indexOfScalar(u8, trimmed, '.')) |first_dot| {
        const root_name = trimmed[0..first_dot];
        if (isPlainIdent(root_name) and keyword_map.get(root_name) == null) {
            const rest = trimmed[first_dot + 1 ..];
            var valid_dotted = rest.len > 0;
            if (valid_dotted) {
                var check_it = std.mem.splitScalar(u8, rest, '.');
                while (check_it.next()) |seg| {
                    if (!isPlainIdent(seg)) {
                        valid_dotted = false;
                        break;
                    }
                }
            }
            if (valid_dotted) {
                var val = env.resolve_var(env.ctx_ptr, root_name) orelse return error.UndefinedVariable;
                var it = std.mem.splitScalar(u8, rest, '.');
                while (it.next()) |seg| {
                    val = val.getField(seg) orelse return error.UndefinedProperty;
                }
                return val;
            }
        }
    } else if (isPlainIdent(trimmed)) {
        if (keyword_map.get(trimmed)) |kw| {
            return switch (kw) {
                .kw_true => .{ .boolean = true },
                .kw_false => .{ .boolean = false },
                .kw_none => .null,
                else => error.InvalidExpression,
            };
        }
        return env.resolve_var(env.ctx_ptr, trimmed) orelse return error.UndefinedVariable;
    }

    return @call(.never_inline, evaluateComplex, .{ env, trimmed });
}

fn evaluateComplex(env: EvalEnv, expression: []const u8) Error!Value {
    var buffer: [512]Token = undefined;
    const tokens = try tokenize(env.allocator, expression, &buffer);
    if (tokens.len == 0) return .null;

    var index: usize = 0;
    const result = try parseTernary(env, tokens, &index);
    if (index != tokens.len) return error.InvalidExpression;
    return result;
}

pub fn evaluateCondition(env: EvalEnv, expression: []const u8) Error!bool {
    return (try evaluate(env, expression)).isTruthy();
}

pub fn tokenize(allocator: std.mem.Allocator, source: []const u8, buffer: []Token) Error![]const Token {
    var i: usize = 0;
    var count: usize = 0;

    while (i < source.len) {
        const c = source[i];
        if (std.ascii.isWhitespace(c)) {
            i += 1;
            continue;
        }
        if (count == buffer.len) return error.TooManyTokens;

        const token: Token = switch (c) {
            '(' => blk: {
                i += 1;
                break :blk .{ .kind = .lparen, .text = "(" };
            },
            ')' => blk: {
                i += 1;
                break :blk .{ .kind = .rparen, .text = ")" };
            },
            '[' => blk: {
                i += 1;
                break :blk .{ .kind = .lbracket, .text = "[" };
            },
            ']' => blk: {
                i += 1;
                break :blk .{ .kind = .rbracket, .text = "]" };
            },
            '{' => blk: {
                i += 1;
                break :blk .{ .kind = .lbrace, .text = "{" };
            },
            '}' => blk: {
                i += 1;
                break :blk .{ .kind = .rbrace, .text = "}" };
            },
            ',' => blk: {
                i += 1;
                break :blk .{ .kind = .comma, .text = "," };
            },
            ':' => blk: {
                i += 1;
                break :blk .{ .kind = .colon, .text = ":" };
            },
            '.' => blk: {
                i += 1;
                break :blk .{ .kind = .dot, .text = "." };
            },
            '|' => blk: {
                i += 1;
                break :blk .{ .kind = .pipe, .text = "|" };
            },
            '+' => blk: {
                i += 1;
                break :blk .{ .kind = .plus, .text = "+" };
            },
            '-' => blk: {
                i += 1;
                break :blk .{ .kind = .minus, .text = "-" };
            },
            '*' => blk: {
                i += 1;
                break :blk .{ .kind = .star, .text = "*" };
            },
            '/' => blk: {
                i += 1;
                break :blk .{ .kind = .slash, .text = "/" };
            },
            '%' => blk: {
                i += 1;
                break :blk .{ .kind = .percent, .text = "%" };
            },
            '~' => blk: {
                i += 1;
                break :blk .{ .kind = .tilde, .text = "~" };
            },
            '=' => blk: {
                if (i + 1 < source.len and source[i + 1] == '=') {
                    i += 2;
                    break :blk .{ .kind = .eq, .text = "==" };
                }
                i += 1;
                break :blk .{ .kind = .assign, .text = "=" };
            },
            '!' => blk: {
                if (i + 1 >= source.len or source[i + 1] != '=') return error.InvalidExpression;
                i += 2;
                break :blk .{ .kind = .ne, .text = "!=" };
            },
            '>' => blk: {
                if (i + 1 < source.len and source[i + 1] == '=') {
                    i += 2;
                    break :blk .{ .kind = .ge, .text = ">=" };
                }
                i += 1;
                break :blk .{ .kind = .gt, .text = ">" };
            },
            '<' => blk: {
                if (i + 1 < source.len and source[i + 1] == '=') {
                    i += 2;
                    break :blk .{ .kind = .le, .text = "<=" };
                }
                i += 1;
                break :blk .{ .kind = .lt, .text = "<" };
            },
            '\'', '"' => blk: {
                const quote = c;
                i += 1;
                var unescaped: std.ArrayList(u8) = .empty;
                var has_escape = false;
                const start = i;
                while (i < source.len and source[i] != quote) {
                    if (source[i] == '\\' and i + 1 < source.len) {
                        if (!has_escape) {
                            has_escape = true;
                            try unescaped.appendSlice(allocator, source[start..i]);
                        }
                        i += 1;
                        const esc: u8 = switch (source[i]) {
                            'n' => '\n',
                            'r' => '\r',
                            't' => '\t',
                            '\\' => '\\',
                            '\'' => '\'',
                            '"' => '"',
                            else => source[i],
                        };
                        try unescaped.append(allocator, esc);
                        i += 1;
                    } else {
                        if (has_escape) try unescaped.append(allocator, source[i]);
                        i += 1;
                    }
                }
                if (i >= source.len) return error.InvalidExpression;
                const text = if (has_escape) try unescaped.toOwnedSlice(allocator) else source[start..i];
                i += 1;
                break :blk .{ .kind = .string, .text = text };
            },
            else => blk: {
                if (std.ascii.isAlphabetic(c) or c == '_') {
                    const start = i;
                    i += 1;
                    while (i < source.len and (std.ascii.isAlphanumeric(source[i]) or source[i] == '_')) i += 1;
                    const text = source[start..i];
                    break :blk .{ .kind = keyword_map.get(text) orelse .ident, .text = text };
                }
                if (std.ascii.isDigit(c)) {
                    const start = i;
                    while (i < source.len and std.ascii.isDigit(source[i])) i += 1;
                    if (i + 1 < source.len and source[i] == '.' and std.ascii.isDigit(source[i + 1])) {
                        i += 1;
                        while (i < source.len and std.ascii.isDigit(source[i])) i += 1;
                        const num = std.fmt.parseFloat(f64, source[start..i]) catch return error.InvalidExpression;
                        break :blk .{ .kind = .float, .text = source[start..i], .flt = num };
                    }
                    const number = std.fmt.parseInt(i64, source[start..i], 10) catch return error.InvalidExpression;
                    break :blk .{ .kind = .integer, .text = source[start..i], .int = number };
                }
                return error.InvalidExpression;
            },
        };

        buffer[count] = token;
        count += 1;
    }

    return buffer[0..count];
}

// ============================================================================
// Recursive-descent parser
// ============================================================================

fn parseTernary(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    const val = try parseOr(env, tokens, index);
    if (index.* < tokens.len and tokens[index.*].kind == .kw_if) {
        index.* += 1;
        const cond = try parseOr(env, tokens, index);
        var else_val: Value = .null;
        if (index.* < tokens.len and tokens[index.*].kind == .kw_else) {
            index.* += 1;
            else_val = try parseTernary(env, tokens, index);
        }
        return if (cond.isTruthy()) val else else_val;
    }
    return val;
}

fn parseOr(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    var value = try parseAnd(env, tokens, index);
    while (index.* < tokens.len and tokens[index.*].kind == .kw_or) {
        index.* += 1;
        const right = try parseAnd(env, tokens, index);
        if (!value.isTruthy()) value = right;
    }
    return value;
}

fn parseAnd(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    var value = try parseNot(env, tokens, index);
    while (index.* < tokens.len and tokens[index.*].kind == .kw_and) {
        index.* += 1;
        const right = try parseNot(env, tokens, index);
        if (value.isTruthy()) value = right;
    }
    return value;
}

fn parseNot(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    if (index.* < tokens.len and tokens[index.*].kind == .kw_not) {
        index.* += 1;
        return .{ .boolean = !(try parseNot(env, tokens, index)).isTruthy() };
    }
    return parseComparison(env, tokens, index);
}

fn parseComparison(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    const left = try parseConcat(env, tokens, index);
    if (index.* >= tokens.len) return left;

    switch (tokens[index.*].kind) {
        .eq => {
            index.* += 1;
            return .{ .boolean = left.eql(try parseConcat(env, tokens, index)) };
        },
        .ne => {
            index.* += 1;
            return .{ .boolean = !left.eql(try parseConcat(env, tokens, index)) };
        },
        .gt, .lt, .ge, .le => {
            const op = tokens[index.*].kind;
            index.* += 1;
            const right = try parseConcat(env, tokens, index);
            const order = left.compare(right) orelse return error.InvalidExpression;
            return .{ .boolean = switch (op) {
                .gt => order == .gt,
                .lt => order == .lt,
                .ge => order == .gt or order == .eq,
                .le => order == .lt or order == .eq,
                else => unreachable,
            } };
        },
        .kw_in => {
            index.* += 1;
            const right = try parseConcat(env, tokens, index);
            return .{ .boolean = right.contains(left) };
        },
        .kw_not => {
            if (index.* + 1 < tokens.len and tokens[index.* + 1].kind == .kw_in) {
                index.* += 2;
                const right = try parseConcat(env, tokens, index);
                return .{ .boolean = !right.contains(left) };
            }
            return left;
        },
        .kw_is => {
            index.* += 1;
            var negate = false;
            if (index.* < tokens.len and tokens[index.*].kind == .kw_not) {
                negate = true;
                index.* += 1;
            }
            if (index.* >= tokens.len) return error.InvalidExpression;
            const test_tok = tokens[index.*];
            index.* += 1;
            const matched: bool = switch (test_tok.kind) {
                .kw_none => left == .null,
                .kw_true => left == .boolean and left.boolean,
                .kw_false => left == .boolean and !left.boolean,
                .ident => blk: {
                    const tk = test_kind_map.get(test_tok.text) orelse return error.InvalidExpression;
                    break :blk switch (tk) {
                        .defined => left != .null,
                        .undefined => left == .null,
                        .even => switch (left) {
                            .integer => |n| @mod(n, 2) == 0,
                            else => false,
                        },
                        .odd => switch (left) {
                            .integer => |n| @mod(n, 2) != 0,
                            else => false,
                        },
                        .empty => left.length() == 0,
                        .string => left.rawString() != null,
                        .number => left == .integer or left == .float,
                        .iterable => left == .list or left.rawString() != null,
                    };
                },
                else => return error.InvalidExpression,
            };
            return .{ .boolean = if (negate) !matched else matched };
        },
        else => return left,
    }
}

fn parseConcat(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    const left = try parseAdditive(env, tokens, index);
    if (index.* >= tokens.len or tokens[index.*].kind != .tilde) return left;

    var buf: std.ArrayList(u8) = .empty;
    try val_mod.appendRaw(env.allocator, &buf, left);
    while (index.* < tokens.len and tokens[index.*].kind == .tilde) {
        index.* += 1;
        const right = try parseAdditive(env, tokens, index);
        try val_mod.appendRaw(env.allocator, &buf, right);
    }
    return .{ .string = try buf.toOwnedSlice(env.allocator) };
}

fn parseAdditive(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    var left = try parseMultiplicative(env, tokens, index);
    while (index.* < tokens.len and (tokens[index.*].kind == .plus or tokens[index.*].kind == .minus)) {
        const op = tokens[index.*].kind;
        index.* += 1;
        const right = try parseMultiplicative(env, tokens, index);
        if (op == .plus) {
            if (left == .integer and right == .integer) {
                left = .{ .integer = std.math.add(i64, left.integer, right.integer) catch return error.InvalidExpression };
            } else if (left.asFloat() != null and right.asFloat() != null) {
                left = .{ .float = left.asFloat().? + right.asFloat().? };
            } else if (left.rawString() != null or right.rawString() != null) {
                const a = try left.toString(env.allocator);
                const b = try right.toString(env.allocator);
                left = .{ .string = try std.fmt.allocPrint(env.allocator, "{s}{s}", .{ a, b }) };
            } else {
                return error.InvalidExpression;
            }
        } else {
            if (left == .integer and right == .integer) {
                left = .{ .integer = std.math.sub(i64, left.integer, right.integer) catch return error.InvalidExpression };
            } else if (left.asFloat() != null and right.asFloat() != null) {
                left = .{ .float = left.asFloat().? - right.asFloat().? };
            } else {
                return error.InvalidExpression;
            }
        }
    }
    return left;
}

fn parseMultiplicative(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    var left = try parseUnary(env, tokens, index);
    while (index.* < tokens.len and (tokens[index.*].kind == .star or tokens[index.*].kind == .slash or tokens[index.*].kind == .percent)) {
        const op = tokens[index.*].kind;
        index.* += 1;
        const right = try parseUnary(env, tokens, index);
        switch (op) {
            .star => {
                if (left == .integer and right == .integer) {
                    left = .{ .integer = std.math.mul(i64, left.integer, right.integer) catch return error.InvalidExpression };
                } else if (left.asFloat() != null and right.asFloat() != null) {
                    left = .{ .float = left.asFloat().? * right.asFloat().? };
                } else {
                    return error.InvalidExpression;
                }
            },
            .slash => {
                const lf = left.asFloat() orelse return error.InvalidExpression;
                const rf = right.asFloat() orelse return error.InvalidExpression;
                if (rf == 0.0) return error.InvalidExpression;
                left = .{ .float = lf / rf };
            },
            .percent => {
                if (left == .integer and right == .integer and right.integer != 0) {
                    left = .{ .integer = @mod(left.integer, right.integer) };
                } else {
                    return error.InvalidExpression;
                }
            },
            else => unreachable,
        }
    }
    return left;
}

fn parseUnary(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    if (index.* < tokens.len) {
        if (tokens[index.*].kind == .minus) {
            index.* += 1;
            const v = try parseUnary(env, tokens, index);
            return switch (v) {
                .integer => |n| .{ .integer = std.math.negate(n) catch return error.InvalidExpression },
                .float => |f| .{ .float = -f },
                else => error.InvalidExpression,
            };
        }
        if (tokens[index.*].kind == .plus) {
            index.* += 1;
            return parseUnary(env, tokens, index);
        }
    }
    return parseFilter(env, tokens, index);
}

fn parseFilter(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    var value = try parsePostfix(env, tokens, index);
    while (index.* < tokens.len and tokens[index.*].kind == .pipe) {
        index.* += 1;
        if (index.* >= tokens.len or tokens[index.*].kind != .ident) return error.InvalidExpression;
        const filter_name = tokens[index.*].text;
        index.* += 1;

        var args: CallArgs = .{};
        if (index.* < tokens.len and tokens[index.*].kind == .lparen) {
            args = try parseCallArgs(env, tokens, index);
        }
        value = try filters_mod.applyFilter(env.allocator, filter_name, value, args);
    }
    return value;
}

fn parsePostfix(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    // Handle direct calls `name(...)` and namespaced calls `ns.name(...)`
    if (index.* < tokens.len and tokens[index.*].kind == .ident) {
        const first_name = tokens[index.*].text;
        if (index.* + 1 < tokens.len and tokens[index.* + 1].kind == .lparen) {
            index.* += 1;
            const args = try parseCallArgs(env, tokens, index);
            var val = try env.call_fn(env.ctx_ptr, null, first_name, args);
            return continuePostfix(env, tokens, index, &val);
        }
        if (index.* + 3 < tokens.len and
            tokens[index.* + 1].kind == .dot and
            tokens[index.* + 2].kind == .ident and
            tokens[index.* + 3].kind == .lparen)
        {
            const method_name = tokens[index.* + 2].text;
            index.* += 3;
            const args = try parseCallArgs(env, tokens, index);
            var val = try env.call_fn(env.ctx_ptr, first_name, method_name, args);
            return continuePostfix(env, tokens, index, &val);
        }
    }

    var value = try parsePrimary(env, tokens, index);
    return continuePostfix(env, tokens, index, &value);
}

fn continuePostfix(env: EvalEnv, tokens: []const Token, index: *usize, value: *Value) Error!Value {
    while (index.* < tokens.len) {
        if (tokens[index.*].kind == .dot) {
            index.* += 1;
            if (index.* >= tokens.len or tokens[index.*].kind != .ident) return error.InvalidExpression;
            const field_name = tokens[index.*].text;
            index.* += 1;
            value.* = value.getField(field_name) orelse return error.UndefinedProperty;
        } else if (tokens[index.*].kind == .lbracket) {
            index.* += 1;
            const key = try parseTernary(env, tokens, index);
            if (index.* >= tokens.len or tokens[index.*].kind != .rbracket) return error.InvalidExpression;
            index.* += 1;
            value.* = switch (key) {
                .integer => |idx| value.getIndex(idx) orelse return error.UndefinedProperty,
                .string, .safe_string => |s| value.getField(s) orelse return error.UndefinedProperty,
                else => return error.UndefinedProperty,
            };
        } else {
            break;
        }
    }
    return value.*;
}

const DefinedTest = struct {
    value: bool,
    end_index: usize,
};

fn isDefinedTest(env: EvalEnv, tokens: []const Token, start: usize) ?DefinedTest {
    if (start + 2 >= tokens.len or tokens[start + 1].kind != .kw_is) return null;
    var test_index = start + 2;
    var negate = false;
    if (tokens[test_index].kind == .kw_not) {
        negate = true;
        test_index += 1;
    }
    if (test_index >= tokens.len or tokens[test_index].kind != .ident) return null;
    const name = tokens[test_index].text;
    const is_defined = std.mem.eql(u8, name, "defined");
    const is_undefined = std.mem.eql(u8, name, "undefined");
    if (!is_defined and !is_undefined) return null;
    const present = env.resolve_var(env.ctx_ptr, tokens[start].text) != null;
    const matched = if (is_defined) present else !present;
    return .{ .value = if (negate) !matched else matched, .end_index = test_index + 1 };
}

fn parsePrimary(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    if (index.* >= tokens.len) return error.InvalidExpression;
    const token = tokens[index.*];

    switch (token.kind) {
        .string => {
            index.* += 1;
            return .{ .string = token.text };
        },
        .integer => {
            index.* += 1;
            return .{ .integer = token.int };
        },
        .float => {
            index.* += 1;
            return .{ .float = token.flt };
        },
        .kw_true => {
            index.* += 1;
            return .{ .boolean = true };
        },
        .kw_false => {
            index.* += 1;
            return .{ .boolean = false };
        },
        .kw_none => {
            index.* += 1;
            return .null;
        },
        .ident => {
            if (isDefinedTest(env, tokens, index.*)) |test_value| {
                index.* = test_value.end_index;
                return .{ .boolean = test_value.value };
            }
            index.* += 1;
            return env.resolve_var(env.ctx_ptr, token.text) orelse return error.UndefinedVariable;
        },
        .lparen => {
            index.* += 1;
            const value = try parseTernary(env, tokens, index);
            if (index.* >= tokens.len or tokens[index.*].kind != .rparen) return error.InvalidExpression;
            index.* += 1;
            return value;
        },
        .lbracket => {
            index.* += 1;
            var items: std.ArrayList(Value) = .empty;
            while (index.* < tokens.len and tokens[index.*].kind != .rbracket) {
                try items.append(env.allocator, try parseTernary(env, tokens, index));
                if (index.* < tokens.len and tokens[index.*].kind == .comma) {
                    index.* += 1;
                } else {
                    break;
                }
            }
            if (index.* >= tokens.len or tokens[index.*].kind != .rbracket) return error.InvalidExpression;
            index.* += 1;
            return .{ .list = try items.toOwnedSlice(env.allocator) };
        },
        .lbrace => {
            index.* += 1;
            var fields: std.ArrayList(Field) = .empty;
            while (index.* < tokens.len and tokens[index.*].kind != .rbrace) {
                const key_tok = tokens[index.*];
                if (key_tok.kind != .string and key_tok.kind != .ident) return error.InvalidExpression;
                index.* += 1;
                if (index.* >= tokens.len or tokens[index.*].kind != .colon) return error.InvalidExpression;
                index.* += 1;
                const val = try parseTernary(env, tokens, index);
                try fields.append(env.allocator, .{ .key = key_tok.text, .value = val });
                if (index.* < tokens.len and tokens[index.*].kind == .comma) {
                    index.* += 1;
                } else {
                    break;
                }
            }
            if (index.* >= tokens.len or tokens[index.*].kind != .rbrace) return error.InvalidExpression;
            index.* += 1;
            return .{ .object = try fields.toOwnedSlice(env.allocator) };
        },
        else => return error.InvalidExpression,
    }
}

fn parseCallArgs(env: EvalEnv, tokens: []const Token, index: *usize) Error!CallArgs {
    if (index.* >= tokens.len or tokens[index.*].kind != .lparen) return error.InvalidExpression;
    index.* += 1;

    var positional: std.ArrayList(Value) = .empty;
    var kwargs: std.ArrayList(KwArg) = .empty;

    while (index.* < tokens.len and tokens[index.*].kind != .rparen) {
        if (tokens[index.*].kind == .ident and index.* + 1 < tokens.len and tokens[index.* + 1].kind == .assign) {
            const kw_name = tokens[index.*].text;
            index.* += 2;
            const kw_val = try parseTernary(env, tokens, index);
            try kwargs.append(env.allocator, .{ .name = kw_name, .value = kw_val });
        } else {
            try positional.append(env.allocator, try parseTernary(env, tokens, index));
        }

        if (index.* < tokens.len and tokens[index.*].kind == .comma) {
            index.* += 1;
        } else {
            break;
        }
    }

    if (index.* >= tokens.len or tokens[index.*].kind != .rparen) return error.InvalidExpression;
    index.* += 1;

    return .{
        .positional = try positional.toOwnedSlice(env.allocator),
        .kwargs = try kwargs.toOwnedSlice(env.allocator),
    };
}

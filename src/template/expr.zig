//! Kora expression lexer, recursive-descent parser, evaluator, and built-in filters.
//!
//! Supports:
//!   - Literals: strings (`'...'`, `"..."` with escapes), ints, floats, bools, `none`, lists `[...]`, dicts `{...}`
//!   - Operators: `or`, `and`, `not`, `in`, `not in`, `==`, `!=`, `<`, `<=`, `>`, `>=`, `+`, `-`, `*`, `/`, `%`, `~`
//!   - Ternary: `a if cond else b`
//!   - Tests: `is [not] none | defined | undefined | even | odd | empty | true | false | string | number`
//!   - Postfix: dot access `a.b`, subscript `a[0]` / `a['k']`, calls `fn(a, k=v)` & `ns.fn(...)`
//!   - Chained filters with arguments: `| title`, `| capitalize`, `| lower`, `| upper`, `| trim`,
//!     `| urlencode`, `| escape`/`e`, `| safe`, `| default(val, bool)`, `| length`/`count`,
//!     `| join(sep)`, `| replace(old, new)`, `| truncate(len, end)`, `| first`, `| last`,
//!     `| reverse`, `| abs`, `| int`, `| string`, `| json`

const std = @import("std");
const val_mod = @import("value.zig");
const Value = val_mod.Value;
const Field = val_mod.Field;

pub const Error = error{
    InvalidExpression,
    UnsupportedTag,
    UnexpectedTag,
    UnclosedIf,
    UnclosedFor,
    UnclosedBlock,
    UnclosedMacro,
    UnclosedCall,
    UnclosedWith,
    UnclosedRaw,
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
    OutOfMemory,
};

pub const KwArg = struct {
    name: []const u8,
    value: Value,
};

pub const CallArgs = struct {
    positional: []const Value = &.{},
    kwargs: []const KwArg = &.{},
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

pub fn evaluate(env: EvalEnv, expression: []const u8) Error!Value {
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

/// Evaluates a call expression of the form `name(arg1, k=v)` or `ns.name(arg1, k=v)`.
pub fn parseCallTargetAndArgs(
    env: EvalEnv,
    expression: []const u8,
) Error!struct { namespace: ?[]const u8, name: []const u8, args: CallArgs } {
    var buffer: [512]Token = undefined;
    const tokens = try tokenize(env.allocator, expression, &buffer);
    if (tokens.len < 3 or tokens[0].kind != .ident) return error.InvalidExpression;

    var index: usize = 1;
    var ns: ?[]const u8 = null;
    var name: []const u8 = tokens[0].text;

    if (index < tokens.len and tokens[index].kind == .dot) {
        index += 1;
        if (index >= tokens.len or tokens[index].kind != .ident) return error.InvalidExpression;
        ns = name;
        name = tokens[index].text;
        index += 1;
    }

    if (index >= tokens.len or tokens[index].kind != .lparen) return error.InvalidExpression;
    const args = try parseCallArgs(env, tokens, &index);
    if (index != tokens.len) return error.InvalidExpression;
    return .{ .namespace = ns, .name = name, .args = args };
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
                    break :blk .{ .kind = identifierKind(text), .text = text };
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

fn identifierKind(text: []const u8) Kind {
    if (std.mem.eql(u8, text, "or")) return .kw_or;
    if (std.mem.eql(u8, text, "and")) return .kw_and;
    if (std.mem.eql(u8, text, "not")) return .kw_not;
    if (std.mem.eql(u8, text, "in")) return .kw_in;
    if (std.mem.eql(u8, text, "is")) return .kw_is;
    if (std.mem.eql(u8, text, "if")) return .kw_if;
    if (std.mem.eql(u8, text, "else")) return .kw_else;
    if (std.mem.eql(u8, text, "none") or std.mem.eql(u8, text, "None")) return .kw_none;
    if (std.mem.eql(u8, text, "true") or std.mem.eql(u8, text, "True")) return .kw_true;
    if (std.mem.eql(u8, text, "false") or std.mem.eql(u8, text, "False")) return .kw_false;
    return .ident;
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
                    if (std.mem.eql(u8, test_tok.text, "defined")) break :blk left != .null;
                    if (std.mem.eql(u8, test_tok.text, "undefined")) break :blk left == .null;
                    if (std.mem.eql(u8, test_tok.text, "even")) break :blk switch (left) {
                        .integer => |n| @mod(n, 2) == 0,
                        else => false,
                    };
                    if (std.mem.eql(u8, test_tok.text, "odd")) break :blk switch (left) {
                        .integer => |n| @mod(n, 2) != 0,
                        else => false,
                    };
                    if (std.mem.eql(u8, test_tok.text, "empty")) break :blk left.length() == 0;
                    if (std.mem.eql(u8, test_tok.text, "string")) break :blk left.rawString() != null;
                    if (std.mem.eql(u8, test_tok.text, "number")) break :blk left == .integer or left == .float;
                    if (std.mem.eql(u8, test_tok.text, "iterable")) break :blk left == .list or left.rawString() != null;
                    return error.InvalidExpression;
                },
                else => return error.InvalidExpression,
            };
            return .{ .boolean = if (negate) !matched else matched };
        },
        else => return left,
    }
}

fn parseConcat(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    var left = try parseAdditive(env, tokens, index);
    while (index.* < tokens.len and tokens[index.*].kind == .tilde) {
        index.* += 1;
        const right = try parseAdditive(env, tokens, index);
        const a = try left.toString(env.allocator);
        const b = try right.toString(env.allocator);
        left = .{ .string = try std.fmt.allocPrint(env.allocator, "{s}{s}", .{ a, b }) };
    }
    return left;
}

fn parseAdditive(env: EvalEnv, tokens: []const Token, index: *usize) Error!Value {
    var left = try parseMultiplicative(env, tokens, index);
    while (index.* < tokens.len and (tokens[index.*].kind == .plus or tokens[index.*].kind == .minus)) {
        const op = tokens[index.*].kind;
        index.* += 1;
        const right = try parseMultiplicative(env, tokens, index);
        if (op == .plus) {
            if (left == .integer and right == .integer) {
                left = .{ .integer = left.integer + right.integer };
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
                left = .{ .integer = left.integer - right.integer };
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
                    left = .{ .integer = left.integer * right.integer };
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
                .integer => |n| .{ .integer = -n },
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
        value = try applyFilter(env.allocator, filter_name, value, args);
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

// ============================================================================
// Built-in Filters
// ============================================================================

fn applyFilter(allocator: std.mem.Allocator, name: []const u8, value: Value, args: CallArgs) Error!Value {
    if (std.mem.eql(u8, name, "safe")) {
        return .{ .safe_string = try value.toString(allocator) };
    }
    if (std.mem.eql(u8, name, "escape") or std.mem.eql(u8, name, "e")) {
        var out: std.ArrayList(u8) = .empty;
        try val_mod.appendHtmlEscaped(allocator, &out, try value.toString(allocator));
        return .{ .safe_string = try out.toOwnedSlice(allocator) };
    }
    if (std.mem.eql(u8, name, "title")) {
        return .{ .string = try titleCase(allocator, try value.toString(allocator)) };
    }
    if (std.mem.eql(u8, name, "capitalize")) {
        return .{ .string = try capitalize(allocator, try value.toString(allocator)) };
    }
    if (std.mem.eql(u8, name, "lower")) {
        const text = try value.toString(allocator);
        const out = try allocator.alloc(u8, text.len);
        for (text, 0..) |c, i| out[i] = std.ascii.toLower(c);
        return .{ .string = out };
    }
    if (std.mem.eql(u8, name, "upper")) {
        const text = try value.toString(allocator);
        const out = try allocator.alloc(u8, text.len);
        for (text, 0..) |c, i| out[i] = std.ascii.toUpper(c);
        return .{ .string = out };
    }
    if (std.mem.eql(u8, name, "trim")) {
        const text = try value.toString(allocator);
        return .{ .string = std.mem.trim(u8, text, " \t\r\n") };
    }
    if (std.mem.eql(u8, name, "urlencode")) {
        return .{ .string = try urlEncode(allocator, try value.toString(allocator)) };
    }
    if (std.mem.eql(u8, name, "default") or std.mem.eql(u8, name, "d")) {
        const fallback = if (args.positional.len > 0) args.positional[0] else Value{ .string = "" };
        const use_bool = if (args.positional.len > 1) args.positional[1].isTruthy() else false;
        if (value == .null or (use_bool and !value.isTruthy())) return fallback;
        return value;
    }
    if (std.mem.eql(u8, name, "length") or std.mem.eql(u8, name, "count")) {
        return .{ .integer = value.length() };
    }
    if (std.mem.eql(u8, name, "join")) {
        const sep = if (args.positional.len > 0) try args.positional[0].toString(allocator) else "";
        switch (value) {
            .list => |items| {
                var out: std.ArrayList(u8) = .empty;
                for (items, 0..) |item, i| {
                    if (i > 0) try out.appendSlice(allocator, sep);
                    try out.appendSlice(allocator, try item.toString(allocator));
                }
                return .{ .string = try out.toOwnedSlice(allocator) };
            },
            else => return .{ .string = try value.toString(allocator) },
        }
    }
    if (std.mem.eql(u8, name, "replace")) {
        if (args.positional.len < 2) return error.InvalidExpression;
        const text = try value.toString(allocator);
        const old_s = try args.positional[0].toString(allocator);
        const new_s = try args.positional[1].toString(allocator);
        if (old_s.len == 0) return .{ .string = text };
        const out = try std.mem.replaceOwned(u8, allocator, text, old_s, new_s);
        return .{ .string = out };
    }
    if (std.mem.eql(u8, name, "truncate")) {
        const limit: usize = if (args.positional.len > 0 and args.positional[0] == .integer and args.positional[0].integer >= 0)
            @intCast(args.positional[0].integer)
        else
            255;
        const suffix = if (args.positional.len > 1) try args.positional[1].toString(allocator) else "...";
        const text = try value.toString(allocator);
        if (text.len <= limit) return .{ .string = text };
        const cut = if (limit > suffix.len) limit - suffix.len else 0;
        return .{ .string = try std.fmt.allocPrint(allocator, "{s}{s}", .{ text[0..cut], suffix }) };
    }
    if (std.mem.eql(u8, name, "first")) {
        return value.getIndex(0) orelse .null;
    }
    if (std.mem.eql(u8, name, "last")) {
        return value.getIndex(-1) orelse .null;
    }
    if (std.mem.eql(u8, name, "reverse")) {
        switch (value) {
            .list => |items| {
                const rev = try allocator.alloc(Value, items.len);
                for (items, 0..) |item, i| rev[items.len - 1 - i] = item;
                return .{ .list = rev };
            },
            .string, .safe_string => |text| {
                const rev = try allocator.alloc(u8, text.len);
                for (text, 0..) |c, i| rev[text.len - 1 - i] = c;
                return .{ .string = rev };
            },
            else => return value,
        }
    }
    if (std.mem.eql(u8, name, "abs")) {
        return switch (value) {
            .integer => |n| .{ .integer = if (n < 0) -n else n },
            .float => |f| .{ .float = @abs(f) },
            else => error.InvalidExpression,
        };
    }
    if (std.mem.eql(u8, name, "int")) {
        return switch (value) {
            .integer => value,
            .float => |f| .{ .integer = @intFromFloat(f) },
            .boolean => |b| .{ .integer = if (b) 1 else 0 },
            .string, .safe_string => |s| .{ .integer = std.fmt.parseInt(i64, std.mem.trim(u8, s, " \t"), 10) catch 0 },
            else => .{ .integer = 0 },
        };
    }
    if (std.mem.eql(u8, name, "string")) {
        return .{ .string = try value.toString(allocator) };
    }
    if (std.mem.eql(u8, name, "json") or std.mem.eql(u8, name, "tojson")) {
        return .{ .safe_string = try value.toJson(allocator) };
    }
    return error.UnsupportedTag;
}

fn titleCase(allocator: std.mem.Allocator, text: []const u8) Error![]const u8 {
    const out = try allocator.alloc(u8, text.len);
    var start_of_word = true;
    for (text, 0..) |c, i| {
        if (std.ascii.isAlphanumeric(c)) {
            out[i] = if (start_of_word) std.ascii.toUpper(c) else std.ascii.toLower(c);
            start_of_word = false;
        } else {
            out[i] = c;
            start_of_word = true;
        }
    }
    return out;
}

fn capitalize(allocator: std.mem.Allocator, text: []const u8) Error![]const u8 {
    const out = try allocator.alloc(u8, text.len);
    for (text, 0..) |c, i| {
        out[i] = if (i == 0) std.ascii.toUpper(c) else std.ascii.toLower(c);
    }
    return out;
}

fn urlEncode(allocator: std.mem.Allocator, text: []const u8) Error![]const u8 {
    const hex = "0123456789ABCDEF";
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    for (text) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~') {
            try out.append(allocator, c);
        } else {
            try out.appendSlice(allocator, &.{ '%', hex[c >> 4], hex[c & 0x0f] });
        }
    }
    return out.toOwnedSlice(allocator);
}

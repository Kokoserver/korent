//! Abstract Syntax Tree (AST) nodes produced by `parser.zig` and executed by `engine.zig`.
//!
//! Assumption: All string slices inside AST nodes (`expression`, `text`, `name`, etc.)
//! borrow directly from the template `source` string; `source` must outlive the `Document`.

pub const Document = struct {
    props: []const []const u8 = &.{},
    nodes: []const Node = &.{},
    /// Original template byte length, used as an initial output capacity hint on cached renders.
    source_len: usize = 0,
};

pub const Node = union(enum) {
    text: []const u8,
    escaped_at,
    escaped_open_brace,
    escaped_close_brace,
    output: Interpolation,
    raw_output: Interpolation,
    if_block: IfBlock,
    for_block: ForBlock,
    set: Assignment,
    include: Include,
    with_block: WithBlock,
    component: Component,
    slot: Slot,
    named_slot: NamedSlot,
    raw_block: []const u8,
};

pub const Interpolation = struct {
    expression: []const u8,
};

pub const IfBlock = struct {
    branches: []const IfBranch,
    else_body: []const Node = &.{},
};

pub const IfBranch = struct {
    condition: []const u8,
    body: []const Node,
};

pub const ForBlock = struct {
    name: []const u8,
    key_name: ?[]const u8 = null,
    iterable: []const u8,
    body: []const Node,
    empty_body: []const Node = &.{},
};

pub const Assignment = struct {
    name: []const u8,
    expression: []const u8,
};

pub const Include = struct {
    path_expression: []const u8,
};

pub const WithBlock = struct {
    assignments: []const Assignment,
    body: []const Node,
};

pub const Attribute = struct {
    name: []const u8,
    expression: ?[]const u8 = null,
    literal: ?[]const u8 = null,
};

pub const Component = struct {
    name: []const u8,
    attributes: []const Attribute,
    children: []const Node = &.{},
    self_closing: bool = false,
};

pub const Slot = struct {
    name: []const u8 = "default",
    fallback: []const Node = &.{},
};

pub const NamedSlot = struct {
    name: []const u8,
    children: []const Node,
};

//! Kora: Korent's built-in HTML template engine (`korent.kora` / `ctx.render(...)`).
//!
//! Supported features:
//!   - Variables & HTML auto-escaping: `{{ user.name }}`, `{{ items[0] }}`, `{{ html | safe }}`
//!   - Comments & whitespace trimming: `{# comment #}`, `{{- expr -}}`, `{%- tag -%}`
//!   - Conditionals: `{% if %}`, `{% elif %}`, `{% else %}`, `{% endif %}`
//!   - Loops: `{% for item in items %}` (and `{% for k, v in obj %}`), `{% else %}`, `loop.index`/`first`/`last`/`length`
//!   - Template inheritance: `{% extends "base.html" %}`, `{% block name %}`, `{{ super() }}`
//!   - Partials: `{% include "partial.html" [ignore missing] [with { ... }] [only] %}`
//!   - Reusable components & macros: `{% macro %}`, `{% call %}` / `{{ caller() }}`, `{% import ... as ns %}`, `{% from ... import ... %}`
//!   - Local variables & raw blocks: `{% set x = expr %}`, `{% with x = expr %}...{% endwith %}`, `{% raw %}...{% endraw %}`
//!   - Built-in filters: `title`, `capitalize`, `lower`, `upper`, `trim`, `urlencode`, `escape`/`e`, `safe`,
//!     `default`/`d`, `length`/`count`, `join`, `replace`, `truncate`, `first`, `last`, `reverse`, `abs`, `int`, `string`, `json`

const std = @import("std");
const val_mod = @import("value.zig");
const expr_mod = @import("expr.zig");

pub const Value = val_mod.Value;
pub const Field = val_mod.Field;
pub const CallArgs = expr_mod.CallArgs;
pub const Error = expr_mod.Error;

/// Custom Zig helper function callable from any Kora template (e.g. `{{ money(price) }}`, `{{ asset('app.css') }}`).
pub const HelperFn = *const fn (allocator: std.mem.Allocator, args: CallArgs) Error!Value;

pub const Helper = struct {
    name: []const u8,
    func: HelperFn,
};

/// Arena-backed builder passed to `TemplatesConfig.context` functions so they can inject
/// default template variables (strings, numbers, structs, slices, etc.) automatically on every render.
pub const TemplateContext = struct {
    allocator: std.mem.Allocator,
    fields: std.ArrayList(Field) = .empty,

    pub fn init(allocator: std.mem.Allocator) TemplateContext {
        return .{ .allocator = allocator };
    }

    /// Attaches any Zig value under `key` (automatically strips `pub const hidden` fields on structs).
    pub fn set(self: *TemplateContext, key: []const u8, value: anytype) std.mem.Allocator.Error!void {
        try self.fields.append(self.allocator, .{
            .key = key,
            .value = try Value.fromPublic(self.allocator, value),
        });
    }

    /// Attaches a pre-built `Value` directly under `key`.
    pub fn setRaw(self: *TemplateContext, key: []const u8, value: Value) std.mem.Allocator.Error!void {
        try self.fields.append(self.allocator, .{
            .key = key,
            .value = value,
        });
    }

    pub fn items(self: *const TemplateContext) []const Field {
        return self.fields.items;
    }
};

pub const EmbeddedTemplate = struct {
    name: []const u8,
    source: []const u8,
};

pub const max_depth: usize = 32;

/// Template registry supporting one or more filesystem directories (with path-traversal protection),
/// optional in-memory (`@embedFile`) templates, app-wide `globals`, and custom Zig `helpers`.
pub const Engine = struct {
    allocator: std.mem.Allocator,
    io: ?std.Io = null,
    dir: ?[]const u8 = null,
    dirs: []const []const u8 = &.{},
    embedded: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// Named routes (`name -> path pattern`, e.g. `"users.show" -> "/users/:user_id"`) used by `url_for(...)`.
    routes: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// Default template globals automatically available in every template (overridable per render).
    globals: std.StringHashMapUnmanaged(Value) = .empty,
    /// Custom Zig helper functions callable from any template expression.
    helpers: std.StringHashMapUnmanaged(HelperFn) = .empty,
    owned_route_bufs: std.ArrayList([]const u8) = .empty,

    /// Creates an in-memory template engine (ideal with `@embedFile`).
    pub fn init(allocator: std.mem.Allocator) Engine {
        return .{ .allocator = allocator };
    }

    /// Creates a filesystem-backed template engine rooted at `dir`.
    pub fn initDir(io: std.Io, allocator: std.mem.Allocator, dir: []const u8) Engine {
        return .{ .allocator = allocator, .io = io, .dir = dir };
    }

    /// Creates an engine pre-populated with embedded templates (and optional fallback `dir`).
    pub fn initEmbedded(
        allocator: std.mem.Allocator,
        templates: []const EmbeddedTemplate,
    ) std.mem.Allocator.Error!Engine {
        var eng = Engine.init(allocator);
        errdefer eng.deinit();
        for (templates) |t| {
            try eng.addTemplate(t.name, t.source);
        }
        return eng;
    }

    pub fn deinit(self: *Engine) void {
        self.embedded.deinit(self.allocator);
        self.routes.deinit(self.allocator);
        self.globals.deinit(self.allocator);
        self.helpers.deinit(self.allocator);
        for (self.owned_route_bufs.items) |buf| self.allocator.free(buf);
        self.owned_route_bufs.deinit(self.allocator);
    }

    /// Registers a default global variable available in every rendered template.
    pub fn addGlobal(self: *Engine, key: []const u8, value: Value) std.mem.Allocator.Error!void {
        try self.globals.put(self.allocator, key, value);
    }

    /// Registers a custom Zig helper function callable from any template (e.g. `{{ money(amount) }}`).
    pub fn addHelper(self: *Engine, name: []const u8, func: HelperFn) std.mem.Allocator.Error!void {
        try self.helpers.put(self.allocator, name, func);
    }

    /// Registers an in-memory template by logical name (e.g. `"emails/welcome.html"`).
    pub fn addTemplate(self: *Engine, name: []const u8, source: []const u8) std.mem.Allocator.Error!void {
        try self.embedded.put(self.allocator, name, source);
    }

    /// Registers a named route pattern for `url_for("users.show", user_id=...)` in templates and `ctx.urlFor(...)`.
    pub fn addRoute(self: *Engine, route_name: []const u8, pattern: []const u8) std.mem.Allocator.Error!void {
        const name_copy = try self.allocator.dupe(u8, route_name);
        try self.owned_route_bufs.append(self.allocator, name_copy);
        const pat_copy = try self.allocator.dupe(u8, pattern);
        try self.owned_route_bufs.append(self.allocator, pat_copy);
        try self.routes.put(self.allocator, name_copy, pat_copy);
    }

    /// Resolves a named route into a concrete URL path (substituting `:param` segments and appending extra params as query strings).
    pub fn urlFor(self: *const Engine, out_allocator: std.mem.Allocator, route_name: []const u8, params: anytype) Error![]u8 {
        var arena_state = std.heap.ArenaAllocator.init(out_allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        const pattern = self.routes.get(route_name) orelse return error.RouteNotFound;
        const val = try Value.from(arena, params);
        const fields: []const Field = switch (val) {
            .object => |fs| fs,
            else => &.{},
        };
        const resolved = try buildRouteUrl(arena, pattern, fields);
        return out_allocator.dupe(u8, resolved);
    }

    /// Renders a named template with `context` and returns a buffer owned by `self.allocator`.
    pub fn render(self: *const Engine, name: []const u8, context: anytype) Error![]u8 {
        return self.renderWithAllocator(self.allocator, name, context);
    }

    /// Renders a named template with `context` and returns a buffer owned by `out_allocator`.
    pub fn renderWithAllocator(self: *const Engine, out_allocator: std.mem.Allocator, name: []const u8, context: anytype) Error![]u8 {
        return self.renderWithDefaults(out_allocator, name, &.{}, context);
    }

    /// Renders a named template with automatic default globals (e.g. `user`, `is_authenticated`, `request`)
    /// that explicit fields in `context` can override.
    pub fn renderWithDefaults(
        self: *const Engine,
        out_allocator: std.mem.Allocator,
        name: []const u8,
        defaults: []const Field,
        context: anytype,
    ) Error![]u8 {
        var arena_state = std.heap.ArenaAllocator.init(out_allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        const source = try self.loadSource(arena, name);
        return self.renderSourceInto(arena, out_allocator, source, defaults, context);
    }

    /// Renders an inline template `source` with full access to `extends`/`include`/`import` from this engine.
    pub fn renderString(self: *const Engine, source: []const u8, context: anytype) Error![]u8 {
        return self.renderStringWithAllocator(self.allocator, source, context);
    }

    pub fn renderStringWithAllocator(self: *const Engine, out_allocator: std.mem.Allocator, source: []const u8, context: anytype) Error![]u8 {
        var arena_state = std.heap.ArenaAllocator.init(out_allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        return self.renderSourceInto(arena, out_allocator, source, &.{}, context);
    }

    fn renderSourceInto(
        self: *const Engine,
        arena: std.mem.Allocator,
        out_allocator: std.mem.Allocator,
        source: []const u8,
        defaults: []const Field,
        context: anytype,
    ) Error![]u8 {
        const root_val = try Value.from(arena, context);
        var state = try RenderState.init(arena, self, defaults, root_val);

        var out: std.ArrayList(u8) = .empty;
        try state.renderDocument(source, &out);
        return out_allocator.dupe(u8, out.items);
    }

    fn loadSource(self: *const Engine, arena: std.mem.Allocator, name: []const u8) Error![]const u8 {
        try validateTemplateName(name);
        if (self.embedded.get(name)) |src| return src;

        const io = self.io orelse return error.TemplateNotFound;
        if (self.dir) |root_dir| {
            const full_path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ std.mem.trimEnd(u8, root_dir, "/\\"), name });
            if (std.Io.Dir.cwd().readFileAlloc(io, full_path, arena, .limited(4 * 1024 * 1024))) |data| {
                return data;
            } else |_| {}
        }
        for (self.dirs) |root_dir| {
            const full_path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ std.mem.trimEnd(u8, root_dir, "/\\"), name });
            if (std.Io.Dir.cwd().readFileAlloc(io, full_path, arena, .limited(4 * 1024 * 1024))) |data| {
                return data;
            } else |_| {}
        }
        return error.TemplateNotFound;
    }
};

/// One-shot template renderer (drop-in compatible with standalone `template.render(allocator, source, ctx)`).
pub fn render(allocator: std.mem.Allocator, source: []const u8, context: anytype) Error![]u8 {
    const engine = Engine.init(allocator);
    return engine.renderStringWithAllocator(allocator, source, context);
}

fn validateTemplateName(name: []const u8) Error!void {
    if (name.len == 0) return error.InvalidTemplateName;
    if (name[0] == '/' or name[0] == '\\') return error.InvalidTemplateName;
    if (std.mem.indexOf(u8, name, "..") != null) return error.InvalidTemplateName;
    if (std.mem.indexOfScalar(u8, name, '\\') != null) return error.InvalidTemplateName;
    if (std.mem.indexOfScalar(u8, name, ':') != null) return error.InvalidTemplateName;
    for (name) |c| {
        if (c < 0x20 or c == 0x7f) return error.InvalidTemplateName;
    }
}

// ============================================================================
// Internal Render State
// ============================================================================

const Scope = struct {
    vars: std.StringHashMapUnmanaged(Value) = .empty,
    /// When `true` (e.g. `{% include ... only %}` or macro body), variable lookup stops here.
    isolated: bool = false,
};

const MacroParam = struct {
    name: []const u8,
    default_expr: ?[]const u8 = null,
};

const MacroDef = struct {
    name: []const u8,
    params: []const MacroParam,
    body: []const u8,
};

const BlockEntry = struct {
    body: []const u8,
    parent: ?*const BlockEntry = null,
};

const CallerFrame = struct {
    body: []const u8,
};

const TagKind = enum { output, statement, comment };

const FoundTag = struct {
    kind: TagKind,
    start: usize,
    next: usize,
    content: []const u8,
    trim_left: bool,
    trim_right: bool,
};

const Stop = union(enum) {
    eof,
    endif,
    else_tag,
    elif: []const u8,
    endfor,
    endblock,
    endmacro,
    endcall,
    endwith,
};

const RenderState = struct {
    arena: std.mem.Allocator,
    engine: *const Engine,
    scopes: std.ArrayList(Scope) = .empty,
    macros: std.StringHashMapUnmanaged(MacroDef) = .empty,
    namespaces: std.StringHashMapUnmanaged(std.StringHashMapUnmanaged(MacroDef)) = .empty,
    blocks: std.StringHashMapUnmanaged(*const BlockEntry) = .empty,
    super_stack: std.ArrayList(?*const BlockEntry) = .empty,
    caller_stack: std.ArrayList(CallerFrame) = .empty,
    depth: usize = 0,

    fn init(arena: std.mem.Allocator, engine: *const Engine, defaults: []const Field, root_val: Value) Error!RenderState {
        var state = RenderState{ .arena = arena, .engine = engine };
        var root_scope = Scope{ .isolated = true };
        // 1. App-wide globals from Engine/TemplatesConfig
        var git = engine.globals.iterator();
        while (git.next()) |kv| {
            try root_scope.vars.put(arena, kv.key_ptr.*, kv.value_ptr.*);
        }
        // 2. Per-request defaults (user, is_authenticated, request)
        for (defaults) |f| {
            try root_scope.vars.put(arena, f.key, f.value);
        }
        // 3. Explicit per-render context (highest precedence)
        switch (root_val) {
            .object => |fields| {
                for (fields) |f| {
                    try root_scope.vars.put(arena, f.key, f.value);
                }
            },
            else => {},
        }
        try state.scopes.append(arena, root_scope);
        return state;
    }

    fn evalEnv(self: *RenderState) expr_mod.EvalEnv {
        return .{
            .allocator = self.arena,
            .ctx_ptr = @ptrCast(self),
            .resolve_var = resolveVarCb,
            .call_fn = callFnCb,
        };
    }

    fn resolveVarCb(ptr: *anyopaque, name: []const u8) ?Value {
        const self: *RenderState = @ptrCast(@alignCast(ptr));
        return self.lookupVar(name);
    }

    fn callFnCb(ptr: *anyopaque, namespace: ?[]const u8, name: []const u8, args: expr_mod.CallArgs) Error!Value {
        const self: *RenderState = @ptrCast(@alignCast(ptr));
        return self.invokeFunction(namespace, name, args);
    }

    fn lookupVar(self: *const RenderState, name: []const u8) ?Value {
        var i: usize = self.scopes.items.len;
        while (i > 0) {
            i -= 1;
            const scope = &self.scopes.items[i];
            if (scope.vars.get(name)) |v| return v;
            if (scope.isolated) break;
        }
        return null;
    }

    fn setVar(self: *RenderState, name: []const u8, value: Value) Error!void {
        const top = &self.scopes.items[self.scopes.items.len - 1];
        try top.vars.put(self.arena, name, value);
    }

    fn pushScope(self: *RenderState, isolated: bool) Error!void {
        try self.scopes.append(self.arena, .{ .isolated = isolated });
    }

    fn popScope(self: *RenderState) void {
        _ = self.scopes.pop();
    }

    fn renderDocument(self: *RenderState, source: []const u8, out: *std.ArrayList(u8)) Error!void {
        if (self.depth >= max_depth) return error.MaxTemplateDepthExceeded;
        self.depth += 1;
        defer self.depth -= 1;

        if (try self.extractExtends(source)) |parent_name| {
            // Collect child template's blocks, imports, macros, and top-level `set` declarations.
            try self.collectChildDeclarations(source);
            const parent_src = try self.engine.loadSource(self.arena, parent_name);
            return self.renderDocument(parent_src, out);
        }

        var pos: usize = 0;
        const stop = try self.renderNodes(source, &pos, out, true, false);
        switch (stop) {
            .eof => {},
            else => return error.UnexpectedTag,
        }
    }

    fn extractExtends(self: *RenderState, source: []const u8) Error!?[]const u8 {
        var pos: usize = 0;
        while (pos < source.len) {
            const tag = findNextTag(source, pos) orelse return null;
            const before = std.mem.trim(u8, source[pos..tag.start], " \t\r\n");
            if (before.len > 0) return null;
            pos = tag.next;
            if (tag.kind == .comment) continue;
            if (tag.kind != .statement) return null;
            const stmt = std.mem.trim(u8, tag.content, " \t\r\n");
            if (std.mem.startsWith(u8, stmt, "extends ")) {
                const expr_src = std.mem.trim(u8, stmt["extends ".len..], " \t\r\n");
                const val = try expr_mod.evaluate(self.evalEnv(), expr_src);
                return val.rawString() orelse return error.InvalidExpression;
            }
            return null;
        }
        return null;
    }

    /// Scans a child template that uses `{% extends %}` and registers its `{% block %}` overrides,
    /// `{% macro %}`, `{% import %}`, `{% from ... import %}`, and top-level `{% set %}` statements.
    fn collectChildDeclarations(self: *RenderState, source: []const u8) Error!void {
        var pos: usize = 0;
        while (pos < source.len) {
            const tag = findNextTag(source, pos) orelse break;
            pos = tag.next;
            if (tag.kind != .statement) continue;

            const stmt = std.mem.trim(u8, tag.content, " \t\r\n");
            if (std.mem.startsWith(u8, stmt, "extends ")) continue;
            if (std.mem.startsWith(u8, stmt, "block ")) {
                const block_name = std.mem.trim(u8, stmt["block ".len..], " \t\r\n");
                if (block_name.len == 0) return error.InvalidExpression;
                const body = try extractBlockBody(source, &pos, "block", "endblock", error.UnclosedBlock);
                try self.registerBlockOverride(block_name, body);
            } else if (std.mem.startsWith(u8, stmt, "macro ")) {
                try self.handleMacroDef(source, &pos, std.mem.trim(u8, stmt["macro ".len..], " \t\r\n"), tag.trim_right);
            } else if (std.mem.startsWith(u8, stmt, "import ")) {
                try self.handleImport(std.mem.trim(u8, stmt["import ".len..], " \t\r\n"));
            } else if (std.mem.startsWith(u8, stmt, "from ")) {
                try self.handleFromImport(std.mem.trim(u8, stmt["from ".len..], " \t\r\n"));
            } else if (std.mem.startsWith(u8, stmt, "set ")) {
                try self.handleSet(std.mem.trim(u8, stmt["set ".len..], " \t\r\n"));
            }
        }
    }

    fn registerBlockOverride(self: *RenderState, name: []const u8, body: []const u8) Error!void {
        // Child overrides are collected first (child -> parent -> grandparent).
        // When an ancestor defines the same block, it becomes the `.parent` at the tail of the chain.
        const entry = try self.arena.create(BlockEntry);
        entry.* = .{ .body = body, .parent = null };

        if (self.blocks.get(name)) |existing_head| {
            var cur: *BlockEntry = @constCast(existing_head);
            while (cur.parent) |next| {
                cur = @constCast(next);
            }
            cur.parent = entry;
        } else {
            try self.blocks.put(self.arena, name, entry);
        }
    }

    fn renderNodes(
        self: *RenderState,
        source: []const u8,
        pos: *usize,
        out: *std.ArrayList(u8),
        active: bool,
        allow_stop: bool,
    ) Error!Stop {
        var trim_next_leading = false;

        while (pos.* < source.len) {
            const tag = findNextTag(source, pos.*) orelse {
                if (active) {
                    var literal = source[pos.*..];
                    if (trim_next_leading) literal = std.mem.trimStart(u8, literal, " \t\r\n");
                    try out.appendSlice(self.arena, literal);
                }
                pos.* = source.len;
                return .eof;
            };

            if (active) {
                var literal = source[pos.*..tag.start];
                if (trim_next_leading) literal = std.mem.trimStart(u8, literal, " \t\r\n");
                if (tag.trim_left) literal = std.mem.trimEnd(u8, literal, " \t\r\n");
                try out.appendSlice(self.arena, literal);
            }
            pos.* = tag.next;
            trim_next_leading = tag.trim_right;

            if (tag.kind == .comment) continue;

            if (tag.kind == .output) {
                if (active) {
                    const value = try expr_mod.evaluate(self.evalEnv(), tag.content);
                    try val_mod.appendRendered(self.arena, out, value);
                }
                continue;
            }

            const stmt = std.mem.trim(u8, tag.content, " \t\r\n");
            if (std.mem.startsWith(u8, stmt, "if ")) {
                try self.renderIf(source, pos, out, active, std.mem.trim(u8, stmt["if ".len..], " \t\r\n"));
            } else if (std.mem.startsWith(u8, stmt, "elif ")) {
                if (!allow_stop) return error.UnexpectedTag;
                return .{ .elif = std.mem.trim(u8, stmt["elif ".len..], " \t\r\n") };
            } else if (std.mem.eql(u8, stmt, "else")) {
                if (!allow_stop) return error.UnexpectedTag;
                return .else_tag;
            } else if (std.mem.eql(u8, stmt, "endif")) {
                if (!allow_stop) return error.UnexpectedTag;
                return .endif;
            } else if (std.mem.startsWith(u8, stmt, "for ")) {
                try self.renderFor(source, pos, out, active, std.mem.trim(u8, stmt["for ".len..], " \t\r\n"), tag.trim_right);
            } else if (std.mem.eql(u8, stmt, "endfor")) {
                if (!allow_stop) return error.UnexpectedTag;
                return .endfor;
            } else if (std.mem.startsWith(u8, stmt, "block ")) {
                try self.renderBlock(source, pos, out, active, std.mem.trim(u8, stmt["block ".len..], " \t\r\n"), tag.trim_right);
            } else if (std.mem.eql(u8, stmt, "endblock") or std.mem.startsWith(u8, stmt, "endblock ")) {
                if (!allow_stop) return error.UnexpectedTag;
                return .endblock;
            } else if (std.mem.startsWith(u8, stmt, "include ")) {
                if (active) try self.handleInclude(std.mem.trim(u8, stmt["include ".len..], " \t\r\n"), out);
            } else if (std.mem.startsWith(u8, stmt, "set ")) {
                if (active) try self.handleSet(std.mem.trim(u8, stmt["set ".len..], " \t\r\n"));
            } else if (std.mem.startsWith(u8, stmt, "with ")) {
                try self.renderWith(source, pos, out, active, std.mem.trim(u8, stmt["with ".len..], " \t\r\n"), tag.trim_right);
            } else if (std.mem.eql(u8, stmt, "endwith")) {
                if (!allow_stop) return error.UnexpectedTag;
                return .endwith;
            } else if (std.mem.startsWith(u8, stmt, "macro ")) {
                try self.handleMacroDef(source, pos, std.mem.trim(u8, stmt["macro ".len..], " \t\r\n"), tag.trim_right);
            } else if (std.mem.eql(u8, stmt, "endmacro")) {
                if (!allow_stop) return error.UnexpectedTag;
                return .endmacro;
            } else if (std.mem.startsWith(u8, stmt, "call ")) {
                try self.renderCall(source, pos, out, active, std.mem.trim(u8, stmt["call ".len..], " \t\r\n"), tag.trim_right);
            } else if (std.mem.eql(u8, stmt, "endcall")) {
                if (!allow_stop) return error.UnexpectedTag;
                return .endcall;
            } else if (std.mem.startsWith(u8, stmt, "import ")) {
                if (active) try self.handleImport(std.mem.trim(u8, stmt["import ".len..], " \t\r\n"));
            } else if (std.mem.startsWith(u8, stmt, "from ")) {
                if (active) try self.handleFromImport(std.mem.trim(u8, stmt["from ".len..], " \t\r\n"));
            } else if (std.mem.eql(u8, stmt, "raw")) {
                const raw_body = try extractRawBody(source, pos);
                if (active) try out.appendSlice(self.arena, raw_body);
            } else {
                return error.UnsupportedTag;
            }
        }
        return .eof;
    }

    fn renderIf(
        self: *RenderState,
        source: []const u8,
        pos: *usize,
        out: *std.ArrayList(u8),
        parent_active: bool,
        first_expr: []const u8,
    ) Error!void {
        var taken = false;
        var expression = first_expr;

        while (true) {
            const cond = if (parent_active and !taken)
                try expr_mod.evaluateCondition(self.evalEnv(), expression)
            else
                false;
            const branch_active = !taken and cond;
            if (branch_active) taken = true;

            const stop = try self.renderNodes(source, pos, out, parent_active and branch_active, true);
            switch (stop) {
                .endif => return,
                .elif => |next_expr| expression = next_expr,
                .else_tag => {
                    const else_active = !taken;
                    if (else_active) taken = true;
                    const end = try self.renderNodes(source, pos, out, parent_active and else_active, true);
                    switch (end) {
                        .endif => return,
                        .eof => return error.UnclosedIf,
                        else => return error.UnexpectedTag,
                    }
                },
                .eof => return error.UnclosedIf,
                else => return error.UnexpectedTag,
            }
        }
    }

    fn renderFor(
        self: *RenderState,
        source: []const u8,
        pos: *usize,
        out: *std.ArrayList(u8),
        parent_active: bool,
        header: []const u8,
        trim_open_right: bool,
    ) Error!void {
        const split_idx = std.mem.indexOf(u8, header, " in ") orelse return error.InvalidExpression;
        const target_str = std.mem.trim(u8, header[0..split_idx], " \t");
        const iter_expr = std.mem.trim(u8, header[split_idx + 4 ..], " \t");
        if (target_str.len == 0 or iter_expr.len == 0) return error.InvalidExpression;

        var key_var: ?[]const u8 = null;
        var val_var: []const u8 = target_str;
        if (std.mem.indexOfScalar(u8, target_str, ',')) |comma| {
            key_var = std.mem.trim(u8, target_str[0..comma], " \t");
            val_var = std.mem.trim(u8, target_str[comma + 1 ..], " \t");
        }

        var parts = try splitForBody(source, pos);
        if (trim_open_right) parts.body = std.mem.trimStart(u8, parts.body, " \t\r\n");
        if (!parent_active) return;

        const iterable = try expr_mod.evaluate(self.evalEnv(), iter_expr);
        switch (iterable) {
            .list => |items| {
                if (items.len == 0) {
                    if (parts.else_body) |eb| {
                        var eb_pos: usize = 0;
                        _ = try self.renderNodes(eb, &eb_pos, out, true, false);
                    }
                    return;
                }
                for (items, 0..) |item, i| {
                    try self.pushScope(false);
                    defer self.popScope();

                    if (key_var) |kv| {
                        if (item == .list and item.list.len >= 2) {
                            try self.setVar(kv, item.list[0]);
                            try self.setVar(val_var, item.list[1]);
                        } else {
                            try self.setVar(kv, .{ .integer = @intCast(i) });
                            try self.setVar(val_var, item);
                        }
                    } else {
                        try self.setVar(val_var, item);
                    }
                    try self.setVar("loop", try makeLoopObject(self.arena, i, items.len));

                    var body_pos: usize = 0;
                    _ = try self.renderNodes(parts.body, &body_pos, out, true, false);
                }
            },
            .object => |fields| {
                if (fields.len == 0) {
                    if (parts.else_body) |eb| {
                        var eb_pos: usize = 0;
                        _ = try self.renderNodes(eb, &eb_pos, out, true, false);
                    }
                    return;
                }
                for (fields, 0..) |f, i| {
                    try self.pushScope(false);
                    defer self.popScope();

                    if (key_var) |kv| {
                        try self.setVar(kv, .{ .string = f.key });
                        try self.setVar(val_var, f.value);
                    } else {
                        try self.setVar(val_var, .{ .string = f.key });
                    }
                    try self.setVar("loop", try makeLoopObject(self.arena, i, fields.len));

                    var body_pos: usize = 0;
                    _ = try self.renderNodes(parts.body, &body_pos, out, true, false);
                }
            },
            else => {
                if (parts.else_body) |eb| {
                    var eb_pos: usize = 0;
                    _ = try self.renderNodes(eb, &eb_pos, out, true, false);
                }
            },
        }
    }

    fn renderBlock(
        self: *RenderState,
        source: []const u8,
        pos: *usize,
        out: *std.ArrayList(u8),
        parent_active: bool,
        block_name: []const u8,
        trim_open_right: bool,
    ) Error!void {
        if (block_name.len == 0) return error.InvalidExpression;
        var base_body = try extractBlockBody(source, pos, "block", "endblock", error.UnclosedBlock);
        if (trim_open_right) base_body = std.mem.trimStart(u8, base_body, " \t\r\n");
        if (!parent_active) return;

        const base_entry = try self.arena.create(BlockEntry);
        base_entry.* = .{ .body = base_body, .parent = null };

        if (self.blocks.get(block_name)) |override_head| {
            // Attach base block at the tail of the override chain so `super()` works at every level.
            var cur: *BlockEntry = @constCast(override_head);
            while (cur.parent) |next| {
                cur = @constCast(next);
            }
            cur.parent = base_entry;

            try self.super_stack.append(self.arena, override_head.parent);
            defer _ = self.super_stack.pop();

            var body_pos: usize = 0;
            _ = try self.renderNodes(override_head.body, &body_pos, out, true, false);
        } else {
            try self.super_stack.append(self.arena, null);
            defer _ = self.super_stack.pop();

            var body_pos: usize = 0;
            _ = try self.renderNodes(base_body, &body_pos, out, true, false);
        }
    }

    fn handleInclude(self: *RenderState, raw_args: []const u8, out: *std.ArrayList(u8)) Error!void {
        if (self.depth >= max_depth) return error.MaxTemplateDepthExceeded;

        // Parse: "path.html" [ignore missing] [with { ... }] [only]
        var rest = std.mem.trim(u8, raw_args, " \t\r\n");
        var only = false;
        if (std.mem.endsWith(u8, rest, " only")) {
            only = true;
            rest = std.mem.trimEnd(u8, rest[0 .. rest.len - " only".len], " \t");
        }

        var with_expr: ?[]const u8 = null;
        if (std.mem.indexOf(u8, rest, " with ")) |w_idx| {
            with_expr = std.mem.trim(u8, rest[w_idx + " with ".len ..], " \t");
            rest = std.mem.trimEnd(u8, rest[0..w_idx], " \t");
        }

        var ignore_missing = false;
        if (std.mem.endsWith(u8, rest, " ignore missing")) {
            ignore_missing = true;
            rest = std.mem.trimEnd(u8, rest[0 .. rest.len - " ignore missing".len], " \t");
        }

        const name_val = try expr_mod.evaluate(self.evalEnv(), rest);
        const tmpl_name = name_val.rawString() orelse return error.InvalidExpression;

        const inc_source = self.engine.loadSource(self.arena, tmpl_name) catch |err| {
            if (err == error.TemplateNotFound and ignore_missing) return;
            return err;
        };

        var extra_ctx: ?Value = null;
        if (with_expr) |we| {
            extra_ctx = try expr_mod.evaluate(self.evalEnv(), we);
        }

        try self.pushScope(only);
        defer self.popScope();

        if (extra_ctx) |ec| {
            switch (ec) {
                .object => |fields| {
                    for (fields) |f| try self.setVar(f.key, f.value);
                },
                else => return error.InvalidExpression,
            }
        }

        try self.renderDocument(inc_source, out);
    }

    fn handleSet(self: *RenderState, stmt: []const u8) Error!void {
        const eq = std.mem.indexOfScalar(u8, stmt, '=') orelse return error.InvalidExpression;
        const name = std.mem.trim(u8, stmt[0..eq], " \t");
        const val_expr = std.mem.trim(u8, stmt[eq + 1 ..], " \t");
        if (name.len == 0 or val_expr.len == 0) return error.InvalidExpression;
        const val = try expr_mod.evaluate(self.evalEnv(), val_expr);
        try self.setVar(name, val);
    }

    fn renderWith(
        self: *RenderState,
        source: []const u8,
        pos: *usize,
        out: *std.ArrayList(u8),
        parent_active: bool,
        assignments: []const u8,
        trim_open_right: bool,
    ) Error!void {
        var body = try extractBlockBody(source, pos, "with", "endwith", error.UnclosedWith);
        if (trim_open_right) body = std.mem.trimStart(u8, body, " \t\r\n");
        if (!parent_active) return;

        try self.pushScope(false);
        defer self.popScope();

        var it = splitTopLevelCommas(assignments);
        while (it.next()) |assign| {
            const trimmed = std.mem.trim(u8, assign, " \t");
            if (trimmed.len > 0) try self.handleSet(trimmed);
        }

        var body_pos: usize = 0;
        _ = try self.renderNodes(body, &body_pos, out, true, false);
    }

    fn handleMacroDef(self: *RenderState, source: []const u8, pos: *usize, sig: []const u8, trim_open_right: bool) Error!void {
        var body = try extractBlockBody(source, pos, "macro", "endmacro", error.UnclosedMacro);
        if (trim_open_right) body = std.mem.trimStart(u8, body, " \t\r\n");
        const macro = try parseMacroSignature(self.arena, sig, body);
        try self.macros.put(self.arena, macro.name, macro);
    }

    fn renderCall(
        self: *RenderState,
        source: []const u8,
        pos: *usize,
        out: *std.ArrayList(u8),
        parent_active: bool,
        call_expr: []const u8,
        trim_open_right: bool,
    ) Error!void {
        var slot_body = try extractBlockBody(source, pos, "call", "endcall", error.UnclosedCall);
        if (trim_open_right) slot_body = std.mem.trimStart(u8, slot_body, " \t\r\n");
        if (!parent_active) return;

        const target = try expr_mod.parseCallTargetAndArgs(self.evalEnv(), call_expr);
        try self.caller_stack.append(self.arena, .{ .body = slot_body });
        defer _ = self.caller_stack.pop();

        const res = try self.invokeFunction(target.namespace, target.name, target.args);
        try val_mod.appendRendered(self.arena, out, res);
    }

    fn handleImport(self: *RenderState, stmt: []const u8) Error!void {
        // `{% import "components/ui.html" as ui %}`
        const as_idx = std.mem.indexOf(u8, stmt, " as ") orelse return error.InvalidExpression;
        const path_expr = std.mem.trim(u8, stmt[0..as_idx], " \t");
        const alias = std.mem.trim(u8, stmt[as_idx + 4 ..], " \t");
        if (alias.len == 0) return error.InvalidExpression;

        const path_val = try expr_mod.evaluate(self.evalEnv(), path_expr);
        const tmpl_name = path_val.rawString() orelse return error.InvalidExpression;
        const mod_src = try self.engine.loadSource(self.arena, tmpl_name);

        const mod_macros = try extractAllMacros(self.arena, mod_src);
        try self.namespaces.put(self.arena, alias, mod_macros);
    }

    fn handleFromImport(self: *RenderState, stmt: []const u8) Error!void {
        // `{% from "components/ui.html" import button, badge as tag %}`
        const imp_idx = std.mem.indexOf(u8, stmt, " import ") orelse return error.InvalidExpression;
        const path_expr = std.mem.trim(u8, stmt[0..imp_idx], " \t");
        const list_str = std.mem.trim(u8, stmt[imp_idx + " import ".len ..], " \t");

        const path_val = try expr_mod.evaluate(self.evalEnv(), path_expr);
        const tmpl_name = path_val.rawString() orelse return error.InvalidExpression;
        const mod_src = try self.engine.loadSource(self.arena, tmpl_name);

        const mod_macros = try extractAllMacros(self.arena, mod_src);
        var it = std.mem.splitScalar(u8, list_str, ',');
        while (it.next()) |raw_item| {
            const item = std.mem.trim(u8, raw_item, " \t");
            if (item.len == 0) continue;
            var orig_name = item;
            var local_name = item;
            if (std.mem.indexOf(u8, item, " as ")) |as_idx| {
                orig_name = std.mem.trim(u8, item[0..as_idx], " \t");
                local_name = std.mem.trim(u8, item[as_idx + 4 ..], " \t");
            }
            const macro = mod_macros.get(orig_name) orelse return error.InvalidExpression;
            try self.macros.put(self.arena, local_name, macro);
        }
    }

    fn invokeFunction(self: *RenderState, namespace: ?[]const u8, name: []const u8, args: expr_mod.CallArgs) Error!Value {
        if (namespace == null) {
            if (std.mem.eql(u8, name, "super")) {
                if (self.super_stack.items.len == 0) return .{ .safe_string = "" };
                const parent_entry = self.super_stack.items[self.super_stack.items.len - 1] orelse return .{ .safe_string = "" };
                try self.super_stack.append(self.arena, parent_entry.parent);
                defer _ = self.super_stack.pop();

                var buf: std.ArrayList(u8) = .empty;
                var pos: usize = 0;
                _ = try self.renderNodes(parent_entry.body, &pos, &buf, true, false);
                return .{ .safe_string = try buf.toOwnedSlice(self.arena) };
            }
            if (std.mem.eql(u8, name, "caller")) {
                if (self.caller_stack.items.len == 0) return .{ .safe_string = "" };
                const frame = self.caller_stack.items[self.caller_stack.items.len - 1];
                // Temporarily pop the isolated macro scope so caller body sees caller's lexical scope.
                const saved_macro_scope = self.scopes.pop().?;
                defer self.scopes.append(self.arena, saved_macro_scope) catch {};

                var buf: std.ArrayList(u8) = .empty;
                var pos: usize = 0;
                _ = try self.renderNodes(frame.body, &pos, &buf, true, false);
                return .{ .safe_string = try buf.toOwnedSlice(self.arena) };
            }
            if (std.mem.eql(u8, name, "range")) {
                return evalRange(self.arena, args);
            }
            if (std.mem.eql(u8, name, "url_for")) {
                if (args.positional.len == 0) return error.InvalidExpression;
                const route_name = args.positional[0].rawString() orelse return error.InvalidExpression;
                const pattern = self.engine.routes.get(route_name) orelse return error.RouteNotFound;
                const fields = try self.arena.alloc(Field, args.kwargs.len);
                for (args.kwargs, 0..) |kw, i| {
                    fields[i] = .{ .key = kw.name, .value = kw.value };
                }
                const resolved = try buildRouteUrl(self.arena, pattern, fields);
                return .{ .string = resolved };
            }
            if (self.engine.helpers.get(name)) |helper_fn| {
                return helper_fn(self.arena, args);
            }
        }

        const macro: MacroDef = if (namespace) |ns| blk: {
            const ns_map = self.namespaces.get(ns) orelse return error.InvalidExpression;
            break :blk ns_map.get(name) orelse return error.InvalidExpression;
        } else self.macros.get(name) orelse return error.InvalidExpression;

        if (self.depth >= max_depth) return error.MaxTemplateDepthExceeded;
        self.depth += 1;
        defer self.depth -= 1;

        // Evaluate default parameter values before pushing isolated macro scope.
        var bound = try self.arena.alloc(Field, macro.params.len);
        for (macro.params, 0..) |param, i| {
            var val: Value = .null;
            if (i < args.positional.len) {
                val = args.positional[i];
            } else {
                var found_kw = false;
                for (args.kwargs) |kw| {
                    if (std.mem.eql(u8, kw.name, param.name)) {
                        val = kw.value;
                        found_kw = true;
                        break;
                    }
                }
                if (!found_kw) {
                    if (param.default_expr) |def_expr| {
                        val = try expr_mod.evaluate(self.evalEnv(), def_expr);
                    }
                }
            }
            bound[i] = .{ .key = param.name, .value = val };
        }

        try self.pushScope(true);
        defer self.popScope();

        for (bound) |b| try self.setVar(b.key, b.value);

        var buf: std.ArrayList(u8) = .empty;
        var pos: usize = 0;
        _ = try self.renderNodes(macro.body, &pos, &buf, true, false);
        return .{ .safe_string = try buf.toOwnedSlice(self.arena) };
    }
};

// ============================================================================
// Scanning & Parsing Helpers
// ============================================================================

fn findNextTag(source: []const u8, from: usize) ?FoundTag {
    const out_pos = std.mem.indexOfPos(u8, source, from, "{{");
    const stmt_pos = std.mem.indexOfPos(u8, source, from, "{%");
    const cmt_pos = std.mem.indexOfPos(u8, source, from, "{#");

    var best_start: ?usize = null;
    var kind: TagKind = .output;

    if (out_pos) |p| {
        best_start = p;
        kind = .output;
    }
    if (stmt_pos) |p| {
        if (best_start == null or p < best_start.?) {
            best_start = p;
            kind = .statement;
        }
    }
    if (cmt_pos) |p| {
        if (best_start == null or p < best_start.?) {
            best_start = p;
            kind = .comment;
        }
    }

    const start = best_start orelse return null;
    const close_delim = switch (kind) {
        .output => "}}",
        .statement => "%}",
        .comment => "#}",
    };

    const close = findClosingDelimiter(source, start + 2, close_delim, kind != .comment) orelse return null;

    var inner_start = start + 2;
    var trim_left = false;
    if (inner_start < close and source[inner_start] == '-') {
        trim_left = true;
        inner_start += 1;
    }

    var inner_end = close;
    var trim_right = false;
    if (inner_end > inner_start and source[inner_end - 1] == '-') {
        trim_right = true;
        inner_end -= 1;
    }

    return .{
        .kind = kind,
        .start = start,
        .next = close + 2,
        .content = source[inner_start..inner_end],
        .trim_left = trim_left,
        .trim_right = trim_right,
    };
}

/// Finds `delim` while ignoring occurrences inside single- or double-quoted strings.
fn findClosingDelimiter(source: []const u8, from: usize, delim: []const u8, respect_quotes: bool) ?usize {
    var i = from;
    var in_quote: u8 = 0;
    while (i + delim.len <= source.len) {
        const c = source[i];
        if (respect_quotes) {
            if (in_quote != 0) {
                if (c == '\\' and i + 1 < source.len) {
                    i += 2;
                    continue;
                }
                if (c == in_quote) in_quote = 0;
                i += 1;
                continue;
            }
            if (c == '\'' or c == '"') {
                in_quote = c;
                i += 1;
                continue;
            }
        }
        if (std.mem.eql(u8, source[i .. i + delim.len], delim)) return i;
        i += 1;
    }
    return null;
}

fn extractBlockBody(
    source: []const u8,
    pos: *usize,
    open_kw: []const u8,
    close_kw: []const u8,
    unclosed_err: Error,
) Error![]const u8 {
    const start = pos.*;
    var nesting: usize = 1;
    var cursor = pos.*;

    while (cursor < source.len) {
        const tag = findNextTag(source, cursor) orelse return unclosed_err;
        cursor = tag.next;
        if (tag.kind != .statement) continue;

        const stmt = std.mem.trim(u8, tag.content, " \t\r\n");
        if (std.mem.startsWith(u8, stmt, open_kw) and (stmt.len == open_kw.len or stmt[open_kw.len] == ' ')) {
            nesting += 1;
        } else if (std.mem.eql(u8, stmt, close_kw) or
            (std.mem.startsWith(u8, stmt, close_kw) and stmt.len > close_kw.len and stmt[close_kw.len] == ' '))
        {
            nesting -= 1;
            if (nesting == 0) {
                pos.* = tag.next;
                const raw = source[start..tag.start];
                return if (tag.trim_left) std.mem.trimEnd(u8, raw, " \t\r\n") else raw;
            }
        }
    }
    return unclosed_err;
}

fn splitForBody(source: []const u8, pos: *usize) Error!struct { body: []const u8, else_body: ?[]const u8 } {
    const start = pos.*;
    var nesting: usize = 1;
    var if_nesting: usize = 0;
    var cursor = pos.*;
    var else_start: ?usize = null;
    var else_trim_left = false;
    var else_trim_right = false;
    var body_end: usize = start;

    while (cursor < source.len) {
        const tag = findNextTag(source, cursor) orelse return error.UnclosedFor;
        cursor = tag.next;
        if (tag.kind != .statement) continue;

        const stmt = std.mem.trim(u8, tag.content, " \t\r\n");
        if (std.mem.startsWith(u8, stmt, "for ")) {
            nesting += 1;
        } else if (std.mem.eql(u8, stmt, "endfor")) {
            nesting -= 1;
            if (nesting == 0) {
                pos.* = tag.next;
                if (else_start) |es| {
                    var body = source[start..body_end];
                    if (else_trim_left) body = std.mem.trimEnd(u8, body, " \t\r\n");
                    var eb = source[es..tag.start];
                    if (else_trim_right) eb = std.mem.trimStart(u8, eb, " \t\r\n");
                    if (tag.trim_left) eb = std.mem.trimEnd(u8, eb, " \t\r\n");
                    return .{ .body = body, .else_body = eb };
                }
                var body = source[start..tag.start];
                if (tag.trim_left) body = std.mem.trimEnd(u8, body, " \t\r\n");
                return .{ .body = body, .else_body = null };
            }
        } else if (nesting == 1) {
            if (std.mem.startsWith(u8, stmt, "if ")) {
                if_nesting += 1;
            } else if (std.mem.eql(u8, stmt, "endif") and if_nesting > 0) {
                if_nesting -= 1;
            } else if (std.mem.eql(u8, stmt, "else") and if_nesting == 0 and else_start == null) {
                body_end = tag.start;
                else_start = tag.next;
                else_trim_left = tag.trim_left;
                else_trim_right = tag.trim_right;
            }
        }
    }
    return error.UnclosedFor;
}

fn extractRawBody(source: []const u8, pos: *usize) Error![]const u8 {
    const start = pos.*;
    var cursor = pos.*;
    while (cursor < source.len) {
        const tag = findNextTag(source, cursor) orelse return error.UnclosedRaw;
        cursor = tag.next;
        if (tag.kind == .statement and std.mem.eql(u8, std.mem.trim(u8, tag.content, " \t\r\n"), "endraw")) {
            pos.* = tag.next;
            return source[start..tag.start];
        }
    }
    return error.UnclosedRaw;
}

fn parseMacroSignature(allocator: std.mem.Allocator, sig: []const u8, body: []const u8) Error!MacroDef {
    const lparen = std.mem.indexOfScalar(u8, sig, '(') orelse return error.InvalidExpression;
    const rparen = std.mem.lastIndexOfScalar(u8, sig, ')') orelse return error.InvalidExpression;
    if (rparen <= lparen) return error.InvalidExpression;

    const name = std.mem.trim(u8, sig[0..lparen], " \t");
    if (name.len == 0) return error.InvalidExpression;

    const params_raw = std.mem.trim(u8, sig[lparen + 1 .. rparen], " \t");
    var params: std.ArrayList(MacroParam) = .empty;

    if (params_raw.len > 0) {
        var it = splitTopLevelCommas(params_raw);
        while (it.next()) |raw_p| {
            const p = std.mem.trim(u8, raw_p, " \t");
            if (p.len == 0) continue;
            if (std.mem.indexOfScalar(u8, p, '=')) |eq| {
                try params.append(allocator, .{
                    .name = std.mem.trim(u8, p[0..eq], " \t"),
                    .default_expr = std.mem.trim(u8, p[eq + 1 ..], " \t"),
                });
            } else {
                try params.append(allocator, .{ .name = p, .default_expr = null });
            }
        }
    }

    return .{
        .name = name,
        .params = try params.toOwnedSlice(allocator),
        .body = body,
    };
}

fn extractAllMacros(allocator: std.mem.Allocator, source: []const u8) Error!std.StringHashMapUnmanaged(MacroDef) {
    var map: std.StringHashMapUnmanaged(MacroDef) = .empty;
    var pos: usize = 0;
    while (pos < source.len) {
        const tag = findNextTag(source, pos) orelse break;
        pos = tag.next;
        if (tag.kind != .statement) continue;
        const stmt = std.mem.trim(u8, tag.content, " \t\r\n");
        if (std.mem.startsWith(u8, stmt, "macro ")) {
            var body = try extractBlockBody(source, &pos, "macro", "endmacro", error.UnclosedMacro);
            if (tag.trim_right) body = std.mem.trimStart(u8, body, " \t\r\n");
            const macro = try parseMacroSignature(allocator, std.mem.trim(u8, stmt["macro ".len..], " \t\r\n"), body);
            try map.put(allocator, macro.name, macro);
        }
    }
    return map;
}

fn makeLoopObject(allocator: std.mem.Allocator, idx: usize, len: usize) Error!Value {
    const fields = try allocator.alloc(Field, 7);
    fields[0] = .{ .key = "index", .value = .{ .integer = @intCast(idx + 1) } };
    fields[1] = .{ .key = "index0", .value = .{ .integer = @intCast(idx) } };
    fields[2] = .{ .key = "revindex", .value = .{ .integer = @intCast(len - idx) } };
    fields[3] = .{ .key = "revindex0", .value = .{ .integer = @intCast(len - 1 - idx) } };
    fields[4] = .{ .key = "first", .value = .{ .boolean = idx == 0 } };
    fields[5] = .{ .key = "last", .value = .{ .boolean = idx + 1 == len } };
    fields[6] = .{ .key = "length", .value = .{ .integer = @intCast(len) } };
    return .{ .object = fields };
}

fn evalRange(allocator: std.mem.Allocator, args: expr_mod.CallArgs) Error!Value {
    var start: i64 = 0;
    var stop: i64 = 0;
    var step: i64 = 1;

    if (args.positional.len == 1 and args.positional[0] == .integer) {
        stop = args.positional[0].integer;
    } else if (args.positional.len >= 2 and args.positional[0] == .integer and args.positional[1] == .integer) {
        start = args.positional[0].integer;
        stop = args.positional[1].integer;
        if (args.positional.len >= 3 and args.positional[2] == .integer) {
            step = args.positional[2].integer;
        }
    } else {
        return error.InvalidExpression;
    }
    if (step == 0) return error.InvalidExpression;

    var items: std.ArrayList(Value) = .empty;
    var cur = start;
    var count: usize = 0;
    while ((step > 0 and cur < stop) or (step < 0 and cur > stop)) : (cur += step) {
        if (count >= 10_000) return error.InvalidExpression;
        try items.append(allocator, .{ .integer = cur });
        count += 1;
    }
    return .{ .list = try items.toOwnedSlice(allocator) };
}

const CommaSplitter = struct {
    input: []const u8,
    pos: usize = 0,

    fn next(self: *CommaSplitter) ?[]const u8 {
        if (self.pos > self.input.len) return null;
        if (self.pos == self.input.len) {
            self.pos += 1;
            return null;
        }
        const start = self.pos;
        var depth: usize = 0;
        var in_quote: u8 = 0;
        while (self.pos < self.input.len) : (self.pos += 1) {
            const c = self.input[self.pos];
            if (in_quote != 0) {
                if (c == '\\' and self.pos + 1 < self.input.len) {
                    self.pos += 1;
                    continue;
                }
                if (c == in_quote) in_quote = 0;
                continue;
            }
            if (c == '\'' or c == '"') {
                in_quote = c;
            } else if (c == '(' or c == '[' or c == '{') {
                depth += 1;
            } else if ((c == ')' or c == ']' or c == '}') and depth > 0) {
                depth -= 1;
            } else if (c == ',' and depth == 0) {
                const slice = self.input[start..self.pos];
                self.pos += 1;
                return slice;
            }
        }
        const slice = self.input[start..self.pos];
        self.pos += 1;
        return slice;
    }
};

fn splitTopLevelCommas(input: []const u8) CommaSplitter {
    return .{ .input = input };
}

/// Substitutes `:param` path segments in `pattern` using `params` and appends any
/// remaining key-value pairs as percent-encoded query parameters.
pub fn buildRouteUrl(allocator: std.mem.Allocator, pattern: []const u8, params: []const Field) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var used = try allocator.alloc(bool, params.len);
    @memset(used, false);

    var it = std.mem.splitScalar(u8, pattern, '/');
    var first = true;
    while (it.next()) |seg| {
        if (first) {
            first = false;
            if (seg.len == 0) continue;
        }
        try out.append(allocator, '/');
        if (seg.len > 1 and seg[0] == ':') {
            const pname = seg[1..];
            var found = false;
            for (params, 0..) |p, idx| {
                if (std.mem.eql(u8, p.key, pname)) {
                    const str_val = try p.value.toString(allocator);
                    try appendUrlEncoded(allocator, &out, str_val);
                    used[idx] = true;
                    found = true;
                    break;
                }
            }
            if (!found) return error.MissingRouteParam;
        } else {
            try out.appendSlice(allocator, seg);
        }
    }
    if (out.items.len == 0) try out.append(allocator, '/');

    var has_query = false;
    for (params, 0..) |p, idx| {
        if (used[idx] or p.value == .null) continue;
        try out.append(allocator, if (!has_query) '?' else '&');
        has_query = true;
        try appendUrlEncoded(allocator, &out, p.key);
        try out.append(allocator, '=');
        const str_val = try p.value.toString(allocator);
        try appendUrlEncoded(allocator, &out, str_val);
    }

    return out.toOwnedSlice(allocator);
}

fn appendUrlEncoded(allocator: std.mem.Allocator, out: *std.ArrayList(u8), input: []const u8) std.mem.Allocator.Error!void {
    const hex = "0123456789ABCDEF";
    for (input) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~') {
            try out.append(allocator, c);
        } else {
            try out.appendSlice(allocator, &.{ '%', hex[c >> 4], hex[c & 0x0f] });
        }
    }
}

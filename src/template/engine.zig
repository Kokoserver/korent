//! Kora: Korent's built-in HTML template engine (`korent.kora` / `ctx.render(...)`).
//!
//! Supported features:
//!   - Escaped and raw interpolation: `{ expression }` and `{! expression !}`
//!   - Control flow: `@if (...) { ... }`, `@for (item in items) { ... }`, and lexical `@set`
//!   - Components and slots: `<Card title="...">...</Card>`, `<slot>`, and named template slots
//!   - Template files may be named `.kora`, `.html`, or `.kora.html`; `.html` render/include
//!     names also resolve their `.kora.html` file, and extensionless names try `.kora.html`
//!     then `.kora`
//!   - Strict variables, top-level `@props(...)`, `@include("...")`, and `@* comments *@`
//!   - Literal escapes: `@@` for `@`, `{{` / `}}` for braces, and `@raw { ... }` for literal blocks
//!   - Built-in filters: `title`, `capitalize`, `lower`, `upper`, `trim`, `urlencode`, `escape`/`e`, `safe`,
//!     `default`/`d`, `length`/`count`, `join`, `replace`, `truncate`, `first`, `last`, `reverse`, `abs`, `int`, `string`, `json`
//!
//! Zig 0.17.0 learning references:
//! - `std.heap.ArenaAllocator` & `std.heap.stackFallback`:
//!   https://ziglang.org/documentation/0.17.0/#Memory
//! - `errdefer`: https://ziglang.org/documentation/0.17.0/#errdefer
//! - Function pointers & `*anyopaque` callbacks: https://ziglang.org/documentation/0.17.0/#Pointers
//!
//! Architecture & assumptions:
//! - **Pipeline**: `lexer.zig` -> `parser.zig` -> `ast.zig` -> `engine.zig` (`RenderState`)
//!   + `expr.zig` + `filters.zig` + `value.zig`.
//! - **Thread-safety (freeze-before-serve)**: `Engine` has no internal locks. All
//!   `addTemplate`, `precompile`, `addGlobal`, `addHelper`, and `addRoute` calls must finish
//!   during startup before worker threads invoke `render*` or `urlFor`.
//! - **Borrowed slices**: `addTemplate`, `addGlobal`, and `addHelper` store caller slices
//!   without copying; those slices (e.g. `@embedFile` literals) must outlive `Engine`.
//!   `precompile` loads filesystem sources into `Engine.ast_arena`.
//! - **Memory model**: Each render uses a stack-backed `ArenaAllocator` (`stackFallback(4096, out_allocator)`)
//!   for AST/scope/expression scratch work while writing the rendered HTML directly into an
//!   `out_allocator`-backed `ArrayList` (eliminating a second full-page copy).
//! - **Scoping**: Small scopes (<= 8 bindings, including all `@for` loops) stay inline on the
//!   `Scope` struct without hash-map allocations. `Scope.isolated = true` marks a component
//!   boundary; lookup falls back directly to `defaults` and `Engine.globals` without cloning
//!   them into every scope.

const std = @import("std");
const val_mod = @import("value.zig");
const expr_mod = @import("expr.zig");
const ast_mod = @import("ast.zig");
const parser_mod = @import("parser.zig");
const encoding = @import("../core/encoding.zig");

pub const Value = val_mod.Value;
pub const Field = val_mod.Field;
pub const CallArgs = expr_mod.CallArgs;
pub const Error = expr_mod.Error || parser_mod.Error;

/// Custom Zig helper function callable from any Kora template (e.g. `{ money(price) }`, `{ asset('app.css') }`).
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
    /// Arena owning pre-parsed `ast_mod.Document` nodes for zero-lock cached renders.
    ast_arena: ?*std.heap.ArenaAllocator = null,
    /// Pre-parsed AST documents keyed by template name (populated by `addTemplate` / `precompile`).
    compiled: std.StringHashMapUnmanaged(ast_mod.Document) = .empty,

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
        self.compiled.deinit(self.allocator);
        if (self.ast_arena) |a| {
            a.deinit();
            self.allocator.destroy(a);
        }
        for (self.owned_route_bufs.items) |buf| self.allocator.free(buf);
        self.owned_route_bufs.deinit(self.allocator);
    }

    fn ensureAstArena(self: *Engine) std.mem.Allocator.Error!std.mem.Allocator {
        if (self.ast_arena) |a| return a.allocator();
        const a = try self.allocator.create(std.heap.ArenaAllocator);
        a.* = std.heap.ArenaAllocator.init(self.allocator);
        self.ast_arena = a;
        return a.allocator();
    }

    /// Registers an in-memory template by logical name (e.g. `"emails/welcome.html"`)
    /// and pre-parses its AST so repeated renders skip lexing and parsing entirely.
    pub fn addTemplate(self: *Engine, name: []const u8, source: []const u8) std.mem.Allocator.Error!void {
        try self.embedded.put(self.allocator, name, source);
        // Best-effort precompile: template syntax errors are deferred to render time so tests
        // registering intentionally invalid templates still observe parse errors on render.
        // OutOfMemory is always propagated.
        const ast_alloc = try self.ensureAstArena();
        if (parser_mod.parse(ast_alloc, source)) |doc| {
            try self.compiled.put(self.allocator, name, doc);
        } else |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                _ = self.compiled.remove(name);
            },
        }
    }

    /// Pre-loads and pre-parses a filesystem or embedded template by `name` into the
    /// engine's read-only AST cache for zero-parse production rendering.
    pub fn precompile(self: *Engine, name: []const u8) Error!void {
        const ast_alloc = try self.ensureAstArena();
        const source = try self.loadSource(ast_alloc, name);
        const doc = try parser_mod.parse(ast_alloc, source);
        const key_copy = try ast_alloc.dupe(u8, name);
        try self.compiled.put(self.allocator, key_copy, doc);
    }

    /// Registers a default global variable available in every rendered template.
    pub fn addGlobal(self: *Engine, key: []const u8, value: Value) std.mem.Allocator.Error!void {
        try self.globals.put(self.allocator, key, value);
    }

    /// Registers a custom Zig helper function callable from any template (e.g. `{ money(amount) }`).
    pub fn addHelper(self: *Engine, name: []const u8, func: HelperFn) std.mem.Allocator.Error!void {
        try self.helpers.put(self.allocator, name, func);
    }

    /// Registers a named route pattern for `url_for("users.show", user_id=...)` in templates and `ctx.urlFor(...)`.
    pub fn addRoute(self: *Engine, route_name: []const u8, pattern: []const u8) std.mem.Allocator.Error!void {
        const name_copy = try self.allocator.dupe(u8, route_name);
        errdefer self.allocator.free(name_copy);
        try self.owned_route_bufs.append(self.allocator, name_copy);

        const pat_copy = try self.allocator.dupe(u8, pattern);
        errdefer self.allocator.free(pat_copy);
        try self.owned_route_bufs.append(self.allocator, pat_copy);

        try self.routes.put(self.allocator, name_copy, pat_copy);
    }

    /// Resolves a named route into a concrete URL path (substituting `:param` segments and appending extra params as query strings).
    pub fn urlFor(self: *const Engine, out_allocator: std.mem.Allocator, route_name: []const u8, params: anytype) Error![]u8 {
        var sfa_buf: [1024]u8 = undefined;
        var sfa = std.heap.BufferFirstAllocator.init(&sfa_buf, out_allocator);
        var arena_state = std.heap.ArenaAllocator.init(sfa.allocator());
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
        try validateTemplateName(name);

        var sfa_buf: [4096]u8 = undefined;
        var sfa = std.heap.BufferFirstAllocator.init(&sfa_buf, out_allocator);
        var arena_state = std.heap.ArenaAllocator.init(sfa.allocator());
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        if (self.lookupCompiled(name)) |doc| {
            return self.renderDocumentInto(arena, out_allocator, doc, doc.source_len, defaults, context);
        }
        const source = try self.loadSource(arena, name);
        return self.renderSourceInto(arena, out_allocator, source, defaults, context);
    }

    fn lookupCompiled(self: *const Engine, name: []const u8) ?ast_mod.Document {
        if (self.compiled.get(name)) |doc| return doc;
        if (std.mem.endsWith(u8, name, ".html")) {
            var buf: [256]u8 = undefined;
            const stem = name[0 .. name.len - ".html".len];
            if (std.fmt.bufPrint(&buf, "{s}.kora.html", .{stem})) |alt| {
                if (self.compiled.get(alt)) |doc| return doc;
            } else |_| {}
        }
        const base = std.fs.path.basename(name);
        if (std.mem.indexOfScalar(u8, base, '.') == null) {
            var buf: [256]u8 = undefined;
            inline for (.{ ".kora.html", ".kora" }) |suffix| {
                if (std.fmt.bufPrint(&buf, "{s}{s}", .{ name, suffix })) |alt| {
                    if (self.compiled.get(alt)) |doc| return doc;
                } else |_| {}
            }
        }
        return null;
    }

    fn lookupCompiledComponent(self: *const Engine, name: []const u8) ?ast_mod.Document {
        var buf: [256]u8 = undefined;
        inline for (.{ ".kora", ".kora.html" }) |suffix| {
            if (std.fmt.bufPrint(&buf, "components/{s}{s}", .{ name, suffix })) |path| {
                if (self.compiled.get(path)) |doc| return doc;
            } else |_| {}
        }
        return null;
    }

    fn renderDocumentInto(
        self: *const Engine,
        arena: std.mem.Allocator,
        out_allocator: std.mem.Allocator,
        document: ast_mod.Document,
        initial_cap: usize,
        defaults: []const Field,
        context: anytype,
    ) Error![]u8 {
        const root_val = try Value.from(arena, context);
        var state = try RenderState.init(arena, out_allocator, self, defaults, root_val);

        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(out_allocator);
        try out.ensureTotalCapacity(out_allocator, @max(initial_cap, 256));
        try state.renderParsedDocument(document, &out);
        return out.toOwnedSlice(out_allocator);
    }

    /// Renders an inline template `source` with full access to the engine's components and includes.
    pub fn renderString(self: *const Engine, source: []const u8, context: anytype) Error![]u8 {
        return self.renderStringWithAllocator(self.allocator, source, context);
    }

    pub fn renderStringWithAllocator(self: *const Engine, out_allocator: std.mem.Allocator, source: []const u8, context: anytype) Error![]u8 {
        var sfa_buf: [4096]u8 = undefined;
        var sfa = std.heap.BufferFirstAllocator.init(&sfa_buf, out_allocator);
        var arena_state = std.heap.ArenaAllocator.init(sfa.allocator());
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
        var state = try RenderState.init(arena, out_allocator, self, defaults, root_val);

        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(out_allocator);
        try out.ensureTotalCapacity(out_allocator, @max(source.len, 64));
        try state.renderDocument(source, &out);
        return out.toOwnedSlice(out_allocator);
    }

    /// Loads a template by name, allowing `.kora.html` files to be referenced either by their
    /// full name (`welcome.kora.html`), by an `.html` path (`welcome.html`), or without an
    /// extension (`welcome`). Exact names always win.
    fn loadSource(self: *const Engine, arena: std.mem.Allocator, name: []const u8) Error![]const u8 {
        try validateTemplateName(name);
        if (try self.loadExact(arena, name)) |source| return source;

        if (std.mem.endsWith(u8, name, ".html")) {
            const stem = name[0 .. name.len - ".html".len];
            const alternate = try std.fmt.allocPrint(arena, "{s}.kora.html", .{stem});
            if (try self.loadExact(arena, alternate)) |source| return source;
        }

        const base = std.fs.path.basename(name);
        if (std.mem.indexOfScalar(u8, base, '.') == null) {
            const suffixes = [_][]const u8{ ".kora.html", ".kora" };
            for (suffixes) |suffix| {
                const alternate = try std.fmt.allocPrint(arena, "{s}{s}", .{ name, suffix });
                if (try self.loadExact(arena, alternate)) |source| return source;
            }
        }

        return error.TemplateNotFound;
    }

    fn loadExact(self: *const Engine, arena: std.mem.Allocator, name: []const u8) Error!?[]const u8 {
        if (self.embedded.get(name)) |source| return source;

        const io = self.io orelse return null;
        if (self.dir) |root_dir| {
            if (try readFromDir(io, arena, root_dir, name)) |source| return source;
        }
        for (self.dirs) |root_dir| {
            if (try readFromDir(io, arena, root_dir, name)) |source| return source;
        }
        return null;
    }

    /// Components resolve `components/{Name}.kora` first, then `components/{Name}.kora.html`.
    fn loadComponentSource(self: *const Engine, arena: std.mem.Allocator, name: []const u8) Error![]const u8 {
        const suffixes = [_][]const u8{ ".kora", ".kora.html" };
        for (suffixes) |suffix| {
            const path = try std.fmt.allocPrint(arena, "components/{s}{s}", .{ name, suffix });
            if (try self.loadExact(arena, path)) |source| return source;
        }
        return error.ComponentNotFound;
    }
};

/// One-shot template renderer (drop-in compatible with standalone `template.render(allocator, source, ctx)`).
pub fn render(allocator: std.mem.Allocator, source: []const u8, context: anytype) Error![]u8 {
    const engine = Engine.init(allocator);
    return engine.renderStringWithAllocator(allocator, source, context);
}

fn readFromDir(io: std.Io, arena: std.mem.Allocator, root_dir: []const u8, name: []const u8) Error!?[]const u8 {
    const full_path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ std.mem.trimEnd(u8, root_dir, "/\\"), name });
    if (std.Io.Dir.cwd().readFileAlloc(io, full_path, arena, .limited(4 * 1024 * 1024))) |data| {
        return data;
    } else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    }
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

/// Lexical variable scope with an 8-entry inline fast path so loop/block/small-page
/// scopes never allocate or hash into a `StringHashMapUnmanaged`.
const Scope = struct {
    const inline_cap = 8;

    inline_entries: [inline_cap]Field = undefined,
    inline_len: u8 = 0,
    overflow: std.StringHashMapUnmanaged(Value) = .empty,
    /// When `true` (root or component body), variable lookup stops here before falling
    /// back to `defaults` and `Engine.globals`.
    isolated: bool = false,

    fn get(self: *const Scope, name: []const u8) ?Value {
        for (self.inline_entries[0..self.inline_len]) |entry| {
            if (std.mem.eql(u8, entry.key, name)) return entry.value;
        }
        if (self.overflow.count() > 0) {
            return self.overflow.get(name);
        }
        return null;
    }

    fn contains(self: *const Scope, name: []const u8) bool {
        return self.get(name) != null;
    }

    fn put(self: *Scope, arena: std.mem.Allocator, name: []const u8, value: Value) std.mem.Allocator.Error!void {
        for (self.inline_entries[0..self.inline_len]) |*entry| {
            if (std.mem.eql(u8, entry.key, name)) {
                entry.value = value;
                return;
            }
        }
        if (self.inline_len < inline_cap) {
            self.inline_entries[self.inline_len] = .{ .key = name, .value = value };
            self.inline_len += 1;
            return;
        }
        try self.overflow.put(arena, name, value);
    }

    fn clearRetainingCapacity(self: *Scope) void {
        self.inline_len = 0;
        if (self.overflow.count() > 0) {
            self.overflow.clearRetainingCapacity();
        }
    }
};

const SlotFrame = struct {
    default_nodes: []const ast_mod.Node,
    named_slots: []const ast_mod.NamedSlot,
    caller_scope_len: usize,
};

const RenderState = struct {
    arena: std.mem.Allocator,
    out_allocator: std.mem.Allocator,
    engine: *const Engine,
    defaults: []const Field = &.{},
    scopes: std.ArrayList(Scope) = .empty,
    slot_stack: std.ArrayList(SlotFrame) = .empty,
    included_docs: std.StringHashMapUnmanaged(ast_mod.Document) = .empty,
    component_docs: std.StringHashMapUnmanaged(ast_mod.Document) = .empty,
    depth: usize = 0,

    fn init(
        arena: std.mem.Allocator,
        out_allocator: std.mem.Allocator,
        engine: *const Engine,
        defaults: []const Field,
        root_val: Value,
    ) Error!RenderState {
        var state = RenderState{
            .arena = arena,
            .out_allocator = out_allocator,
            .engine = engine,
            .defaults = defaults,
        };
        var root_scope = Scope{ .isolated = true };
        switch (root_val) {
            .object => |fields| {
                for (fields) |f| {
                    try root_scope.put(arena, f.key, f.value);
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
            if (scope.get(name)) |v| return v;
            if (scope.isolated) break;
        }
        // Scan defaults in reverse order so later defaults override earlier ones,
        // then fall back to app-wide Engine globals without copying them into every scope.
        var d_idx: usize = self.defaults.len;
        while (d_idx > 0) {
            d_idx -= 1;
            if (std.mem.eql(u8, self.defaults[d_idx].key, name)) return self.defaults[d_idx].value;
        }
        return self.engine.globals.get(name);
    }

    fn setVar(self: *RenderState, name: []const u8, value: Value) Error!void {
        const top = &self.scopes.items[self.scopes.items.len - 1];
        try top.put(self.arena, name, value);
    }

    /// Updates the nearest existing lexical binding (so outer variables can be mutated from
    /// inside a loop); otherwise creates the name in the current scope.
    fn assignVar(self: *RenderState, name: []const u8, value: Value) Error!void {
        var i = self.scopes.items.len;
        while (i > 0) {
            i -= 1;
            const scope = &self.scopes.items[i];
            if (scope.contains(name)) {
                try scope.put(self.arena, name, value);
                return;
            }
            if (scope.isolated) break;
        }
        try self.setVar(name, value);
    }

    fn pushScope(self: *RenderState, isolated: bool) Error!void {
        try self.scopes.append(self.arena, .{ .isolated = isolated });
    }

    fn popScope(self: *RenderState) void {
        _ = self.scopes.pop();
    }

    fn renderDocument(self: *RenderState, source: []const u8, out: *std.ArrayList(u8)) Error!void {
        const document = try parser_mod.parse(self.arena, source);
        try self.renderParsedDocument(document, out);
    }

    fn includedDocument(self: *RenderState, path: []const u8) Error!ast_mod.Document {
        if (self.included_docs.get(path)) |doc| return doc;
        const source = try self.engine.loadSource(self.arena, path);
        const doc = try parser_mod.parse(self.arena, source);
        // The path can be the result of an expression or a custom helper.
        const key = try self.arena.dupe(u8, path);
        try self.included_docs.put(self.arena, key, doc);
        return doc;
    }

    fn componentDocument(self: *RenderState, name: []const u8) Error!ast_mod.Document {
        if (self.component_docs.get(name)) |doc| return doc;
        const source = try self.engine.loadComponentSource(self.arena, name);
        const doc = try parser_mod.parse(self.arena, source);
        try self.component_docs.put(self.arena, name, doc);
        return doc;
    }

    fn renderParsedDocument(self: *RenderState, document: ast_mod.Document, out: *std.ArrayList(u8)) Error!void {
        if (self.depth >= max_depth) return error.MaxTemplateDepthExceeded;
        self.depth += 1;
        defer self.depth -= 1;

        for (document.props) |name| {
            if (self.lookupVar(name) == null) return error.MissingTemplateProp;
        }
        try self.renderAstNodes(document.nodes, out);
    }

    fn renderAstNodes(self: *RenderState, nodes: []const ast_mod.Node, out: *std.ArrayList(u8)) Error!void {
        for (nodes) |node| {
            switch (node) {
                .text => |text| try out.appendSlice(self.out_allocator, text),
                .escaped_at => try out.append(self.out_allocator, '@'),
                .escaped_open_brace => try out.append(self.out_allocator, '{'),
                .escaped_close_brace => try out.append(self.out_allocator, '}'),
                .output => |output| {
                    const value = try expr_mod.evaluate(self.evalEnv(), output.expression);
                    try val_mod.appendRendered(self.out_allocator, out, value);
                },
                .raw_output => |output| {
                    const value = try expr_mod.evaluate(self.evalEnv(), output.expression);
                    try val_mod.appendRaw(self.out_allocator, out, value);
                },
                .if_block => |block| {
                    var rendered = false;
                    for (block.branches) |branch| {
                        if (try expr_mod.evaluateCondition(self.evalEnv(), branch.condition)) {
                            try self.renderAstNodes(branch.body, out);
                            rendered = true;
                            break;
                        }
                    }
                    if (!rendered) try self.renderAstNodes(block.else_body, out);
                },
                .for_block => |block| try self.renderAstFor(block, out),
                .set => |assignment| {
                    const value = try expr_mod.evaluate(self.evalEnv(), assignment.expression);
                    try self.assignVar(assignment.name, value);
                },
                .include => |include| {
                    const path_value = try expr_mod.evaluate(self.evalEnv(), include.path_expression);
                    const path = path_value.rawString() orelse return error.InvalidExpression;
                    const doc = self.engine.lookupCompiled(path) orelse try self.includedDocument(path);
                    try self.renderParsedDocument(doc, out);
                },
                .with_block => |block| {
                    try self.pushScope(false);
                    defer self.popScope();
                    for (block.assignments) |assignment| {
                        const value = try expr_mod.evaluate(self.evalEnv(), assignment.expression);
                        try self.setVar(assignment.name, value);
                    }
                    try self.renderAstNodes(block.body, out);
                },
                .component => |component| try self.renderComponent(component, out),
                .slot => |slot| try self.renderSlot(slot, out),
                .named_slot => return error.InvalidTemplateSyntax,
                .raw_block => |text| try out.appendSlice(self.out_allocator, text),
            }
        }
    }

    fn renderAstFor(self: *RenderState, block: ast_mod.ForBlock, out: *std.ArrayList(u8)) Error!void {
        const iterable = try expr_mod.evaluate(self.evalEnv(), block.iterable);
        switch (iterable) {
            .list => |items| {
                if (items.len == 0) return self.renderAstNodes(block.empty_body, out);
                try self.pushScope(false);
                defer self.popScope();
                const loop_scope_idx = self.scopes.items.len - 1;
                const loop_fields = try self.arena.alloc(Field, 7);
                for (items, 0..) |item, index| {
                    self.scopes.items[loop_scope_idx].clearRetainingCapacity();
                    if (block.key_name) |key_name| try self.setVar(key_name, .{ .integer = @intCast(index) });
                    try self.setVar(block.name, item);
                    fillLoopFields(loop_fields, index, items.len);
                    try self.setVar("loop", .{ .object = loop_fields });
                    try self.renderAstNodes(block.body, out);
                }
            },
            .object => |fields| {
                if (fields.len == 0) return self.renderAstNodes(block.empty_body, out);
                try self.pushScope(false);
                defer self.popScope();
                const loop_scope_idx = self.scopes.items.len - 1;
                const loop_fields = try self.arena.alloc(Field, 7);
                for (fields, 0..) |field, index| {
                    self.scopes.items[loop_scope_idx].clearRetainingCapacity();
                    if (block.key_name) |key_name| try self.setVar(key_name, .{ .string = field.key });
                    try self.setVar(block.name, field.value);
                    fillLoopFields(loop_fields, index, fields.len);
                    try self.setVar("loop", .{ .object = loop_fields });
                    try self.renderAstNodes(block.body, out);
                }
            },
            else => try self.renderAstNodes(block.empty_body, out),
        }
    }

    fn renderComponent(self: *RenderState, component: ast_mod.Component, out: *std.ArrayList(u8)) Error!void {
        if (self.depth >= max_depth) return error.MaxTemplateDepthExceeded;
        self.depth += 1;
        defer self.depth -= 1;

        const document = self.engine.lookupCompiledComponent(component.name) orelse
            try self.componentDocument(component.name);
        const caller_scope_len = self.scopes.items.len;
        const attribute_values = try self.arena.alloc(Field, component.attributes.len);
        for (component.attributes, 0..) |attribute, index| {
            const value: Value = if (attribute.expression) |expression|
                try expr_mod.evaluate(self.evalEnv(), expression)
            else if (attribute.literal) |literal|
                .{ .string = literal }
            else
                .null;
            attribute_values[index] = .{ .key = attribute.name, .value = value };
        }

        var slot_nodes: std.ArrayList(ast_mod.Node) = .empty;
        var named_slots: std.ArrayList(ast_mod.NamedSlot) = .empty;
        for (component.children) |child| {
            if (child == .named_slot) {
                const named = child.named_slot;
                for (named_slots.items) |previous| {
                    if (std.mem.eql(u8, previous.name, named.name)) return error.InvalidTemplateSyntax;
                }
                try named_slots.append(self.arena, named);
            } else {
                try slot_nodes.append(self.arena, child);
            }
        }

        try self.pushScope(true);
        defer self.popScope();

        for (document.props) |prop_name| {
            var found = false;
            for (attribute_values) |attribute| {
                if (!std.mem.eql(u8, attribute.key, prop_name)) continue;
                try self.setVar(prop_name, attribute.value);
                found = true;
                break;
            }
            if (!found) return error.MissingTemplateProp;
        }
        for (attribute_values) |attribute| {
            var is_prop = false;
            for (document.props) |prop_name| {
                if (std.mem.eql(u8, attribute.key, prop_name)) {
                    is_prop = true;
                    break;
                }
            }
            if (!is_prop) return error.InvalidTemplateSyntax;
        }

        try self.slot_stack.append(self.arena, .{
            .default_nodes = slot_nodes.items,
            .named_slots = named_slots.items,
            .caller_scope_len = caller_scope_len,
        });
        defer _ = self.slot_stack.pop();
        try self.renderAstNodes(document.nodes, out);
    }

    fn renderSlot(self: *RenderState, slot: ast_mod.Slot, out: *std.ArrayList(u8)) Error!void {
        if (self.slot_stack.items.len == 0) return self.renderAstNodes(slot.fallback, out);
        const frame = self.slot_stack.items[self.slot_stack.items.len - 1];
        var selected: ?[]const ast_mod.Node = null;
        if (std.mem.eql(u8, slot.name, "default")) {
            if (frame.default_nodes.len > 0) selected = frame.default_nodes;
        } else {
            for (frame.named_slots) |named| {
                if (std.mem.eql(u8, named.name, slot.name)) {
                    selected = named.children;
                    break;
                }
            }
        }
        const content = selected orelse return self.renderAstNodes(slot.fallback, out);

        // Pop the component's own SlotFrame while evaluating caller slot content so
        // nested slot forwarding (`<Outer><slot /></Outer>`) resolves against the outer frame.
        const popped_frame = self.slot_stack.pop().?;
        defer self.slot_stack.appendAssumeCapacity(popped_frame);

        // Slot content renders in the caller's lexical scope, not inside the component's isolated scope.
        const current_scope_len = self.scopes.items.len;
        const saved_scopes = try self.arena.alloc(Scope, current_scope_len - frame.caller_scope_len);
        @memcpy(saved_scopes, self.scopes.items[frame.caller_scope_len..]);
        self.scopes.items.len = frame.caller_scope_len;
        defer self.scopes.appendSlice(self.arena, saved_scopes) catch {};
        try self.renderAstNodes(content, out);
    }

    fn invokeFunction(self: *RenderState, namespace: ?[]const u8, name: []const u8, args: expr_mod.CallArgs) Error!Value {
        if (namespace == null) {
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
            if (std.mem.eql(u8, name, "csrf_token")) {
                const tok = if (self.lookupVar("csrf_token")) |v| (v.rawString() orelse "") else "";
                return .{ .string = tok };
            }
            if (std.mem.eql(u8, name, "csrf_field")) {
                const field_name = if (args.positional.len > 0)
                    (args.positional[0].rawString() orelse "_csrf")
                else
                    "_csrf";
                const tok = if (self.lookupVar("csrf_token")) |v| (v.rawString() orelse "") else "";
                const html = try @import("../core/session.zig").renderCsrfFieldHtml(self.arena, field_name, tok);
                return .{ .string = html };
            }
            if (self.engine.helpers.get(name)) |helper_fn| {
                return helper_fn(self.arena, args);
            }
        }
        return error.InvalidExpression;
    }
};

// ============================================================================
// Value helpers
// ============================================================================

fn fillLoopFields(fields: []Field, idx: usize, len: usize) void {
    fields[0] = .{ .key = "index", .value = .{ .integer = @intCast(idx + 1) } };
    fields[1] = .{ .key = "index0", .value = .{ .integer = @intCast(idx) } };
    fields[2] = .{ .key = "revindex", .value = .{ .integer = @intCast(len - idx) } };
    fields[3] = .{ .key = "revindex0", .value = .{ .integer = @intCast(len - 1 - idx) } };
    fields[4] = .{ .key = "first", .value = .{ .boolean = idx == 0 } };
    fields[5] = .{ .key = "last", .value = .{ .boolean = idx + 1 == len } };
    fields[6] = .{ .key = "length", .value = .{ .integer = @intCast(len) } };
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

/// Substitutes `:param` path segments in `pattern` using `params` and appends any
/// remaining key-value pairs as percent-encoded query parameters.
pub fn buildRouteUrl(allocator: std.mem.Allocator, pattern: []const u8, params: []const Field) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(allocator, pattern.len + params.len * 16);

    var used_stack: [64]bool = undefined;
    const used: []bool = if (params.len <= used_stack.len)
        used_stack[0..params.len]
    else
        try allocator.alloc(bool, params.len);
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
                    try encoding.appendPercentEncoded(allocator, &out, str_val, true);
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
        try encoding.appendPercentEncoded(allocator, &out, p.key, true);
        try out.append(allocator, '=');
        const str_val = try p.value.toString(allocator);
        try encoding.appendPercentEncoded(allocator, &out, str_val, true);
    }

    return out.toOwnedSlice(allocator);
}

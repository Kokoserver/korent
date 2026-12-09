//! Comptime route builders (`Get`, `Post`, `Put`, `Delete`, `Include`, `Ws`) and
//! dependency-injection extractors (`Body`, `QueryParams`, `AuthUser`, `RequireRole`, path params).
//! Inspects each handler's function signature at comptime to generate both the runtime
//! `http.zig` adapter and OpenAPI 3.1 metadata with zero boilerplate.
//!
//! Contributor notes (How Comptime Dispatch Works):
//! 1. **Marker declarations**: Extractors and return wrappers are identified at comptime via
//!    boolean `pub const` markers (`is_body_extractor`, `is_query_extractor`, `is_auth_extractor`,
//!    `is_role_extractor`, `is_permission_extractor`, `is_current_user_extractor`,
//!    `is_named_param_extractor`, `is_status_response`, `is_result_response`, `is_no_content_response`).
//! 2. **Dual comptime pass**: Every `Get/Post/Put/Patch/Delete` call runs two comptime functions:
//!    - `wrap(pattern, handler)` generates a concrete `ActionFn` (`*Handler, *httpz.Request, *httpz.Response`)
//!      that builds the handler's argument tuple, runs validation/auth, invokes `handler`, and
//!      serializes the return value (`Result(T)`, `StatusResponse`, `?T`, `NoContent`, or raw `T`).
//!    - `extractMeta(pattern, handler)` inspects the same parameter and return types to produce
//!      `RouteMeta` consumed by `docs/openapi.zig`, `docs/tsgen.zig`, and `docs/valibot.zig`.
//! 3. **Adding a new extractor**: Define a struct with a unique `pub const is_<name>_extractor = true`,
//!    handle it in both `wrap` (runtime extraction) and `extractMeta` (schema metadata), and
//!    re-export it in `src/root.zig`.

const std = @import("std");
const httpz = @import("httpz");
const config = @import("config.zig");
const Context = @import("context.zig").Context;
const Handler = @import("server.zig").Handler;
const validation = @import("../validation/fields.zig");
const jwt = @import("../auth/jwt.zig");
const ws = @import("../realtime/websocket.zig");
const model_mod = @import("../db/model.zig");
const Uuid = @import("../types/uuid.zig").Uuid;

/// Empty `204 No Content` typed return value (auto-inferred as `Promise<void>` in `gen:ts`).
pub const NoContent = struct {
    pub const is_no_content_response = true;
};

/// Typed HTTP status + JSON payload return wrapper (auto-inferred in OpenAPI, `gen:ts`, and `gen:valibot`).
pub fn StatusResponse(comptime code: u16, comptime T: type) type {
    return struct {
        pub const is_status_response = true;
        pub const status_code: u16 = code;
        pub const Inner = T;
        data: T,
    };
}

/// Typed `201 Created` JSON response return wrapper (e.g. `fn create(...) !korent.Created(User)`).
pub fn Created(comptime T: type) type {
    return StatusResponse(201, T);
}

/// Typed `200 OK` JSON response return wrapper (e.g. `fn get(...) !korent.Json(User)`).
pub fn Json(comptime T: type) type {
    return StatusResponse(200, T);
}

/// Concrete typed response OR early HTTP error return for handlers that need both
/// early error returns with custom messages AND automatic OpenAPI / `gen:ts` response typing.
/// Example:
/// ```zig
/// fn getProject(ctx: *korent.Context, id: korent.Uuid) !korent.Result(Project) {
///     const p = (try Model(Project).findById(db, id)) orelse return .notFound("Project not found");
///     return .ok(p);
/// }
/// ```
pub fn Result(comptime T: type) type {
    return union(enum) {
        pub const is_result_response = true;
        pub const Inner = T;

        ok_val: T,
        created_val: T,
        status_val: struct { code: u16, data: T },
        err_val: struct { code: u16, message: ?[]const u8 = null },

        pub fn ok(value: T) @This() {
            return .{ .ok_val = value };
        }
        pub fn created(value: T) @This() {
            return .{ .created_val = value };
        }
        pub fn status(code: u16, value: T) @This() {
            return .{ .status_val = .{ .code = code, .data = value } };
        }
        pub fn fail(code: u16, message: ?[]const u8) @This() {
            return .{ .err_val = .{ .code = code, .message = message } };
        }
        pub fn badRequest(message: ?[]const u8) @This() {
            return fail(400, message);
        }
        pub fn unauthorized(message: ?[]const u8) @This() {
            return fail(401, message);
        }
        pub fn forbidden(message: ?[]const u8) @This() {
            return fail(403, message);
        }
        pub fn notFound(message: ?[]const u8) @This() {
            return fail(404, message);
        }
        pub fn conflict(message: ?[]const u8) @This() {
            return fail(409, message);
        }
    };
}

/// Named path parameter extractor (e.g. `tenant: korent.Param("tenant_slug", []const u8)`).
/// Extracts `:tenant_slug` by name — works seamlessly even when `:tenant_slug` is inherited from an `Include(...)` prefix.
pub fn Param(comptime param_name: []const u8, comptime T: type) type {
    return struct {
        pub const is_named_param_extractor = true;
        pub const name = param_name;
        pub const Inner = T;
        value: T,
    };
}

/// JSON request body extractor (`body: korent.Body(CreateUser)`).
/// Deserializes JSON from `req.json(T)` into `req.arena`, runs `validation.validateStruct`,
/// and short-circuits with `400` (malformed/missing JSON) or `422` (validation errors).
pub fn Body(comptime T: type) type {
    return struct {
        pub const is_body_extractor = true;
        pub const Inner = T;
        data: T,
    };
}

/// HTML form (`application/x-www-form-urlencoded`) body extractor (`form: korent.Form(LoginForm)`).
/// Percent-decodes key-value pairs into `T`, runs `validation.validateStruct`, and short-circuits
/// with `400` (missing/invalid field) or `422` (validation errors).
pub fn Form(comptime T: type) type {
    return struct {
        pub const is_form_extractor = true;
        pub const Inner = T;
        data: T,
    };
}

/// Authenticated JWT claims extractor (`user: korent.AuthUser`).
/// Reads `Authorization: Bearer <token>` first, then falls back to `AuthConfig.cookie_name`.
/// Verifies signature, expiration, `token_type == "access"`, and optional Redis `jti` revocation.
pub const AuthUser = struct {
    pub const is_auth_extractor = true;
    sub: []const u8,
    role: []const u8,
    permissions: ?[]const []const u8 = null,
    jti: ?[]const u8 = null,
};

/// Typed URL query string extractor (e.g. `q: korent.QueryParams(ListQuery)`).
pub fn QueryParams(comptime T: type) type {
    return struct {
        pub const is_query_extractor = true;
        pub const Inner = T;
        data: T,
    };
}

/// Role-based JWT guard extractor (returns 401 if unauthenticated, 403 if role does not match).
pub fn RequireRole(comptime required_role: []const u8) type {
    return struct {
        pub const is_role_extractor = true;
        pub const required = required_role;
        sub: []const u8,
        role: []const u8,
        permissions: ?[]const []const u8 = null,
        jti: ?[]const u8 = null,
    };
}

/// Permission-based JWT guard extractor (returns 401 if unauthenticated, 403 if permission is absent).
pub fn RequirePermission(comptime required_permission: []const u8) type {
    return struct {
        pub const is_permission_extractor = true;
        pub const required = required_permission;
        sub: []const u8,
        role: []const u8,
        permissions: ?[]const []const u8 = null,
        jti: ?[]const u8 = null,
    };
}

/// Full DB-backed current user extractor (e.g. `u: korent.CurrentUser(User)`).
/// Authenticates via Bearer JWT or HttpOnly cookie, fetches `UserT` from `ctx.db`
/// (reusing `ctx.user(UserT)` if `loadUser(UserT)` middleware already ran), and sets `ctx.user(UserT)`.
pub fn CurrentUser(comptime UserT: type) type {
    return struct {
        pub const is_current_user_extractor = true;
        pub const ModelType = UserT;
        data: UserT,
        sub: []const u8,
        role: []const u8,
        permissions: ?[]const []const u8 = null,
        jti: ?[]const u8 = null,
    };
}

/// Built-in middleware that automatically loads `UserT` from `ctx.db` onto `ctx.user(UserT)`
/// whenever a valid Bearer JWT or HttpOnly session cookie is present.
/// Public routes continue normally with `ctx.user(UserT) == null`.
pub fn loadUser(comptime UserT: type) config.MiddlewareFn {
    return struct {
        fn run(ctx: *Context) anyerror!bool {
            const auth_cfg = ctx.auth orelse return true;
            const db = ctx.db orelse return true;

            const token = blk: {
                if (ctx.header("authorization")) |auth_hdr| {
                    if (std.mem.startsWith(u8, auth_hdr, "Bearer ")) {
                        break :blk auth_hdr["Bearer ".len..];
                    }
                }
                if (auth_cfg.cookie_name) |cname| {
                    if (ctx.cookie(cname)) |cookie_tok| {
                        if (cookie_tok.len > 0) break :blk cookie_tok;
                    }
                }
                return true;
            };

            const claims = jwt.verify(ctx.arena, ctx.io, auth_cfg.jwt_secret, token) catch return true;
            if (!std.mem.eql(u8, claims.token_type, "access")) return true;
            if (ctx.redis) |rc| {
                if (claims.jti) |jti| {
                    if (try jwt.isRevoked(ctx.arena, rc, jti)) return true;
                }
            }

            if (try fetchUserBySub(UserT, db, ctx.arena, claims.sub)) |loaded| {
                _ = try ctx.setUser(UserT, loaded);
            }
            return true;
        }
    }.run;
}

fn fetchUserBySub(comptime UserT: type, db: anytype, allocator: std.mem.Allocator, sub: []const u8) !?UserT {
    if (!@hasField(UserT, "id")) {
        @compileError("CurrentUser/loadUser model " ++ @typeName(UserT) ++ " must have an `id` field");
    }
    const RawIdT = @TypeOf(@as(UserT, undefined).id);
    const IdT = if (@typeInfo(RawIdT) == .@"struct" and (@hasDecl(RawIdT, "is_db_field") or @hasDecl(RawIdT, "is_validated_field")))
        RawIdT.ValueType
    else
        RawIdT;

    if (IdT == Uuid) {
        const uid = Uuid.parse(sub) catch return null;
        return try model_mod.Model(UserT).includeAll().findByIdWithAllocator(db, allocator, uid);
    } else if (IdT == []const u8) {
        return try model_mod.Model(UserT).includeAll().findByIdWithAllocator(db, allocator, sub);
    } else if (@typeInfo(IdT) == .int) {
        const id_num = std.fmt.parseInt(IdT, sub, 10) catch return null;
        return try model_mod.Model(UserT).includeAll().findByIdWithAllocator(db, allocator, id_num);
    } else {
        @compileError("Unsupported User.id type for CurrentUser/loadUser: " ++ @typeName(IdT));
    }
}

pub const ParamMeta = struct {
    name: []const u8,
    schema_type: []const u8,
    format: ?[]const u8 = null,
    required: bool = true,
};

pub const FieldSchema = struct {
    name: []const u8,
    schema_type: []const u8,
    format: ?[]const u8 = null,
    min_len: ?usize = null,
    max_len: ?usize = null,
    min_val: ?i64 = null,
    max_val: ?i64 = null,
    choices: []const []const u8 = &.{},
    required: bool = true,
    is_array: bool = false,
    nested: []const FieldSchema = &.{},
};

pub const ResponseSchema = struct {
    schema_type: []const u8,
    is_array: bool = false,
    fields: []const FieldSchema = &.{},
};

pub const RouteMeta = struct {
    params: []const ParamMeta = &.{},
    query_params: []const ParamMeta = &.{},
    body_fields: []const FieldSchema = &.{},
    response: ?ResponseSchema = null,
    requires_auth: bool = false,
    tag: ?[]const u8 = null,
    tags: []const []const u8 = &.{},
    name: ?[]const u8 = null,
};

pub const ActionFn = *const fn (*Handler, *httpz.Request, *httpz.Response) anyerror!void;

pub const Route = union(enum) {
    path: struct {
        method: httpz.Method,
        pattern: []const u8,
        action: ActionFn,
        meta: RouteMeta = .{},
    },
    include: struct {
        prefix: []const u8,
        routes: []const Route,
        tag: ?[]const u8 = null,
        tags: []const []const u8 = &.{},
        name_prefix: ?[]const u8 = null,
    },

    /// Assigns a logical route name for reverse URL generation (`url_for("users.show", ...)` in templates
    /// and `ctx.urlFor("users.show", ...)` in handlers). On an `Include(...)` group, prefixes child route names
    /// with `<prefix>.<child_name>`.
    pub fn name(self: Route, route_name: []const u8) Route {
        return switch (self) {
            .path => |p| .{ .path = .{
                .method = p.method,
                .pattern = p.pattern,
                .action = p.action,
                .meta = .{
                    .params = p.meta.params,
                    .query_params = p.meta.query_params,
                    .body_fields = p.meta.body_fields,
                    .response = p.meta.response,
                    .requires_auth = p.meta.requires_auth,
                    .tag = p.meta.tag,
                    .tags = p.meta.tags,
                    .name = route_name,
                },
            } },
            .include => |inc| .{ .include = .{
                .prefix = inc.prefix,
                .routes = inc.routes,
                .tag = inc.tag,
                .tags = inc.tags,
                .name_prefix = route_name,
            } },
        };
    }

    /// Attaches a single OpenAPI / Scalar sidebar group tag to a route or `Include(...)` group.
    pub fn tag(self: Route, tag_name: []const u8) Route {
        return self.tagged(tag_name);
    }

    /// Alias for `.tag(tag_name)`.
    pub fn tagged(self: Route, tag_name: []const u8) Route {
        return switch (self) {
            .path => |p| .{ .path = .{
                .method = p.method,
                .pattern = p.pattern,
                .action = p.action,
                .meta = .{
                    .params = p.meta.params,
                    .query_params = p.meta.query_params,
                    .body_fields = p.meta.body_fields,
                    .response = p.meta.response,
                    .requires_auth = p.meta.requires_auth,
                    .tag = tag_name,
                    .tags = p.meta.tags,
                    .name = p.meta.name,
                },
            } },
            .include => |inc| .{ .include = .{
                .prefix = inc.prefix,
                .routes = inc.routes,
                .tag = tag_name,
                .tags = inc.tags,
                .name_prefix = inc.name_prefix,
            } },
        };
    }

    /// Attaches multiple OpenAPI / Scalar sidebar group tags to a route or `Include(...)` group.
    /// Example: `korent.Include("/api/v1/auth", routes).tags(&.{ "Auth", "Security" })`
    pub fn tags(self: Route, tag_list: []const []const u8) Route {
        return switch (self) {
            .path => |p| .{ .path = .{
                .method = p.method,
                .pattern = p.pattern,
                .action = p.action,
                .meta = .{
                    .params = p.meta.params,
                    .query_params = p.meta.query_params,
                    .body_fields = p.meta.body_fields,
                    .response = p.meta.response,
                    .requires_auth = p.meta.requires_auth,
                    .tag = p.meta.tag,
                    .tags = tag_list,
                    .name = p.meta.name,
                },
            } },
            .include => |inc| .{ .include = .{
                .prefix = inc.prefix,
                .routes = inc.routes,
                .tag = inc.tag,
                .tags = tag_list,
                .name_prefix = inc.name_prefix,
            } },
        };
    }

    /// Attaches a comptime response type `T` (e.g. `User`, `[]User`, `Page(User)`) to a route
    /// for OpenAPI 3.1 response schemas and `gen:ts` TypeScript client generation.
    pub fn returns(self: Route, comptime T: type) Route {
        return switch (self) {
            .path => |p| .{ .path = .{
                .method = p.method,
                .pattern = p.pattern,
                .action = p.action,
                .meta = .{
                    .params = p.meta.params,
                    .query_params = p.meta.query_params,
                    .body_fields = p.meta.body_fields,
                    .response = comptime extractResponseSchema(T),
                    .requires_auth = p.meta.requires_auth,
                    .tag = p.meta.tag,
                    .tags = p.meta.tags,
                },
            } },
            .include => unreachable,
        };
    }
};

pub fn Get(comptime pattern: []const u8, comptime handler: anytype) Route {
    return methodRoute(.GET, pattern, handler);
}

pub fn Post(comptime pattern: []const u8, comptime handler: anytype) Route {
    return methodRoute(.POST, pattern, handler);
}

pub fn Put(comptime pattern: []const u8, comptime handler: anytype) Route {
    return methodRoute(.PUT, pattern, handler);
}

pub fn Patch(comptime pattern: []const u8, comptime handler: anytype) Route {
    return methodRoute(.PATCH, pattern, handler);
}

pub fn Delete(comptime pattern: []const u8, comptime handler: anytype) Route {
    return methodRoute(.DELETE, pattern, handler);
}

fn methodRoute(comptime method: httpz.Method, comptime pattern: []const u8, comptime handler: anytype) Route {
    return .{ .path = .{
        .method = method,
        .pattern = pattern,
        .action = wrap(pattern, handler),
        .meta = comptime extractMeta(pattern, handler),
    } };
}

/// Converts a tuple of routes into a slice, making reusable route groups easier to declare.
pub fn Routes(comptime routes: anytype) []const Route {
    @setEvalBranchQuota(500_000);
    const fields = switch (@typeInfo(@TypeOf(routes))) {
        .@"struct" => |tuple| if (tuple.is_tuple) tuple.fields else @compileError("Routes() expects a tuple literal"),
        else => @compileError("Routes() expects a tuple literal"),
    };

    const RouteStorage = struct {
        const items: [fields.len]Route = blk: {
            @setEvalBranchQuota(500_000);
            var result: [fields.len]Route = undefined;
            for (fields, 0..) |field, i| {
                if (field.type != Route) @compileError("Routes() items must be Route values");
                result[i] = @field(routes, field.name);
            }
            break :blk result;
        };
    };

    return &RouteStorage.items;
}

/// Includes a route slice under `prefix`.
pub fn Include(prefix: []const u8, routes: []const Route) Route {
    return .{ .include = .{ .prefix = prefix, .routes = routes } };
}

/// Wraps a single comptime `Route` OR an entire `Include(...)` route group with a `MiddlewareFn`.
/// Group guards run before every child route and can read inherited `:param` values via `ctx.param(...)`.
pub fn Guard(comptime mw: *const fn (*Context) anyerror!bool, comptime route: Route) Route {
    @setEvalBranchQuota(500_000);
    return switch (route) {
        .path => |inner| blk: {
            const wrapped = struct {
                fn call(h: *Handler, req: *httpz.Request, res: *httpz.Response) anyerror!void {
                    var ctx = Context{
                        .req = req,
                        .res = res,
                        .arena = req.arena,
                        .io = h.io,
                        .debug = h.debug,
                        .auth = h.auth,
                        .db = if (h.db) |db| db.forRequest(req.arena) else null,
                        .storage = h.storage,
                        .redis = h.redis,
                        .cache = h.cache,
                        .jobs = h.jobs,
                        .hub = h.hub,
                        .livekit = h.livekit,
                        .templates = h.templates,
                        .app = h.app,
                    };
                    if (try mw(&ctx)) {
                        try inner.action(h, req, res);
                    }
                }
            }.call;

            break :blk .{ .path = .{
                .method = inner.method,
                .pattern = inner.pattern,
                .action = wrapped,
                .meta = inner.meta,
            } };
        },
        .include => |inc| blk: {
            const WrappedStorage = struct {
                const items: [inc.routes.len]Route = inner_blk: {
                    @setEvalBranchQuota(500_000);
                    var res: [inc.routes.len]Route = undefined;
                    for (inc.routes, 0..) |child, i| {
                        res[i] = Guard(mw, child);
                    }
                    break :inner_blk res;
                };
            };
            break :blk .{ .include = .{
                .prefix = inc.prefix,
                .routes = &WrappedStorage.items,
                .tag = inc.tag,
                .tags = inc.tags,
                .name_prefix = inc.name_prefix,
            } };
        },
    };
}

/// Recursively walks `routes` and records every named route (`name -> full path pattern`)
/// into `out`. Both keys and values are allocated from `allocator`.
pub fn collectNamedRoutes(
    allocator: std.mem.Allocator,
    routes: []const Route,
    prefix: []const u8,
    name_prefix: ?[]const u8,
    out: *std.StringHashMapUnmanaged([]const u8),
) std.mem.Allocator.Error!void {
    for (routes) |route| {
        switch (route) {
            .path => |p| {
                if (p.meta.name) |rname| {
                    const full_name = if (name_prefix) |np|
                        try std.fmt.allocPrint(allocator, "{s}.{s}", .{ np, rname })
                    else
                        try allocator.dupe(u8, rname);
                    const full_path = try std.fmt.allocPrint(allocator, "{s}{s}", .{ prefix, p.pattern });
                    try out.put(allocator, full_name, full_path);
                }
            },
            .include => |inc| {
                const next_prefix = try std.fmt.allocPrint(allocator, "{s}{s}", .{ prefix, inc.prefix });
                defer allocator.free(next_prefix);
                const next_name_prefix: ?[]const u8 = if (inc.name_prefix) |np|
                    if (name_prefix) |prev|
                        try std.fmt.allocPrint(allocator, "{s}.{s}", .{ prev, np })
                    else
                        try allocator.dupe(u8, np)
                else
                    null;
                defer if (next_name_prefix) |np| allocator.free(np);

                try collectNamedRoutes(allocator, inc.routes, next_prefix, next_name_prefix orelse name_prefix, out);
            },
        }
    }
}

pub fn Ws(comptime pattern: []const u8, comptime on_message: ws.OnMessageFn) Route {
    const action = struct {
        fn call(h: *Handler, req: *httpz.Request, res: *httpz.Response) anyerror!void {
            const hub = h.hub orelse {
                res.status = 500;
                try res.json(.{ .detail = "WebSocket hub is not initialized" }, .{});
                return;
            };
            const room = req.param("room") orelse "global";
            if (room.len == 0 or room.len > 128) {
                res.status = 400;
                try res.json(.{ .detail = "Invalid WebSocket room name" }, .{});
                return;
            }
            const ws_ctx = ws.Client.Context{
                .hub = hub,
                .room = room,
                .on_message = on_message,
            };

            if (try httpz.upgradeWebsocket(ws.Client, req, res, &ws_ctx) == false) {
                res.status = 400;
                try res.json(.{ .detail = "Invalid WebSocket upgrade request" }, .{});
            }
        }
    }.call;

    return .{ .path = .{
        .method = .GET,
        .pattern = pattern,
        .action = action,
    } };
}

/// Generates the concrete `http.zig` `ActionFn` for `handler` by inspecting its
/// parameter list and return type at comptime.
///
/// Order of execution per request:
///   1. Construct a per-request `Context` bound to `req.arena`.
///   2. Populate each parameter in `args` via comptime-dispatched extractors
///      (`*Context`, auth/RBAC, `QueryParams`, `Body`, `Param`, or positional `:param`).
///   3. Call `handler` and map well-known error tags (`BadRequest`, `NotFound`, etc.) to JSON errors.
///   4. Serialize typed return values (`NoContent`, `Result(T)`, `StatusResponse`, `?T`, or `T`).
fn wrap(comptime pattern: []const u8, comptime handler: anytype) ActionFn {
    const fn_info = @typeInfo(@TypeOf(handler)).@"fn";

    return struct {
        fn call(h: *Handler, req: *httpz.Request, res: *httpz.Response) anyerror!void {
            var ctx = Context{
                .req = req,
                .res = res,
                .arena = req.arena,
                .io = h.io,
                .debug = h.debug,
                .auth = h.auth,
                .db = if (h.db) |db| db.forRequest(req.arena) else null,
                .storage = h.storage,
                .redis = h.redis,
                .cache = h.cache,
                .jobs = h.jobs,
                .hub = h.hub,
                .livekit = h.livekit,
                .templates = h.templates,
                .app = h.app,
            };
            var args: std.meta.ArgsTuple(@TypeOf(handler)) = undefined;
            comptime var param_idx: usize = 0;

            inline for (fn_info.params, 0..) |p, i| {
                const ParamT = p.type.?;
                if (ParamT == *Context) {
                    args[i] = &ctx;
                } else if (@typeInfo(ParamT) == .@"struct" and (@hasDecl(ParamT, "is_auth_extractor") or @hasDecl(ParamT, "is_role_extractor") or @hasDecl(ParamT, "is_permission_extractor") or @hasDecl(ParamT, "is_current_user_extractor"))) {
                    const auth_cfg = h.auth orelse {
                        return ctx.status(500, .{ .detail = "Auth is not configured on this server" });
                    };
                    const token = blk: {
                        if (req.header("authorization")) |auth_hdr| {
                            if (!std.mem.startsWith(u8, auth_hdr, "Bearer ")) {
                                return ctx.status(401, .{ .detail = "Invalid Authorization header format" });
                            }
                            break :blk auth_hdr["Bearer ".len..];
                        }
                        if (auth_cfg.cookie_name) |cname| {
                            if (ctx.cookie(cname)) |cookie_tok| {
                                if (cookie_tok.len > 0) break :blk cookie_tok;
                            }
                        }
                        return ctx.status(401, .{ .detail = "Missing authentication credentials" });
                    };
                    const claims = jwt.verify(req.arena, h.io, auth_cfg.jwt_secret, token) catch |err| {
                        const msg = switch (err) {
                            error.Expired => "Token expired",
                            else => "Invalid authentication token",
                        };
                        return ctx.status(401, .{ .detail = msg });
                    };
                    if (!std.mem.eql(u8, claims.token_type, "access")) {
                        return ctx.status(401, .{ .detail = "Invalid authentication token type" });
                    }
                    if (h.redis) |rc| {
                        if (claims.jti) |jti| {
                            const revoked = jwt.isRevoked(req.arena, rc, jti) catch {
                                return ctx.status(503, .{ .detail = "Authentication status unavailable" });
                            };
                            if (revoked) {
                                return ctx.status(401, .{ .detail = "Token has been revoked" });
                            }
                        }
                    }
                    if (@hasDecl(ParamT, "is_role_extractor")) {
                        if (!std.mem.eql(u8, claims.role, ParamT.required)) {
                            return ctx.status(403, .{ .detail = "Forbidden: requires role " ++ ParamT.required });
                        }
                    }
                    if (@hasDecl(ParamT, "is_permission_extractor")) {
                        var allowed = false;
                        if (claims.permissions) |permissions| {
                            for (permissions) |permission| {
                                if (std.mem.eql(u8, permission, ParamT.required)) {
                                    allowed = true;
                                    break;
                                }
                            }
                        }
                        if (!allowed) {
                            return ctx.status(403, .{ .detail = "Forbidden: requires permission " ++ ParamT.required });
                        }
                    }
                    if (@hasDecl(ParamT, "is_current_user_extractor")) {
                        const UserT = ParamT.ModelType;
                        const loaded = if (ctx.user(UserT)) |existing| existing.* else blk: {
                            const db = h.db orelse {
                                return ctx.status(500, .{ .detail = "Database is not configured on this server" });
                            };
                            const fetched = (try fetchUserBySub(UserT, db, req.arena, claims.sub)) orelse {
                                return ctx.status(401, .{ .detail = "User not found" });
                            };
                            _ = try ctx.setUser(UserT, fetched);
                            break :blk fetched;
                        };
                        args[i] = .{ .data = loaded, .sub = claims.sub, .role = claims.role, .permissions = claims.permissions, .jti = claims.jti };
                    } else {
                        args[i] = .{ .sub = claims.sub, .role = claims.role, .permissions = claims.permissions, .jti = claims.jti };
                    }
                } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_query_extractor")) {
                    const qs = try req.query();
                    const parsed = parseQueryStruct(ParamT.Inner, qs) catch |err| {
                        return ctx.status(400, .{ .detail = switch (err) {
                            error.MissingQueryParam => "Missing required query parameter",
                            else => "Invalid query parameter",
                        } });
                    };
                    var errors: std.ArrayList(validation.FieldError) = .empty;
                    try validation.validateStruct(req.arena, parsed, "", &errors);
                    if (errors.items.len > 0) {
                        return ctx.status(422, .{ .detail = "Validation failed", .errors = errors.items });
                    }
                    args[i] = .{ .data = parsed };
                } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_body_extractor")) {
                    const parsed = req.json(ParamT.Inner) catch {
                        return ctx.status(400, .{ .detail = "Invalid JSON payload" });
                    } orelse {
                        return ctx.status(400, .{ .detail = "Request body is required" });
                    };

                    var errors: std.ArrayList(validation.FieldError) = .empty;
                    try validation.validateStruct(req.arena, parsed, "", &errors);
                    if (errors.items.len > 0) {
                        return ctx.status(422, .{ .detail = "Validation failed", .errors = errors.items });
                    }
                    args[i] = .{ .data = parsed };
                } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_form_extractor")) {
                    const raw_body = req.body() orelse "";
                    const parsed = parseFormStruct(ParamT.Inner, req.arena, raw_body) catch |err| {
                        return ctx.status(400, .{ .detail = switch (err) {
                            error.MissingFormField => "Missing required form field",
                            else => "Invalid form field",
                        } });
                    };
                    var errors: std.ArrayList(validation.FieldError) = .empty;
                    try validation.validateStruct(req.arena, parsed, "", &errors);
                    if (errors.items.len > 0) {
                        return ctx.status(422, .{ .detail = "Validation failed", .errors = errors.items });
                    }
                    args[i] = .{ .data = parsed };
                } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_named_param_extractor")) {
                    const raw = req.param(ParamT.name) orelse {
                        return ctx.status(400, .{ .detail = "Missing path parameter: " ++ ParamT.name });
                    };
                    const val = parseParam(ParamT.Inner, raw) catch {
                        return ctx.status(400, .{ .detail = "Invalid type for parameter: " ++ ParamT.name });
                    };
                    args[i] = .{ .value = val };
                } else {
                    const name = comptime nthParamName(pattern, param_idx);
                    param_idx += 1;

                    const raw = req.param(name) orelse {
                        return ctx.status(400, .{ .detail = "Missing path parameter: " ++ name });
                    };
                    args[i] = parseParam(ParamT, raw) catch {
                        return ctx.status(400, .{ .detail = "Invalid type for parameter: " ++ name });
                    };
                }
            }

            const RetT = fn_info.return_type.?;
            const is_err_union = @typeInfo(RetT) == .error_union;
            const PayloadT = if (is_err_union) @typeInfo(RetT).error_union.payload else RetT;

            if (PayloadT == void) {
                if (is_err_union) {
                    @call(.auto, handler, args) catch |err| switch (@as(anyerror, err)) {
                        error.ResponseAlreadySent => return,
                        error.BadRequest => return ctx.badRequest(null),
                        error.Unauthorized => return ctx.unauthorized(null),
                        error.Forbidden => return ctx.forbidden(null),
                        error.NotFound => return ctx.notFound(null),
                        error.Conflict => return ctx.conflict(null),
                        else => return err,
                    };
                } else {
                    @call(.auto, handler, args);
                }
                return;
            }

            const result: PayloadT = if (is_err_union)
                @call(.auto, handler, args) catch |err| switch (@as(anyerror, err)) {
                    error.ResponseAlreadySent => return,
                    error.BadRequest => return ctx.badRequest(null),
                    error.Unauthorized => return ctx.unauthorized(null),
                    error.Forbidden => return ctx.forbidden(null),
                    error.NotFound => return ctx.notFound(null),
                    error.Conflict => return ctx.conflict(null),
                    else => return err,
                }
            else
                @call(.auto, handler, args);

            if (PayloadT == NoContent) {
                ctx.noContent();
            } else if (@typeInfo(PayloadT) == .@"union" and @hasDecl(PayloadT, "is_result_response")) {
                switch (result) {
                    .ok_val => |v| try ctx.ok(v),
                    .created_val => |v| try ctx.created(v),
                    .status_val => |s| try ctx.status(s.code, s.data),
                    .err_val => |e| try ctx.err(e.code, e.message),
                }
            } else if (@typeInfo(PayloadT) == .@"struct" and @hasDecl(PayloadT, "is_status_response")) {
                try ctx.status(PayloadT.status_code, result.data);
            } else if (@typeInfo(PayloadT) == .optional) {
                if (result) |val| {
                    try ctx.ok(val);
                } else {
                    try ctx.notFound(null);
                }
            } else {
                try ctx.ok(result);
            }
        }
    }.call;
}

fn extractMeta(comptime pattern: []const u8, comptime handler: anytype) RouteMeta {
    comptime {
        @setEvalBranchQuota(500_000);
        const fn_info = @typeInfo(@TypeOf(handler)).@"fn";
        var params: []const ParamMeta = &.{};
        var query_params: []const ParamMeta = &.{};
        var body_fields: []const FieldSchema = &.{};
        var requires_auth = false;
        var param_idx: usize = 0;

        for (fn_info.params) |p| {
            const ParamT = p.type.?;
            if (ParamT == *Context) {
                continue;
            } else if (@typeInfo(ParamT) == .@"struct" and (@hasDecl(ParamT, "is_auth_extractor") or @hasDecl(ParamT, "is_role_extractor") or @hasDecl(ParamT, "is_permission_extractor") or @hasDecl(ParamT, "is_current_user_extractor"))) {
                requires_auth = true;
            } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_query_extractor")) {
                query_params = extractQueryParams(ParamT.Inner);
            } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_body_extractor")) {
                body_fields = extractStructFields(ParamT.Inner);
            } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_form_extractor")) {
                body_fields = extractStructFields(ParamT.Inner);
            } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_named_param_extractor")) {
                params = params ++ &[_]ParamMeta{.{
                    .name = ParamT.name,
                    .schema_type = jsonTypeFor(ParamT.Inner),
                    .format = jsonFormatFor(ParamT.Inner),
                }};
            } else {
                const name = nthParamName(pattern, param_idx);
                param_idx += 1;
                params = params ++ &[_]ParamMeta{.{
                    .name = name,
                    .schema_type = jsonTypeFor(ParamT),
                    .format = jsonFormatFor(ParamT),
                }};
            }
        }

        const RetT = fn_info.return_type.?;
        const PayloadT = if (@typeInfo(RetT) == .error_union) @typeInfo(RetT).error_union.payload else RetT;
        const inferred_response: ?ResponseSchema = if (PayloadT == void)
            null
        else if (PayloadT == NoContent)
            .{ .schema_type = "void" }
        else if (@typeInfo(PayloadT) == .@"union" and @hasDecl(PayloadT, "is_result_response"))
            extractResponseSchema(PayloadT.Inner)
        else if (@typeInfo(PayloadT) == .@"struct" and @hasDecl(PayloadT, "is_status_response"))
            extractResponseSchema(PayloadT.Inner)
        else if (@typeInfo(PayloadT) == .optional)
            extractResponseSchema(@typeInfo(PayloadT).optional.child)
        else
            extractResponseSchema(PayloadT);

        return .{
            .params = params,
            .query_params = query_params,
            .body_fields = body_fields,
            .response = inferred_response,
            .requires_auth = requires_auth,
        };
    }
}

fn extractQueryParams(comptime T: type) []const ParamMeta {
    comptime {
        const info = @typeInfo(T);
        if (info != .@"struct") return &.{};
        var out: []const ParamMeta = &.{};
        for (info.@"struct".fields) |f| {
            const is_opt = @typeInfo(f.type) == .optional;
            const BaseT = if (is_opt) @typeInfo(f.type).optional.child else f.type;
            const required = !is_opt and f.default_value_ptr == null;
            out = out ++ &[_]ParamMeta{.{
                .name = f.name,
                .schema_type = jsonTypeFor(BaseT),
                .format = jsonFormatFor(BaseT),
                .required = required,
            }};
        }
        return out;
    }
}

const QueryParseError = error{ MissingQueryParam, InvalidQueryParam };

fn parseQueryStruct(comptime T: type, qs: anytype) QueryParseError!T {
    var out: T = undefined;
    inline for (@typeInfo(T).@"struct".fields) |f| {
        const is_opt = @typeInfo(f.type) == .optional;
        const BaseT = if (is_opt) @typeInfo(f.type).optional.child else f.type;

        if (qs.get(f.name)) |raw| {
            const parsed = parseQueryScalar(BaseT, raw) catch return error.InvalidQueryParam;
            @field(out, f.name) = parsed;
        } else if (f.default_value_ptr) |def_ptr| {
            const def: *const f.type = @ptrCast(@alignCast(def_ptr));
            @field(out, f.name) = def.*;
        } else if (is_opt) {
            @field(out, f.name) = null;
        } else {
            return error.MissingQueryParam;
        }
    }
    return out;
}

fn parseQueryScalar(comptime T: type, raw: []const u8) !T {
    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "is_validated_field") and @hasField(T, "value")) {
        const inner_val = try parseParam(@TypeOf(@as(T, undefined).value), raw);
        return .{ .value = inner_val };
    }
    return parseParam(T, raw);
}

const FormParseError = error{ MissingFormField, InvalidFormField, OutOfMemory };

/// Decodes a `application/x-www-form-urlencoded` component (`+` -> space, `%XX` -> byte).
/// Returns the input slice directly without allocating when no `+` or `%` is present.
pub fn urlDecodeForm(allocator: std.mem.Allocator, input: []const u8) std.mem.Allocator.Error![]const u8 {
    if (std.mem.indexOfAny(u8, input, "+%") == null) return input;

    const out = try allocator.alloc(u8, input.len);
    var out_len: usize = 0;
    var i: usize = 0;
    while (i < input.len) {
        const c = input[i];
        if (c == '+') {
            out[out_len] = ' ';
            out_len += 1;
            i += 1;
        } else if (c == '%' and i + 2 < input.len) {
            if (std.fmt.parseInt(u8, input[i + 1 .. i + 3], 16)) |byte| {
                out[out_len] = byte;
                out_len += 1;
                i += 3;
            } else |_| {
                out[out_len] = c;
                out_len += 1;
                i += 1;
            }
        } else {
            out[out_len] = c;
            out_len += 1;
            i += 1;
        }
    }
    return out[0..out_len];
}

/// Parses an `application/x-www-form-urlencoded` body into a typed Zig struct `T`.
pub fn parseFormStruct(comptime T: type, allocator: std.mem.Allocator, raw_body: []const u8) FormParseError!T {
    var map: std.StringHashMapUnmanaged([]const u8) = .empty;
    defer map.deinit(allocator);

    if (raw_body.len > 0) {
        var pairs = std.mem.splitScalar(u8, raw_body, '&');
        while (pairs.next()) |pair| {
            if (pair.len == 0) continue;
            const eq = std.mem.indexOfScalar(u8, pair, '=');
            const raw_key = if (eq) |idx| pair[0..idx] else pair;
            const raw_val = if (eq) |idx| pair[idx + 1 ..] else "";
            const key = try urlDecodeForm(allocator, raw_key);
            const val = try urlDecodeForm(allocator, raw_val);
            try map.put(allocator, key, val);
        }
    }

    var out: T = undefined;
    inline for (@typeInfo(T).@"struct".fields) |f| {
        const is_opt = @typeInfo(f.type) == .optional;
        const BaseT = if (is_opt) @typeInfo(f.type).optional.child else f.type;

        if (map.get(f.name)) |raw| {
            const parsed = parseQueryScalar(BaseT, raw) catch return error.InvalidFormField;
            @field(out, f.name) = parsed;
        } else if (f.default_value_ptr) |def_ptr| {
            const def: *const f.type = @ptrCast(@alignCast(def_ptr));
            @field(out, f.name) = def.*;
        } else if (is_opt) {
            @field(out, f.name) = null;
        } else {
            return error.MissingFormField;
        }
    }
    return out;
}

fn isHiddenField(comptime T: type, comptime field_name: []const u8) bool {
    if (!@hasDecl(T, "hidden")) return false;
    for (T.hidden) |h| {
        if (std.mem.eql(u8, h, field_name)) return true;
    }
    return false;
}

fn extractResponseSchema(comptime T: type) ResponseSchema {
    comptime {
        if (T == []const u8 or T == []u8) return .{ .schema_type = "string" };
        switch (@typeInfo(T)) {
            .pointer => |ptr| {
                if (ptr.size == .slice) {
                    const Child = ptr.child;
                    if (@typeInfo(Child) == .@"struct" and !@hasDecl(Child, "is_validated_field") and !@hasDecl(Child, "is_db_field") and Child != Uuid) {
                        return .{ .schema_type = "object", .is_array = true, .fields = extractStructFields(Child) };
                    }
                    return .{ .schema_type = jsonTypeFor(Child), .is_array = true };
                }
            },
            .@"struct" => {
                if (!@hasDecl(T, "is_validated_field") and !@hasDecl(T, "is_db_field") and T != Uuid) {
                    return .{ .schema_type = "object", .fields = extractStructFields(T) };
                }
            },
            else => {},
        }
        return .{ .schema_type = jsonTypeFor(T) };
    }
}

fn extractStructFields(comptime T: type) []const FieldSchema {
    comptime {
        @setEvalBranchQuota(500_000);
        const info = @typeInfo(T);
        if (info != .@"struct") return &.{};

        var out: []const FieldSchema = &.{};
        for (info.@"struct".fields) |f| {
            if (isHiddenField(T, f.name)) continue;

            const FieldT = f.type;
            const is_opt = @typeInfo(FieldT) == .optional;
            const BaseT = if (is_opt) @typeInfo(FieldT).optional.child else FieldT;
            const required = !is_opt and f.default_value_ptr == null;

            if (BaseT == Uuid) {
                out = out ++ &[_]FieldSchema{.{
                    .name = f.name,
                    .schema_type = "string",
                    .format = "uuid",
                    .required = required,
                }};
            } else if (@typeInfo(BaseT) == .@"struct") {
                if (@hasDecl(BaseT, "is_validated_field")) {
                    const min_l: ?usize = if (@hasDecl(BaseT, "min_len") and BaseT.min_len > 0) BaseT.min_len else null;
                    const max_l: ?usize = if (@hasDecl(BaseT, "max_len") and BaseT.max_len < std.math.maxInt(usize)) BaseT.max_len else null;
                    const min_v: ?i64 = if (@hasDecl(BaseT, "has_int_bounds") and BaseT.min_val > std.math.minInt(i64)) BaseT.min_val else null;
                    const max_v: ?i64 = if (@hasDecl(BaseT, "has_int_bounds") and BaseT.max_val < std.math.maxInt(i64)) BaseT.max_val else null;
                    const choice_list: []const []const u8 = if (@hasDecl(BaseT, "allowed_choices")) BaseT.allowed_choices else &.{};
                    const oa_type: []const u8 = if (@hasDecl(BaseT, "openapi_type")) BaseT.openapi_type else "string";
                    out = out ++ &[_]FieldSchema{.{
                        .name = f.name,
                        .schema_type = oa_type,
                        .format = jsonFormatFor(BaseT),
                        .min_len = min_l,
                        .max_len = max_l,
                        .min_val = min_v,
                        .max_val = max_v,
                        .choices = choice_list,
                        .required = required,
                    }};
                } else if (@hasDecl(BaseT, "is_db_field")) {
                    const Inner = BaseT.ValueType;
                    out = out ++ &[_]FieldSchema{.{
                        .name = f.name,
                        .schema_type = jsonTypeFor(Inner),
                        .format = if (Inner == Uuid) "uuid" else jsonFormatFor(BaseT),
                        .required = required,
                    }};
                } else {
                    out = out ++ &[_]FieldSchema{.{
                        .name = f.name,
                        .schema_type = "object",
                        .required = required,
                        .nested = extractStructFields(BaseT),
                    }};
                }
            } else if (@typeInfo(BaseT) == .pointer and @typeInfo(BaseT).pointer.size == .slice and @typeInfo(BaseT).pointer.child != u8) {
                const Elem = @typeInfo(BaseT).pointer.child;
                if (@typeInfo(Elem) == .@"struct" and Elem != Uuid and !@hasDecl(Elem, "is_validated_field") and !@hasDecl(Elem, "is_db_field")) {
                    out = out ++ &[_]FieldSchema{.{
                        .name = f.name,
                        .schema_type = "object",
                        .required = required,
                        .is_array = true,
                        .nested = extractStructFields(Elem),
                    }};
                } else {
                    out = out ++ &[_]FieldSchema{.{
                        .name = f.name,
                        .schema_type = jsonTypeFor(Elem),
                        .format = if (Elem == Uuid) "uuid" else jsonFormatFor(Elem),
                        .required = required,
                        .is_array = true,
                    }};
                }
            } else {
                out = out ++ &[_]FieldSchema{.{
                    .name = f.name,
                    .schema_type = jsonTypeFor(BaseT),
                    .format = jsonFormatFor(BaseT),
                    .required = required,
                }};
            }
        }
        return out;
    }
}

fn jsonTypeFor(comptime T: type) []const u8 {
    if (T == []const u8 or T == []u8) return "string";
    if (T == bool) return "boolean";
    return switch (@typeInfo(T)) {
        .int => "integer",
        .float => "number",
        .@"struct" => if (@hasDecl(T, "openapi_type")) T.openapi_type else if (@hasDecl(T, "is_validated_field")) "string" else "object",
        else => "string",
    };
}

fn jsonFormatFor(comptime T: type) ?[]const u8 {
    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "openapi_format")) {
        return T.openapi_format;
    }
    return null;
}

fn parseParam(comptime T: type, raw: []const u8) !T {
    if (T == []const u8) return raw;
    if (T == bool) return std.mem.eql(u8, raw, "true") or std.mem.eql(u8, raw, "1");
    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "parse")) {
        return try T.parse(raw);
    }
    return switch (@typeInfo(T)) {
        .int => try std.fmt.parseInt(T, raw, 10),
        .float => try std.fmt.parseFloat(T, raw),
        else => @compileError("Unsupported path param type: " ++ @typeName(T)),
    };
}

fn nthParamName(comptime pattern: []const u8, comptime target_index: usize) []const u8 {
    comptime {
        var it = std.mem.splitScalar(u8, pattern, '/');
        var idx: usize = 0;
        while (it.next()) |seg| {
            if (seg.len > 1 and seg[0] == ':') {
                if (idx == target_index) return seg[1..];
                idx += 1;
            }
        }
        @compileError("Handler expects more path parameters than exist in pattern: " ++ pattern);
    }
}

//! Comptime route builders (`Get`, `Post`, `Put`, `Delete`, `Include`, `Ws`) and
//! dependency-injection extractors (`Body`, `QueryParams`, `AuthUser`, `RequireRole`, path params).
//! Inspects each handler's function signature at comptime to generate both the runtime
//! `http.zig` adapter and OpenAPI 3.1 metadata with zero boilerplate.
//!
//! Zig 0.17.0 learning references:
//! - Comptime type reflection & closures: https://ziglang.org/documentation/0.17.0/#comptime
//! - `std.StaticStringMap`: https://ziglang.org/documentation/0.17.0/std/#std.static_string_map.StaticStringMap
//! - `std.heap.stackFallback`: https://ziglang.org/documentation/0.17.0/std/#std.heap.stackFallback
//!
//! Assumptions & invariants:
//! - Path patterns passed to `Get`/`Post`/`Put`/`Patch`/`Delete` are comptime literals whose
//!   `:param` segments correspond positionally to non-extractor handler parameters.
//! - Request extractors allocate request-scoped strings and decoded form/JSON data from
//!   `req.arena`, which `http.zig` resets once the response finishes.
//! - Schema metadata extraction lives in `router_meta.zig` and is re-exported here so
//!   public imports (`korent.RouteMeta`, `korent.FieldSchema`, etc.) remain unchanged.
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
//!    - `router_meta.extractMeta(pattern, handler)` inspects the same parameter and return types
//!      to produce `RouteMeta` consumed by `docs/openapi.zig`, `docs/tsgen.zig`, and `docs/valibot.zig`.
//! 3. **Adding a new extractor**: Define a struct with a unique `pub const is_<name>_extractor = true`,
//!    handle it in both `wrap` (runtime extraction) and `router_meta.extractMeta` (schema metadata),
//!    and re-export it in `src/root.zig`.

const std = @import("std");
const httpz = @import("httpz");
const config = @import("config.zig");
const Context = @import("context.zig").Context;
const encoding = @import("encoding.zig");
const Handler = @import("server.zig").Handler;
const router_meta = @import("router_meta.zig");
const validation = @import("../validation/fields.zig");
const xml_mod = @import("xml.zig");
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
///
/// Deserializes JSON into `req.arena`, runs `validation.validateStruct`, and automatically
/// returns `400` on malformed JSON or `422` with structured field errors on validation failure.
///
/// Example:
/// ```zig
/// fn createPost(ctx: *korent.Context, body: korent.Body(CreatePost)) !korent.Created(Post) {
///     const title = body.data.title.value;
///     // ...
/// }
/// ```
pub fn Body(comptime T: type) type {
    return struct {
        pub const is_body_extractor = true;
        pub const Inner = T;
        /// Automatically unwrapped request data (plain Zig types: `[]const u8`, `i64`, `bool`, `?T`, etc.).
        data: validation.Unwrapped(T),
        /// Original validated struct `T` with field wrappers intact.
        raw: T,

        /// Returns `self.data` (kept for compatibility with `body.unwrap()`).
        pub fn unwrap(self: @This()) validation.Unwrapped(T) {
            return self.data;
        }
    };
}

/// XML (`application/xml` or `text/xml`) request body extractor (`body: korent.XmlBody(CreateUser)`).
/// Parses XML elements into `T`, runs `validation.validateStruct`, and short-circuits
/// with `400` (malformed/missing XML) or `422` (validation errors).
pub fn XmlBody(comptime T: type) type {
    return struct {
        pub const is_xml_body_extractor = true;
        pub const Inner = T;
        /// Automatically unwrapped request data (plain Zig types).
        data: validation.Unwrapped(T),
        /// Original validated struct `T` with field wrappers intact.
        raw: T,

        /// Returns `self.data` (kept for compatibility with `body.unwrap()`).
        pub fn unwrap(self: @This()) validation.Unwrapped(T) {
            return self.data;
        }
    };
}

/// HTML form (`application/x-www-form-urlencoded`) body extractor (`form: korent.Form(LoginForm)`).
/// Percent-decodes key-value pairs into `T`, runs `validation.validateStruct`, and short-circuits
/// with `400` (missing/invalid field) or `422` (validation errors).
pub fn Form(comptime T: type) type {
    return struct {
        pub const is_form_extractor = true;
        pub const Inner = T;
        /// Automatically unwrapped form data (plain Zig types).
        data: validation.Unwrapped(T),
        /// Original validated struct `T` with field wrappers intact.
        raw: T,

        /// Returns `self.data` (kept for compatibility with `form.unwrap()`).
        pub fn unwrap(self: @This()) validation.Unwrapped(T) {
            return self.data;
        }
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

/// Typed URL query string extractor (`q: korent.QueryParams(ListQuery)`).
///
/// Parses query parameters into `T` (supporting optionals, defaults, integers, booleans,
/// UUIDs, and validated fields) and runs `validation.validateStruct`.
///
/// Example:
/// ```zig
/// const ListQuery = struct { page: usize = 1, per_page: usize = 20, search: ?[]const u8 = null };
/// fn listPosts(ctx: *korent.Context, q: korent.QueryParams(ListQuery)) !korent.Page(Post) {
///     return korent.Query(Post).fromDatabase(ctx.db).paginate(q.data.page, q.data.per_page);
/// }
/// ```
pub fn QueryParams(comptime T: type) type {
    return struct {
        pub const is_query_extractor = true;
        pub const Inner = T;
        /// Automatically unwrapped query data (plain Zig types).
        data: validation.Unwrapped(T),
        /// Original validated struct `T` with field wrappers intact.
        raw: T,

        /// Returns `self.data` (kept for compatibility with `q.unwrap()`).
        pub fn unwrap(self: @This()) validation.Unwrapped(T) {
            return self.data;
        }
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

            const claims = jwt.verifyLeaky(ctx.arena, ctx.io, auth_cfg.jwt_secret, token) catch return true;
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

pub const ParamMeta = router_meta.ParamMeta;
pub const FieldSchema = router_meta.FieldSchema;
pub const ResponseSchema = router_meta.ResponseSchema;
pub const RouteMeta = router_meta.RouteMeta;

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
                    .response = comptime router_meta.extractResponseSchema(T),
                    .requires_auth = p.meta.requires_auth,
                    .tag = p.meta.tag,
                    .tags = p.meta.tags,
                    .name = p.meta.name,
                },
            } },
            .include => unreachable,
        };
    }

    /// Automatically emits `event_name` to registered observable listeners whenever this route
    /// succeeds (`res.status < 400`), passing the response body as `event.payload`.
    ///
    /// Example:
    /// ```zig
    /// korent.Post("/register", register).emit("user_registered")
    /// ```
    pub fn emit(comptime self: Route, comptime event_name: []const u8) Route {
        return self.emitMany(&.{event_name});
    }

    /// Alias for `.emit(event_name)` (matches Ravyn's `@observable(send=[...])` naming).
    pub fn send(comptime self: Route, comptime event_name: []const u8) Route {
        return self.emit(event_name);
    }

    /// Automatically emits one or more events to registered observable listeners whenever this route
    /// succeeds (`res.status < 400`), passing the response body as `event.payload`.
    ///
    /// Example:
    /// ```zig
    /// korent.Post("/register", register).emitMany(&.{ "user_registered", "analytics.signup" })
    /// ```
    pub fn emitMany(comptime self: Route, comptime event_names: []const []const u8) Route {
        return switch (self) {
            .path => |p| blk: {
                const inner_action = p.action;
                const Wrapper = struct {
                    fn call(h: *Handler, req: *httpz.Request, res: *httpz.Response) anyerror!void {
                        try inner_action(h, req, res);
                        if (res.status < 400) {
                            if (h.events) |bus| {
                                var ctx = h.makeContext(req, res);
                                const payload = if (res.buffer.written().len > 0) res.buffer.written() else res.body;
                                inline for (event_names) |ev| {
                                    bus.emitWithContext(&ctx, ev, payload) catch {};
                                }
                            }
                        }
                    }
                };
                break :blk .{ .path = .{
                    .method = p.method,
                    .pattern = p.pattern,
                    .action = Wrapper.call,
                    .meta = p.meta,
                } };
            },
            .include => @compileError("Route.emit() / Route.emitMany() can only be called on a leaf route, not an Include() group"),
        };
    }
};

/// Registers an HTTP `GET` route with comptime handler wrapping and OpenAPI metadata inference.
///
/// Example:
/// ```zig
/// korent.Get("/posts/:id", getPost).name("posts.show").tag("Posts")
/// ```
pub fn Get(comptime pattern: []const u8, comptime handler: anytype) Route {
    return methodRoute(.GET, pattern, handler);
}

/// Registers an HTTP `POST` route with comptime handler wrapping and OpenAPI metadata inference.
///
/// Example:
/// ```zig
/// korent.Post("/posts", createPost).tag("Posts")
/// ```
pub fn Post(comptime pattern: []const u8, comptime handler: anytype) Route {
    return methodRoute(.POST, pattern, handler);
}

/// Registers an HTTP `PUT` route with comptime handler wrapping and OpenAPI metadata inference.
///
/// Example:
/// ```zig
/// korent.Put("/posts/:id", replacePost).tag("Posts")
/// ```
pub fn Put(comptime pattern: []const u8, comptime handler: anytype) Route {
    return methodRoute(.PUT, pattern, handler);
}

/// Registers an HTTP `PATCH` route with comptime handler wrapping and OpenAPI metadata inference.
///
/// Example:
/// ```zig
/// korent.Patch("/posts/:id", updatePost).tag("Posts")
/// ```
pub fn Patch(comptime pattern: []const u8, comptime handler: anytype) Route {
    return methodRoute(.PATCH, pattern, handler);
}

/// Registers an HTTP `DELETE` route with comptime handler wrapping and OpenAPI metadata inference.
///
/// Example:
/// ```zig
/// korent.Delete("/posts/:id", deletePost).tag("Posts")
/// ```
pub fn Delete(comptime pattern: []const u8, comptime handler: anytype) Route {
    return methodRoute(.DELETE, pattern, handler);
}

fn methodRoute(comptime method: httpz.Method, comptime pattern: []const u8, comptime handler: anytype) Route {
    return .{ .path = .{
        .method = method,
        .pattern = pattern,
        .action = wrap(pattern, handler),
        .meta = comptime router_meta.extractMeta(pattern, handler),
    } };
}

/// Converts a comptime tuple of routes into a `[]const Route` slice for `Config.routes` or `Include(...)`.
///
/// Example:
/// ```zig
/// const api_routes = korent.Routes(.{
///     korent.Get("/health", health),
///     korent.Include("/api/v1", v1_routes),
/// });
/// ```
pub fn Routes(comptime routes: anytype) []const Route {
    @setEvalBranchQuota(500_000);
    const tuple = switch (@typeInfo(@TypeOf(routes))) {
        .@"struct" => |t| if (t.is_tuple) t else @compileError("Routes() expects a tuple literal"),
        else => @compileError("Routes() expects a tuple literal"),
    };

    const RouteStorage = struct {
        const items: [tuple.field_names.len]Route = blk: {
            @setEvalBranchQuota(500_000);
            var result: [tuple.field_names.len]Route = undefined;
            for (tuple.field_names, tuple.field_types, 0..) |field_name, field_type, i| {
                if (field_type != Route) @compileError("Routes() items must be Route values");
                result[i] = @field(routes, field_name);
            }
            break :blk result;
        };
    };

    return &RouteStorage.items;
}

/// Mounts a group of child `routes` under a shared URL `prefix` (e.g. `"/api/v1"`).
///
/// Chain `.tag("...")` or `.name("...")` to tag or prefix all nested routes, or wrap with `Guard(...)`.
///
/// Example:
/// ```zig
/// korent.Include("/api/v1/posts", post_routes).tag("Posts").name("posts")
/// ```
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
                    var ctx = h.makeContext(req, res);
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
            var ctx = h.makeContext(req, res);
            var args: std.meta.ArgsTuple(@TypeOf(handler)) = undefined;
            comptime var param_idx: usize = 0;

            inline for (fn_info.param_types, 0..) |maybe_param_t, i| {
                const ParamT = maybe_param_t.?;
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
                    const claims = jwt.verifyLeaky(req.arena, h.io, auth_cfg.jwt_secret, token) catch |err| {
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
                    args[i] = .{ .data = validation.unwrap(parsed), .raw = parsed };
                } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_body_extractor")) {
                    const is_xml_ct = if (req.header("content-type")) |ct|
                        (std.mem.indexOf(u8, ct, "application/xml") != null or std.mem.indexOf(u8, ct, "text/xml") != null)
                    else
                        false;

                    const parsed = if (is_xml_ct) blk: {
                        const raw_body = req.body() orelse {
                            return ctx.status(400, .{ .detail = "Request body is required" });
                        };
                        break :blk xml_mod.parse(ParamT.Inner, req.arena, raw_body) catch |err| {
                            return ctx.status(400, .{ .detail = switch (err) {
                                error.MissingXmlField => "Missing required XML field",
                                error.InvalidXmlValue => "Invalid XML field value",
                                else => "Invalid XML payload",
                            } });
                        };
                    } else req.json(ParamT.Inner) catch {
                        return ctx.status(400, .{ .detail = "Invalid JSON payload" });
                    } orelse {
                        return ctx.status(400, .{ .detail = "Request body is required" });
                    };

                    var errors: std.ArrayList(validation.FieldError) = .empty;
                    try validation.validateStruct(req.arena, parsed, "", &errors);
                    if (errors.items.len > 0) {
                        return ctx.status(422, .{ .detail = "Validation failed", .errors = errors.items });
                    }
                    args[i] = .{ .data = validation.unwrap(parsed), .raw = parsed };
                } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_xml_body_extractor")) {
                    const raw_body = req.body() orelse {
                        return ctx.status(400, .{ .detail = "Request body is required" });
                    };
                    const parsed = xml_mod.parse(ParamT.Inner, req.arena, raw_body) catch |err| {
                        return ctx.status(400, .{ .detail = switch (err) {
                            error.MissingXmlField => "Missing required XML field",
                            error.InvalidXmlValue => "Invalid XML field value",
                            else => "Invalid XML payload",
                        } });
                    };

                    var errors: std.ArrayList(validation.FieldError) = .empty;
                    try validation.validateStruct(req.arena, parsed, "", &errors);
                    if (errors.items.len > 0) {
                        return ctx.status(422, .{ .detail = "Validation failed", .errors = errors.items });
                    }
                    args[i] = .{ .data = validation.unwrap(parsed), .raw = parsed };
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
                    args[i] = .{ .data = validation.unwrap(parsed), .raw = parsed };
                } else if (@typeInfo(ParamT) == .@"struct" and @hasDecl(ParamT, "is_named_param_extractor")) {
                    const raw = req.param(ParamT.name) orelse {
                        return ctx.status(400, .{ .detail = "Missing path parameter: " ++ ParamT.name });
                    };
                    const val = parseParam(ParamT.Inner, raw) catch {
                        return ctx.status(400, .{ .detail = "Invalid type for parameter: " ++ ParamT.name });
                    };
                    args[i] = .{ .value = val };
                } else {
                    const name = comptime router_meta.nthParamName(pattern, param_idx);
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

const QueryParseError = error{ MissingQueryParam, InvalidQueryParam };

fn parseQueryStruct(comptime T: type, qs: anytype) QueryParseError!T {
    const s = @typeInfo(T).@"struct";
    var out: T = undefined;
    inline for (s.field_names, s.field_types, s.field_attrs) |field_name, FieldT, attr| {
        const is_opt = @typeInfo(FieldT) == .optional;
        const BaseT = if (is_opt) @typeInfo(FieldT).optional.child else FieldT;

        if (qs.get(field_name)) |raw| {
            const parsed = parseQueryScalar(BaseT, raw) catch return error.InvalidQueryParam;
            @field(out, field_name) = parsed;
        } else if (attr.default_value_ptr) |def_ptr| {
            const def: *const FieldT = @ptrCast(@alignCast(def_ptr));
            @field(out, field_name) = def.*;
        } else if (is_opt) {
            @field(out, field_name) = null;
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

/// Decodes an `application/x-www-form-urlencoded` component (`+` -> space, `%XX` -> byte).
/// Returns the input slice directly without allocating when no `+` or `%` is present.
pub fn urlDecodeForm(allocator: std.mem.Allocator, input: []const u8) std.mem.Allocator.Error![]const u8 {
    var i = std.mem.indexOfAny(u8, input, "+%") orelse return input;

    var out = try allocator.alloc(u8, input.len);
    errdefer allocator.free(out);
    @memcpy(out[0..i], input[0..i]);
    var out_len: usize = i;

    while (i < input.len) {
        const next_special = std.mem.indexOfAnyPos(u8, input, i, "+%") orelse {
            const tail = input[i..];
            @memcpy(out[out_len .. out_len + tail.len], tail);
            out_len += tail.len;
            break;
        };
        if (next_special > i) {
            const plain = input[i..next_special];
            @memcpy(out[out_len .. out_len + plain.len], plain);
            out_len += plain.len;
            i = next_special;
        }
        if (input[i] == '+') {
            out[out_len] = ' ';
            out_len += 1;
            i += 1;
        } else if (i + 2 < input.len) {
            const hi = encoding.hex_nibble[input[i + 1]];
            const lo = encoding.hex_nibble[input[i + 2]];
            if (hi != encoding.invalid_hex_nibble and lo != encoding.invalid_hex_nibble) {
                out[out_len] = (hi << 4) | lo;
                out_len += 1;
                i += 3;
                continue;
            }
            out[out_len] = '%';
            out_len += 1;
            i += 1;
        } else {
            out[out_len] = '%';
            out_len += 1;
            i += 1;
        }
    }
    return allocator.realloc(out, out_len);
}

/// Parses an `application/x-www-form-urlencoded` body into a typed Zig struct `T`.
/// Uses a comptime `StaticStringMap` of `T`'s fields so no heap hash map is allocated,
/// and decodes keys/scalars through a stack-backed scratch arena.
pub fn parseFormStruct(comptime T: type, allocator: std.mem.Allocator, raw_body: []const u8) FormParseError!T {
    const s = @typeInfo(T).@"struct";
    if (s.field_names.len == 0) return .{};

    const field_map = comptime blk: {
        var entries: [s.field_names.len]struct { []const u8, usize } = undefined;
        for (s.field_names, 0..) |field_name, idx| {
            entries[idx] = .{ field_name, idx };
        }
        break :blk std.StaticStringMap(usize).initComptime(entries);
    };

    var raw_values: [s.field_names.len]?[]const u8 = @splat(null);
    var scratch_buf: [512]u8 = undefined;
    var scratch_sfa = std.heap.BufferFirstAllocator.init(&scratch_buf, allocator);
    var scratch_arena = std.heap.ArenaAllocator.init(scratch_sfa.allocator());
    defer scratch_arena.deinit();
    const scratch = scratch_arena.allocator();

    if (raw_body.len > 0) {
        var pairs = std.mem.splitScalar(u8, raw_body, '&');
        while (pairs.next()) |pair| {
            if (pair.len == 0) continue;
            const eq = std.mem.indexOfScalar(u8, pair, '=');
            const raw_key = if (eq) |idx| pair[0..idx] else pair;
            const raw_val = if (eq) |idx| pair[idx + 1 ..] else "";
            const key = try urlDecodeForm(scratch, raw_key);
            if (field_map.get(key)) |idx| {
                raw_values[idx] = raw_val;
            }
        }
    }

    var out: T = undefined;
    inline for (s.field_names, s.field_types, s.field_attrs, 0..) |field_name, FieldT, attr, idx| {
        const is_opt = @typeInfo(FieldT) == .optional;
        const BaseT = if (is_opt) @typeInfo(FieldT).optional.child else FieldT;

        if (raw_values[idx]) |raw_val| {
            const InnerT = if (@typeInfo(BaseT) == .@"struct" and @hasDecl(BaseT, "is_validated_field") and @hasField(BaseT, "value"))
                @TypeOf(@as(BaseT, undefined).value)
            else
                BaseT;
            const borrows_output = comptime (InnerT == []const u8 or InnerT == []u8);
            const val_alloc = if (borrows_output) allocator else scratch;
            const decoded_val = try urlDecodeForm(val_alloc, raw_val);
            @field(out, field_name) = parseQueryScalar(BaseT, decoded_val) catch return error.InvalidFormField;
        } else if (attr.default_value_ptr) |def_ptr| {
            const def: *const FieldT = @ptrCast(@alignCast(def_ptr));
            @field(out, field_name) = def.*;
        } else if (is_opt) {
            @field(out, field_name) = null;
        } else {
            return error.MissingFormField;
        }
    }
    return out;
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

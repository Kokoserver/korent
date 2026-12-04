const std = @import("std");
const korent = @import("korent");

test "toOpenApiPath converts colon params to braces" {
    const allocator = std.testing.allocator;
    const converted = try korent.openapi.toOpenApiPath(allocator, "/users/:user_id/posts/:post_id");
    defer allocator.free(converted);
    try std.testing.expectEqualStrings("/users/{user_id}/posts/{post_id}", converted);
}

test "buildSpecJson documents QueryParams and RequireRole security" {
    const allocator = std.testing.allocator;
    const ListQ = struct {
        page: usize = 1,
        q: ?[]const u8 = null,
    };
    const handler = struct {
        fn call(_: *korent.Context, _: korent.RequireRole("admin"), _: korent.QueryParams(ListQ)) !void {}
    }.call;

    const routes = &[_]korent.Route{
        korent.Get("/admin/items", handler),
    };
    const spec = try korent.openapi.buildSpecJson(allocator, .{ .title = "Test" }, routes, true);
    defer allocator.free(spec);

    try std.testing.expect(std.mem.indexOf(u8, spec, "\"in\": \"query\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, spec, "\"name\": \"page\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, spec, "\"BearerAuth\"") != null);
}

test "Route.returns(T) emits OpenAPI response schema, omits hidden fields, and generates TypeScript client" {
    const allocator = std.testing.allocator;
    const v = korent.validation;

    const UserResp = struct {
        pub const hidden = &.{"password_hash"};
        id: korent.Uuid,
        email: []const u8,
        password_hash: []const u8,
        active: bool,
    };

    const CreateUserReq = struct {
        email: v.EmailField,
        age: v.IntField(.{ .min = 18, .max = 120 }),
    };

    const H = struct {
        fn list(_: *korent.Context) !void {}
        fn create(_: *korent.Context, _: korent.Body(CreateUserReq)) !void {}
        fn getById(_: *korent.Context, _: korent.Uuid) !void {}
    };

    const routes = &[_]korent.Route{
        korent.Get("/users", H.list).returns([]UserResp),
        korent.Post("/users", H.create).returns(UserResp),
        korent.Get("/users/:id", H.getById).returns(UserResp),
    };

    // 1. OpenAPI includes response schema and omits `password_hash`
    const spec = try korent.openapi.buildSpecJson(allocator, .{ .title = "API" }, routes, false);
    defer allocator.free(spec);
    try std.testing.expect(std.mem.indexOf(u8, spec, "\"type\": \"array\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, spec, "\"email\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, spec, "password_hash") == null);

    // 2. TypeScript client generator emits typed interfaces, KorentError, toFieldErrors, and methods
    const ts = try korent.tsgen.generateTsClient(allocator, routes, "http://127.0.0.1:8080");
    defer allocator.free(ts);

    try std.testing.expect(std.mem.indexOf(u8, ts, "export class KorentError") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "export function toFieldErrors") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "export type GetUsersResponse = {") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "}[];") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "export interface PostUsersBody") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "export interface GetUsersByIdParams") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "getUsers(): Promise<GetUsersResponse>") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "postUsers(body: PostUsersBody): Promise<PostUsersResponse>") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "getUsersById(params: GetUsersByIdParams): Promise<GetUsersByIdResponse>") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "credentials = opts.credentials ?? 'include'") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "refreshPath?: string;") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "onAuthFailure?: () => void;") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "let refreshInFlight: Promise<boolean> | null = null;") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "res.status === 401 && !retried && path !== refreshPath") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "password_hash") == null);
}

test "valibot.generateValibotSchemas emits Valibot v1 schemas for SvelteKit Remote Functions" {
    const allocator = std.testing.allocator;
    const v = korent.validation;

    const CreateProfileReq = struct {
        email: v.EmailField,
        username: v.StringField(.{ .min_len = 3, .max_len = 30 }),
        age: v.IntField(.{ .min = 18, .max = 120, .type = u8 }),
        role: v.ChoiceField(&.{ "user", "admin" }),
        website: ?v.UrlField = null,
    };

    const ProfileResp = struct {
        pub const hidden = &.{"secret_key"};
        id: korent.Uuid,
        username: []const u8,
        secret_key: []const u8,
    };

    const H = struct {
        fn create(_: *korent.Context, _: korent.Body(CreateProfileReq)) !void {}
    };

    const routes = &[_]korent.Route{
        korent.Post("/profiles", H.create).returns(ProfileResp),
    };

    const code = try korent.valibot.generateValibotSchemas(allocator, routes);
    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "import * as v from 'valibot';") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "export const PostProfilesBodySchema = v.object({") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "email: v.pipe(v.string(), v.email(), v.maxLength(254)),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "username: v.pipe(v.string(), v.minLength(3), v.maxLength(30)),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "age: v.pipe(v.number(), v.integer(), v.minValue(18), v.maxValue(120)),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "role: v.picklist(['user', 'admin']),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "website: v.optional(v.pipe(v.string(), v.url())),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "export type PostProfilesBody = v.InferOutput<typeof PostProfilesBodySchema>;") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "id: v.pipe(v.string(), v.uuid()),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "secret_key") == null);
}

test "typed handler return types auto-infer OpenAPI, TypeScript, and HTTP responses without .returns()" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const MeResp = struct {
        id: i64,
        email: []const u8,
    };
    const SessionResp = struct {
        id: []const u8,
        active: bool,
    };

    const H = struct {
        fn me(_: *korent.Context) !MeResp {
            return .{ .id = 1, .email = "ada@korent.dev" };
        }
        fn sessions(_: *korent.Context) ![]const SessionResp {
            return &.{.{ .id = "s1", .active = true }};
        }
        fn register(_: *korent.Context) !korent.Created(MeResp) {
            return .{ .data = .{ .id = 2, .email = "new@korent.dev" } };
        }
        fn logout(_: *korent.Context) !korent.NoContent {
            return .{};
        }
        fn missing(_: *korent.Context) !MeResp {
            return error.NotFound;
        }
    };

    const routes = &[_]korent.Route{
        korent.Get("/api/v1/auth/me", H.me),
        korent.Get("/api/v1/auth/me/sessions", H.sessions),
        korent.Post("/api/v1/auth/register", H.register),
        korent.Post("/api/v1/auth/logout", H.logout),
    };

    // 1. TypeScript client automatically infers response types & Promise<void> with ZERO .returns() calls
    const ts = try korent.tsgen.generateTsClient(allocator, routes, "http://127.0.0.1:8080");
    defer allocator.free(ts);

    try std.testing.expect(std.mem.indexOf(u8, ts, "getApiV1AuthMe(): Promise<GetApiV1AuthMeResponse>") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "getApiV1AuthMeSessions(): Promise<GetApiV1AuthMeSessionsResponse>") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "postApiV1AuthRegister(): Promise<PostApiV1AuthRegisterResponse>") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "postApiV1AuthLogout(): Promise<void>") != null);

    // 2. Runtime TestClient verifies 200, 201, 204, and mapped 404 errors
    var client = korent.TestClient.init(allocator, .{ .io = io });

    const r1 = try client.call(routes[0], .{});
    defer allocator.free(r1.body);
    try std.testing.expectEqual(@as(u16, 200), r1.status);
    try std.testing.expect(std.mem.indexOf(u8, r1.body, "\"ada@korent.dev\"") != null);

    const r2 = try client.call(routes[2], .{});
    defer allocator.free(r2.body);
    try std.testing.expectEqual(@as(u16, 201), r2.status);

    const r3 = try client.call(routes[3], .{});
    defer allocator.free(r3.body);
    try std.testing.expectEqual(@as(u16, 204), r3.status);

    const r4 = try client.call(korent.Get("/missing", H.missing), .{});
    defer allocator.free(r4.body);
    try std.testing.expectEqual(@as(u16, 404), r4.status);
}

test "Result(T), Param, Guard on Include, JsonObjectField, and TestClient.headers work together" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const Project = struct {
        id: []const u8,
        tenant: []const u8,
        metadata: korent.validation.JsonObjectField,
    };

    const H = struct {
        fn checkApiKey(ctx: *korent.Context) !bool {
            const key = ctx.header("x-api-key") orelse {
                try ctx.unauthorized("Missing API key");
                return false;
            };
            if (!std.mem.eql(u8, key, "secret-123")) {
                try ctx.forbidden("Invalid API key");
                return false;
            }
            return true;
        }

        fn getProject(
            _: *korent.Context,
            tenant: korent.Param("tenant_slug", []const u8),
            id: []const u8,
        ) !korent.Result(Project) {
            if (std.mem.eql(u8, id, "missing")) return .notFound("Project not found");
            return .ok(.{
                .id = id,
                .tenant = tenant.value,
                .metadata = .{ .map = .empty },
            });
        }
    };

    const tenant_group = korent.Guard(H.checkApiKey, korent.Include("/api/v1/tenants/:tenant_slug", korent.Routes(.{
        korent.Get("/projects/:id", H.getProject),
    })));
    const routes = &[_]korent.Route{tenant_group};

    // 1. gen:ts inherits :tenant_slug from Include prefix, emits Result(Project) response & Record<string, unknown>
    const ts = try korent.tsgen.generateTsClient(allocator, routes, "http://127.0.0.1:8080");
    defer allocator.free(ts);
    try std.testing.expect(std.mem.indexOf(u8, ts, "tenant_slug: string;") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "id: string;") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "metadata: Record<string, unknown>;") != null);
    try std.testing.expect(std.mem.indexOf(u8, ts, "Promise<GetApiV1TenantsByTenantSlugProjectsByIdResponse>") != null);

    // 2. Runtime Guard + arbitrary .headers + multi-.params + Result(T) early .notFound vs .ok
    var client = korent.TestClient.init(allocator, .{ .io = io });
    const child_route = tenant_group.include.routes[0];

    const unauth = try client.call(child_route, .{
        .params = &.{ .{ "tenant_slug", "acme" }, .{ "id", "p1" } },
    });
    defer allocator.free(unauth.body);
    try std.testing.expectEqual(@as(u16, 401), unauth.status);

    const not_found = try client.call(child_route, .{
        .headers = &.{.{ "x-api-key", "secret-123" }},
        .params = &.{ .{ "tenant_slug", "acme" }, .{ "id", "missing" } },
    });
    defer allocator.free(not_found.body);
    try std.testing.expectEqual(@as(u16, 404), not_found.status);
    try std.testing.expect(std.mem.indexOf(u8, not_found.body, "Project not found") != null);

    const ok_res = try client.call(child_route, .{
        .headers = &.{.{ "x-api-key", "secret-123" }},
        .params = &.{ .{ "tenant_slug", "acme" }, .{ "id", "p1" } },
    });
    defer allocator.free(ok_res.body);
    try std.testing.expectEqual(@as(u16, 200), ok_res.status);
    try std.testing.expect(std.mem.indexOf(u8, ok_res.body, "\"tenant\":\"acme\"") != null);
}

test "OpenAPI groups routes into Scalar sidebar tags automatically and via .tagged()" {
    const allocator = std.testing.allocator;
    const H = struct {
        fn ok(_: *korent.Context) !void {}
    };

    const routes = &[_]korent.Route{
        korent.Get("/", H.ok),
        korent.Include("/api/v1/auth", korent.Routes(.{
            korent.Post("/login", H.ok),
            korent.Get("/me/sessions", H.ok),
        })),
        korent.Include("/api/v1/tenants/:tenant_slug", korent.Routes(.{
            korent.Get("/projects", H.ok),
            korent.Get("/galleries", H.ok),
        })),
        korent.Include("/api/v1/billing", korent.Routes(.{
            korent.Get("/invoices", H.ok).tag("Invoices"),
        })).tags(&.{ "Billing & Plans", "Finance" }),
    };

    const spec = try korent.openapi.buildSpecJson(allocator, .{ .title = "SaaS API" }, routes, false);
    defer allocator.free(spec);

    try std.testing.expect(std.mem.indexOf(u8, spec, "\"General\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, spec, "\"Auth\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, spec, "\"Projects\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, spec, "\"Galleries\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, spec, "\"Billing & Plans\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, spec, "\"Finance\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, spec, "\"Invoices\"") != null);
}

import type { DocPage } from './types';

export const tutorialDocs: DocPage[] = [
	{
		slug: 'path-parameters',
		title: 'Path Parameters',
		group: 'User Guide',
		description:
			'Declare typed path parameters directly in handler arguments. Korent parses them automatically, returns 400 on invalid types, and documents them in OpenAPI.',
		sections: [
			{
				id: 'typed-path-params',
				heading: 'Path Parameters with Types',
				paragraphs: [
					'Declare path segments with `:name` in the route pattern, for example `"/items/:item_id"`. Add a typed parameter to your handler signature. Korent uses that type to parse the path segment when a request arrives.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Typed integer path parameter',
						code: `const ItemOut = struct {
    item_id: i64,
};

fn readItem(_: *korent.Context, item_id: i64) !ItemOut {
    return .{ .item_id = item_id };
}

// Mount in routes:
korent.Get("/items/:item_id", readItem)`
					},
					{
						lang: 'http',
						title: 'Valid request → 200 OK',
						code: `GET /items/42 HTTP/1.1

HTTP/1.1 200 OK
Content-Type: application/json

{"item_id": 42}`
					},
					{
						lang: 'http',
						title: 'Invalid type → Automatic 400 Bad Request',
						code: `GET /items/foo HTTP/1.1

HTTP/1.1 400 Bad Request
Content-Type: application/json

{"detail": "Invalid path parameter"}`
					}
				],
				callouts: [
					{
						kind: 'info',
						title: 'Automatic data conversion & OpenAPI',
						body: 'Because `item_id` has type `i64`, Korent validates that the segment is a valid signed 64-bit integer before your handler even runs, and declares `item_id` with `type: integer` in `/openapi.json`.'
					}
				]
			},
			{
				id: 'supported-types',
				heading: 'Supported Path Parameter Types',
				paragraphs: [
					'Korent supports primitive integers, UUIDs, string slices, and explicit named parameters:'
				],
				table: {
					headers: ['Zig Type', 'Example URL Segment', 'OpenAPI Type'],
					rows: [
						['`i64`, `u64`, `i32`, `u32`, `usize`', '`/items/42`', '`integer`'],
						['`korent.Uuid`', '`/users/550e8400-e29b-41d4-a716-446655440000`', '`string` (`format: uuid`)'],
						['`[]const u8`', '`/files/report.pdf`', '`string`'],
						['`korent.Param("name", T)`', '`/tenants/acme/posts/9`', 'Explicitly binds `:name` by name']
					]
				}
			},
			{
				id: 'named-and-inherited',
				heading: 'Named Parameters & Multi-Tenant Prefixes',
				paragraphs: [
					'When a route has multiple path parameters, or inherits a parameter from a parent `korent.Include("/api/v1/tenants/:tenant_slug", ...)` group, use `korent.Param("name", T)` so the binding is explicit and self-documenting.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Explicit Param("name", T) with inherited prefix',
						code: `fn getTenantInvoice(
    _: *korent.Context,
    tenant: korent.Param("tenant_slug", []const u8),
    invoice_id: korent.Param("id", korent.Uuid),
) !InvoiceOut {
    const slug = tenant.value;
    const id = invoice_id.value;
    // Fetch invoice scoped to tenant...
    return .{ .tenant = slug, .id = id };
}

// Mounted inside a prefix group:
korent.Include("/api/v1/tenants/:tenant_slug", .{
    korent.Get("/invoices/:id", getTenantInvoice),
})`
					}
				],
				callouts: [
					{
						kind: 'warning',
						title: 'Route order matters',
						body: 'Put `korent.Get("/users/me", currentUser)` before `korent.Get("/users/:id", getUser)` in the route list. Request `/users/me` to exercise the fixed path and `/users/42` to exercise the parameter.'
					}
				]
			}
		]
	},
	{
		slug: 'query-parameters',
		title: 'Query Parameters',
		group: 'User Guide',
		description:
			'Parse, default, and type-check URL query strings (`?page=2&limit=20&published=true`) using `korent.QueryParams(T)`.',
		sections: [
			{
				id: 'query-params-struct',
				heading: 'Declare Typed Query Parameters',
				paragraphs: [
					'Wrap a Zig struct in `korent.QueryParams(T)` in your handler signature. Fields with Zig defaults are optional in the URL. An omitted `?T` field defaults to `null`. A non-optional field without a default is required.',
					'Korent automatically unwraps validator-backed fields onto `query.data` as plain Zig values. Fields that already use plain types retain those types.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Typed query parameters with defaults and optionals',
						code: `const ListItemsQuery = struct {
    skip: u32 = 0,
    limit: u32 = 20,
    q: ?[]const u8 = null,
    active_only: bool = true,
};

fn listItems(ctx: *korent.Context, query: korent.QueryParams(ListItemsQuery)) !void {
    try ctx.ok(.{
        .skip = query.data.skip,
        .limit = query.data.limit,
        .q = query.data.q,
        .active_only = query.data.active_only,
    });
}

// Mount:
korent.Get("/items", listItems)`
					},
					{
						lang: 'http',
						title: 'Example requests',
						code: `GET /items HTTP/1.1
# -> {"skip": 0, "limit": 20, "q": null, "active_only": true}

GET /items?skip=40&limit=10&q=keyboard&active_only=false HTTP/1.1
# -> {"skip": 40, "limit": 10, "q": "keyboard", "active_only": false}`
					}
				],
				steps: [
					{
						title: 'Default values make parameters optional',
						detail: '`skip: u32 = 0` and `limit: u32 = 20` automatically fall back to `0` and `20` when omitted from the query string.'
					},
					{
						title: 'Optional `?T` fields represent nullable filters',
						detail: '`q: ?[]const u8 = null` is `null` unless `?q=...` is present in the URL.'
					},
					{
						title: 'Booleans accept natural string values',
						detail: '`bool` fields parse `true`/`1` as `true` and `false`/`0` as `false`.'
					},
					{
						title: 'Required query parameters',
						detail: 'Declare a field without a default, such as `org_id: korent.Uuid`, to require it. Omitting it returns `400` with `{"detail":"Missing required query parameter"}`. A malformed UUID returns `400` with `{"detail":"Invalid query parameter"}`.'
					}
				]
			},
			{
				id: 'combining-extractors',
				heading: 'Combine Path, Query & Body Parameters',
				paragraphs: [
					'You can combine path parameters, `QueryParams(T)`, `Body(T)`, and auth extractors in the same handler signature. Korent inspects each parameter type at compile time and resolves them in order.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Path + Query + Body together',
						code: `const SearchQuery = struct {
    include_archived: bool = false,
};

fn searchProjectItems(
    ctx: *korent.Context,
    project_id: korent.Uuid,
    q: korent.QueryParams(SearchQuery),
    user: korent.AuthUser,
) !void {
    try ctx.ok(.{
        .project_id = project_id,
        .include_archived = q.data.include_archived,
        .requested_by = user.sub,
    });
}`
					}
				],
				callouts: [
					{
						kind: 'tip',
						title: 'Ad-hoc query lookup',
						body: 'If you ever need a dynamic query key not known at compile time, read it directly from the underlying request via `ctx.req.query()`.'
					}
				]
			}
		]
	},
	{
		slug: 'request-body',
		title: 'Request Body & Validation',
		group: 'User Guide',
		description:
			'Parse JSON request bodies with `korent.Body(T)`, enforce constraints with built-in comptime field validators, write cross-field checks, and return structured `422 Unprocessable Entity` errors automatically.',
		sections: [
			{
				id: 'body-extractor',
				heading: 'Declare a JSON Request Body',
				paragraphs: [
					'When a client sends JSON in a `POST`, `PUT`, or `PATCH` request, declare a Zig struct and wrap it in `korent.Body(T)`. Korent parses, validates, and automatically unwraps the payload onto `body.data` as plain Zig values before calling your handler.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Validated request body with korent.Body(T)',
						code: `const v = korent.validation;

const CreateUserInput = struct {
    username: v.StringField(.{ .min_len = 3, .max_len = 30 }),
    email: v.EmailField,
    age: v.IntField(.{ .min = 18, .max = 120 }),
    website: ?v.UrlField = null,
};

fn createUser(ctx: *korent.Context, body: korent.Body(CreateUserInput)) !void {
    try ctx.created(.{
        .username = body.data.username,
        .email = body.data.email,
        .age = body.data.age,
    });
}

korent.Post("/users", createUser)`
					}
				]
			},
			{
				id: 'unwrap-validated-input',
				heading: 'Automatic Unwrapping (`body.data`)',
				paragraphs: [
					'Unwrapping preserves field names and converts field wrappers in nested structs and optionals automatically. In the example above, `body.data.email` is a `[]const u8`, `body.data.age` is an `i64`, and `body.data.website` is a `?[]const u8`.',
					'`Body(T)`, `Form(T)`, `QueryParams(T)`, and `XmlBody(T)` all unwrap onto `.data` with zero heap allocation (and keep the original wrapped struct on `.raw`, with `.unwrap()` as an alias for `.data`). Request-backed slices remain valid for the current request.',
					'Use `korent.unwrap(value)` with a standalone field or struct, and `korent.Unwrapped(T)` when naming the unwrapped type in a service function signature.'
				]
			},
			{
				id: 'built-in-validators',
				heading: 'Built-in Field Validators',
				paragraphs: [
					'Every validator in `korent.validation` wraps a `.value` field, serializes cleanly to/from JSON, and emits matching OpenAPI 3.1 constraints (`minLength`, `maxLength`, `minimum`, `maximum`, `format`, `enum`) and Valibot rules.'
				],
				table: {
					headers: ['Validator', 'Options / Type', 'What It Validates'],
					rows: [
						['`v.StringField(opts)`', '`.min_len`, `.max_len`, `.trim`, `.non_empty`', 'UTF-8 string length and whitespace trimming.'],
						['`v.EmailField`', 'RFC-style email', 'Valid email format (`format: email` in OpenAPI).'],
						['`v.UrlField`', 'HTTP/HTTPS URL', 'Valid URL with scheme (`format: uri`).'],
						['`v.SlugField(opts)`', '`.min_len`, `.max_len`', 'URL-safe lowercase slug (`a-z`, `0-9`, `-`).'],
						['`v.PasswordField(opts)`', '`.min_len`, `.require_upper`, `.require_digit`, ...', 'Password strength rules.'],
						['`v.PhoneField`', 'E.164 / phone', 'Normalized phone number format.'],
						['`v.DateField`', '`YYYY-MM-DD`', 'Calendar-valid ISO date string.'],
						['`v.ChoiceField(&.{ ... })`', 'Allowed string literals', 'Membership in a fixed set (`enum` in OpenAPI).'],
						['`v.BoolField(opts)` / `v.BooleanField`', '`.must_be_true`', 'Boolean value (great for `accept_terms: v.BoolField(.{ .must_be_true = true })`).'],
						['`v.IntField(opts)`', '`.min`, `.max`, `.type` (default `i64`)', 'Bounded integer (supports `u16`, `i32`, `i64`, etc.).'],
						['`v.FloatField(opts)`', '`.min`, `.max`, `.type` (default `f64`)', 'Bounded finite floating-point number.'],
						['`v.ArrayField(ElemT, opts)`', '`.min_items`, `.max_items`', 'Typed array with element-wise validation.'],
						['`v.ObjectField(opts)` / `v.JsonObjectField`', 'JSON object map', 'Arbitrary JSON object (`Record<string, unknown>` in `gen:ts`).']
					]
				}
			},
			{
				id: 'nested-and-cross-field',
				heading: 'Nested Structs, Cross-Field Checks & 422 Errors',
				paragraphs: [
					'Validation recurses into nested structs, optionals, and `ArrayField(ElemT, ...)`. For rules that span multiple fields (like matching passwords or date ranges), add a `pub fn validate(self: @This(), errors: *std.ArrayList(v.FieldError), allocator: std.mem.Allocator) !void` method to your struct.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Nested schema with cross-field validation',
						code: `const Address = struct {
    city: v.StringField(.{ .min_len = 2, .max_len = 80 }),
    country: v.ChoiceField(&.{ "US", "DE", "NG", "GB" }),
};

const RegisterInput = struct {
    email: v.EmailField,
    password: v.PasswordField(.{ .min_len = 10 }),
    confirm_password: v.StringField(.{ .min_len = 10 }),
    address: Address,
    tags: v.ArrayField(v.SlugField(.{}), .{ .min_items = 1, .max_items = 5 }),
    metadata: ?v.JsonObjectField = null,

    pub fn validate(
        self: @This(),
        errors: *std.ArrayList(v.FieldError),
        allocator: std.mem.Allocator,
    ) !void {
        if (!std.mem.eql(u8, self.password.value, self.confirm_password.value)) {
            try errors.append(allocator, .{
                .field = "confirm_password",
                .message = "Passwords do not match",
            });
        }
    }
};`
					},
					{
						lang: 'json',
						title: 'Automatic 422 Unprocessable Entity response',
						code: `{
  "detail": "Validation failed",
  "errors": [
    { "field": "email", "message": "Invalid email address" },
    { "field": "address.country", "message": "Value must be one of: US, DE, NG, GB" },
    { "field": "confirm_password", "message": "Passwords do not match" }
  ]
}`
					}
				],
				callouts: [
					{
						kind: 'check',
						title: 'Recap',
						body: 'Define your schema once in Zig with `korent.validation` fields, wrap it in `korent.Body(T)`, and you automatically get runtime JSON validation, nested `422` field error paths, OpenAPI 3.1 constraints, and Valibot frontend schemas.'
					}
				]
			}
		]
	},
	{
		slug: 'forms-and-files',
		title: 'Form Data, File Uploads & Flash',
		group: 'User Guide',
		description:
			'Accept URL-encoded forms with `korent.Form(T)`, parse multipart uploads, and send one-time messages across redirects.',
		sections: [
			{
				id: 'form-extractor',
				heading: 'URL-Encoded Form Data (`korent.Form(T)`)',
				paragraphs: [
					'Use `korent.Form(T)` for `application/x-www-form-urlencoded` requests from an HTML form or an API client. Korent decodes, validates, and automatically unwraps the fields onto `form.data` before calling your handler.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Handling an HTML login form',
						code: `const v = korent.validation;

const LoginForm = struct {
    email: v.EmailField,
    password: v.StringField(.{ .min_len = 8 }),
};

fn handleLogin(ctx: *korent.Context, form: korent.Form(LoginForm)) !void {
    try authenticate(ctx, form.data.email, form.data.password);
    try ctx.flash("success", "Welcome back!");
    ctx.redirectSeeOther("/dashboard");
}`
					},
					{
						lang: 'zig',
						title: 'Read a form in an API handler and return JSON',
						code: `const ContactForm = struct {
    email: korent.validation.EmailField,
};

fn contact(ctx: *korent.Context, form: korent.Form(ContactForm)) !void {
    try ctx.ok(.{ .email = form.data.email });
}`
					},
					{
						lang: 'js',
						title: 'Submit the API form with fetch',
						code: `const response = await fetch('/api/contact', {
  method: 'POST',
  body: new URLSearchParams({ email: 'ada@example.com' }),
});

const result = await response.json();`
					}
				],
				bullets: [
					'Register the API handler with `korent.Post("/api/contact", contact)`.',
					'For the request extractor types and the standalone helper, see [Unwrap validated input](/docs/request-body#unwrap-validated-input).'
				]
			},
			{
				id: 'multipart-uploads',
				heading: 'File Uploads (`multipart/form-data`)',
				paragraphs: [
					'Call `try ctx.multipart()` for default parsing (10 MB per file), `try ctx.multipartWithLimit(max_bytes)` for a custom size cap, or `try ctx.multipartWith(.{ ... })` to restrict allowed MIME types (`allowed_types`, including wildcards like `"image/*"`) and filename extensions (`allowed_extensions`). Rejected uploads return `error.UnsupportedFileType` or `error.FileTooLarge`.',
					'When a single form accepts different file types in different fields (such as an avatar image and a PDF resume), parse with `ctx.multipart()` and validate each field individually via `try form.fileChecked("resume", .{ .allowed_types = &.{"application/pdf"} })`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Upload an avatar with MIME type, extension, and size restrictions',
						code: `fn uploadAvatar(ctx: *korent.Context, user: korent.AuthUser) !void {
    const form = ctx.multipartWith(.{
        .max_file_bytes = 2 * 1024 * 1024, // 2 MiB max
        .allowed_types = &.{ "image/png", "image/jpeg", "image/webp" },
        .allowed_extensions = &.{ ".png", ".jpg", ".jpeg", ".webp" },
    }) catch |err| switch (err) {
        error.UnsupportedFileType => return ctx.err(415, "Only PNG, JPEG, and WebP images are allowed"),
        error.FileTooLarge => return ctx.err(413, "Avatar exceeds 2 MB limit"),
        else => return ctx.badRequest("Invalid multipart upload"),
    };
    const file = form.file("avatar") orelse {
        return ctx.badRequest("Missing 'avatar' file field");
    };
    const caption = form.field("caption") orelse "";

    const key = try std.fmt.allocPrint(ctx.arena, "avatars/{s}/{s}", .{
        user.sub,
        file.filename,
    });
    if (ctx.storage) |store| {
        try store.put(ctx.arena, key, file.data, file.content_type);
    }

    try ctx.created(.{
        .key = key,
        .bytes = file.data.len,
        .caption = caption,
    });
}`
					}
				],
				callouts: [
					{
						kind: 'tip',
						title: 'Direct-to-S3 browser uploads',
						body: 'Set `Config.max_body_size` for the whole request and `.max_file_bytes` for each file. For large videos or archives, issue a presigned upload URL with `store.presignPutWithContentType(...)`. See [File Storage](/docs/storage).'
					}
				]
			},
			{
				id: 'flash-and-prg',
				heading: 'Flash Messages & Post-Redirect-Get (PRG)',
				paragraphs: [
					'Korent stores flash messages in an `HttpOnly` cookie (`korent_flash`). When authentication is configured, Korent signs the cookie with the application secret.',
					'When the next `ctx.render(...)` call runs, Korent automatically decodes and clears the cookie, exposing `flash`, `errors`, and `old` to your Kora template.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Flash messages and redirectBackWithErrors',
						code: `fn submitContact(ctx: *korent.Context) !void {
    // On success:
    try ctx.flash("success", "Message sent! We will reply shortly.");
    ctx.redirectSeeOther("/contact");
}

// On validation failure in a server-rendered form:
fn handleFormFailure(ctx: *korent.Context, errs: []const korent.validation.FieldError) !void {
    try ctx.redirectBackWithErrors("/contact", errs, &.{
        .{ .key = "email", .value = "alex@example.com" },
    });
}`
					}
				],
				table: {
					headers: ['Flash / Multipart API', 'Purpose'],
					rows: [
						['`ctx.multipart()` / `ctx.multipartWithLimit(max_bytes)`', 'Parses `multipart/form-data` into `MultipartForm` (`form.field(name)`, `form.file(name)`).'],
						['`ctx.flash(key, msg)` / `ctx.flashError(msg)`', 'Stores a one-request flash message.'],
						['`ctx.setFlashBag(bag)` / `ctx.takeFlash()`', 'Sets or consumes a `korent.FlashBag` (`isEmpty`, `getMessage`, `getError`, `getOld`).'],
						['`ctx.redirectBack(fallback)` / `ctx.redirectBackWithErrors(...)`', 'Redirects to `Referer` (with open-redirect safety) or `fallback`, preserving validation errors and old inputs.']
					]
				}
			}
		]
	},
	{
		slug: 'responses',
		title: 'Responses, Status Codes & Errors',
		group: 'User Guide',
		description:
			'Return typed structs directly, handle early errors cleanly with `korent.Result(T)`, send HTML/files/redirects, and customize 404 and 500 error responses.',
		sections: [
			{
				id: 'typed-returns',
				heading: 'Typed Return Values & `Result(T)`',
				paragraphs: [
					'Returning a concrete Zig type from a handler automatically serializes it as JSON, documents the response schema in OpenAPI `/docs`, and emits the exact TypeScript return type in `gen:ts`.'
				],
				table: {
					headers: ['Handler Return Type', 'HTTP Status', 'Behavior'],
					rows: [
						['`!MyStruct` / `![]MyStruct`', '`200 OK`', 'Serializes struct or slice as JSON.'],
						['`!?MyStruct`', '`200 OK` or `404`', 'Sends `200` with JSON if non-null, or `404 Not Found` if `null`.'],
						['`!korent.Created(T)`', '`201 Created`', 'Serializes `T` with status `201`.'],
						['`!korent.NoContent`', '`204 No Content`', 'Empty response body with status `204`.'],
						['`!korent.StatusResponse(code, T)`', 'Custom status', 'Serializes `T` with any comptime HTTP status code (e.g. `StatusResponse(202, JobOut)`).'],
						['`!korent.Json(T)`', '`200 OK`', 'Explicit JSON wrapper around `T`.'],
						['`!korent.Result(T)`', '`200` / `201` / `4xx` / `5xx`', 'Allows early error returns (`.notFound(...)`, `.forbidden(...)`) while preserving concrete type `T` for OpenAPI & `gen:ts`.'],
						['`!void` + `.returns(T)`', 'Manual via `ctx`', 'Full control via `ctx.ok(...)`/`ctx.html(...)`/`ctx.render(...)`; attach `.returns(T)` on the route to document `T` in OpenAPI.']
					]
				},
				code: [
					{
						lang: 'zig',
						title: 'Clean early error returns with korent.Result(T)',
						code: `const PostOut = struct {
    id: korent.Uuid,
    title: []const u8,
};

fn getPost(ctx: *korent.Context, id: korent.Uuid) !korent.Result(PostOut) {
    const post = (try korent.Model(Post).findById(ctx.db, id)) orelse {
        return .notFound("Post not found");
    };
    if (!post.published) {
        return .forbidden("This post is still a draft");
    }
    return .ok(.{ .id = post.id, .title = post.title });
}

fn deletePost(ctx: *korent.Context, id: korent.Uuid) !korent.NoContent {
    _ = try korent.Model(Post).deleteById(ctx.db, id);
    return .{};
}`
					}
				],
				callouts: [
					{
						kind: 'tip',
						title: 'Prefer `Result(T)` over `!void` for JSON APIs',
						body: 'With `!void`, Korent cannot know your response struct at compile time. Returning `!korent.Result(User)` gives you both early `.badRequest()`/`.notFound()`/`.conflict()` ergonomics **and** full OpenAPI + TypeScript schema generation.'
					}
				]
			},
			{
				id: 'context-helpers',
				heading: 'Context Response Helpers, Redirects & Files',
				paragraphs: [
					'When using `!void` handlers, `*korent.Context` provides ergonomic helpers for JSON, HTML, dynamic dicts, redirects, and file downloads.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Response helpers, status constants, and file downloads',
						code: `fn helpersDemo(ctx: *korent.Context) !void {
    // JSON responses
    try ctx.ok(.{ .status = "ready" });
    try ctx.created(.{ .id = 123 });
    try ctx.status(korent.status.HTTP_202_ACCEPTED, .{ .queued = true });

    // Dynamic JSON object (keys decided at runtime)
    var obj = ctx.dict();
    try obj.set("region", "eu-west-1");
    try obj.set("healthy", true);
    try ctx.ok(obj);

    // Error helpers (or abort early with error.ResponseAlreadySent)
    try ctx.badRequest("Invalid coupon code");
    try ctx.unauthorized("Missing credentials");
    try ctx.err(korent.status.HTTP_409_CONFLICT, "Email already registered");
    // return ctx.abort(korent.status.HTTP_403_FORBIDDEN, "Suspended");

    // Redirects (302, 301, 303, or by named route)
    ctx.redirect("/login");
    ctx.redirectPermanent("/v2/docs");
    ctx.redirectSeeOther("/orders/42");
    try ctx.redirectTo("users.show", .{ .user_id = 42 });

    // Static file or forced download attachment
    try ctx.sendFile("reports/q4.pdf");
    try ctx.download("reports/q4.pdf", "quarterly-report.pdf");
}`
					}
				]
			},
			{
				id: 'error-negotiation',
				heading: 'Automatic HTML/JSON Error Negotiation & Custom Handlers',
				paragraphs: [
					'Korent inspects `Accept`, `X-Requested-With`, and `/api/` paths via `ctx.wantsJson()`. API clients always receive structured JSON (`{"detail": "..."}`). Browser requests (`Accept: text/html`) automatically render your Kora error template (`errors/404.kora.html`, `errors/500.kora.html`, or `errors/error.kora.html`), a rich dev error page when `debug = true`, or a safe production HTML page when `debug = false`.',
					'You can also override 404 and uncaught 500 responses globally with `Config.not_found_handler` and `Config.error_handler`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Custom global 404 and 500 handlers',
						code: `fn customNotFound(ctx: *korent.Context) !void {
    if (ctx.wantsJson()) {
        return ctx.err(404, "Endpoint does not exist");
    }
    try ctx.renderStatus(404, "errors/404.kora.html", .{ .path = ctx.req.url.path });
}

fn customError(ctx: *korent.Context, err: anyerror) void {
    std.log.err("Uncaught error on {s}: {}", .{ ctx.req.url.path, err });
    ctx.err(500, "Something went wrong") catch {};
}

var app = korent.Korent(.{
    .not_found_handler = customNotFound,
    .error_handler = customError,
    .routes = korent.Routes(.{ ... }),
});`
					}
				]
			}
		]
	},
	{
		slug: 'cookies-and-headers',
		title: 'Cookies, Headers & Request Info',
		group: 'User Guide',
		description:
			'Read HTTP headers and raw request bodies, detect HTMX/JSON requests, and set or clear secure cookies with `CookieOpts` and `ctx.setAuthCookies`.',
		sections: [
			{
				id: 'headers-and-raw-body',
				heading: 'Headers, Raw Body & Request Metadata',
				paragraphs: [
					'Read request headers case-insensitively with `ctx.header("name")`, inspect raw bytes for webhook HMAC verification with `ctx.req.body()`, and detect HTMX partial requests with `ctx.isHtmx()`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Verifying a signed webhook with raw body and headers',
						code: `fn stripeWebhook(ctx: *korent.Context) !void {
    const sig = ctx.header("stripe-signature") orelse {
        return ctx.badRequest("Missing Stripe-Signature header");
    };
    const raw_body = ctx.req.body() orelse "";

    if (!verifyStripeHmac(raw_body, sig)) {
        return ctx.unauthorized("Invalid webhook signature");
    }

    // Set a custom response header
    ctx.res.header("X-Webhook-Verified", "true");
    try ctx.ok(.{ .received = true });
}`
					}
				]
			},
			{
				id: 'cookies',
				heading: 'Reading, Setting & Clearing Cookies',
				paragraphs: [
					'Use `ctx.cookie(name)` to read incoming cookies, `ctx.setCookie(name, value, opts)` to issue a `Set-Cookie` header, and `ctx.clearCookie(name)` or `ctx.clearCookieOpts(name, opts)` to expire one.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Read, set, and clear cookies',
						code: `fn setTheme(ctx: *korent.Context) !void {
    const current = ctx.cookie("theme") orelse "system";

    try ctx.setCookie("theme", "dark", .{
        .path = "/",
        .max_age = 60 * 60 * 24 * 365,
        .http_only = false,
        .same_site = .lax,
        .secure = true,
    });

    try ctx.ok(.{ .previous = current, .current = "dark" });
}

fn resetTheme(ctx: *korent.Context) !void {
    try ctx.clearCookieOpts("theme", .{ .path = "/" });
    ctx.noContent();
}`
					}
				],
				table: {
					headers: ['`CookieOpts` Field', 'Default', 'Description'],
					rows: [
						['`path`', '`null`', 'URL path scope (e.g. `"/"`). Must match when clearing.'],
						['`domain`', '`null`', 'Optional domain attribute (e.g. `".example.com"`).'],
						['`max_age`', '`null`', 'Lifetime in seconds (`0` expires immediately).'],
						['`http_only`', '`true`', 'Prevents JavaScript `document.cookie` access.'],
						['`secure`', '`true`', 'Restricts cookie to HTTPS (auto-relaxed in `debug` mode for auth cookies).'],
						['`same_site`', '`.lax`', '`.strict`, `.lax`, or `.none` (requires `secure = true`).']
					]
				}
			},
			{
				id: 'auth-cookies',
				heading: 'HttpOnly Session & Refresh Cookies',
				paragraphs: [
					'When `Config.auth` is configured, Korent gives you one-line cookie auth helpers that automatically respect `AuthConfig.cookie_name`, `refresh_cookie_name`, `cookie_secure`, and `cookie_same_site`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Login, refresh, and logout with HttpOnly cookies',
						code: `fn login(ctx: *korent.Context, body: korent.Body(LoginInput)) !void {
    // Verify password hash...
    const tokens = try ctx.setAuthCookies(user.id.toString(), user.role);
    try ctx.ok(.{ .expires_in = tokens.expires_in });
}

fn refresh(ctx: *korent.Context) !void {
    const claims = ctx.verifyRefreshCookie() catch {
        return ctx.unauthorized("Invalid or expired refresh cookie");
    };
    _ = try ctx.setAuthCookies(claims.sub, claims.role);
    try ctx.ok(.{ .refreshed = true });
}

fn logout(ctx: *korent.Context) !void {
    try ctx.clearAuthCookies();
    ctx.noContent();
}`
					}
				],
				callouts: [
					{
						kind: 'warning',
						title: 'Enable CSRF protection when using cookie auth',
						body: 'Any browser-facing API that authenticates via cookies should enable `Config.csrf = korent.Csrf(.{ ... })`. See [Middleware, CORS, CSRF & Rate Limiting](/docs/middleware-and-security).'
					}
				]
			}
		]
	},
	{
		slug: 'routing',
		title: 'Routing, Groups & Named Routes',
		group: 'User Guide',
		description:
			'Organize larger APIs into modular route files with `korent.Include(...)`, apply shared OpenAPI tags, name routes for `url_for`, and attach per-group `Guard` middleware.',
		sections: [
			{
				id: 'route-builders',
				heading: 'HTTP Method Builders & Modular Route Files',
				paragraphs: [
					'Define routes with `Get`, `Post`, `Put`, `Patch`, `Delete`, and `Ws`. Group related routes under a shared URL prefix using `korent.Include(prefix, .{ ... })`, split routes into separate `.zig` files, and mount them cleanly in `src/main.zig`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'src/routes/posts.zig (Export a route module)',
						code: `const korent = @import("korent");

pub fn routes() []const korent.Route {
    return korent.Routes(.{
        korent.Get("/", listPosts).name("list"),
        korent.Post("/", createPost).name("create"),
        korent.Get("/:id", getPost).name("show"),
        korent.Delete("/:id", deletePost).name("delete"),
    });
}`
					},
					{
						lang: 'zig',
						title: 'src/main.zig (Mount groups with prefixes, tags, and names)',
						code: `const posts_routes = @import("routes/posts.zig");

.routes = korent.Routes(.{
    korent.Include("/api/v1/posts", posts_routes.routes())
        .tag("Posts")
        .name("posts"),
}),`
					}
				]
			},
			{
				id: 'named-routes',
				heading: 'Named Routes (`url_for` & `ctx.urlFor`)',
				paragraphs: [
					'Naming routes eliminates hardcoded URLs across redirects and Kora HTML templates. When an `Include` group has `.name("posts")` and a child route has `.name("show")`, the full route name is `"posts.show"`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Generate URLs in Zig handlers and Kora templates',
						code: `// In Zig:
const url = try ctx.urlFor("posts.show", .{ .id = post.id });
try ctx.redirectTo("posts.show", .{ .id = post.id });`
					},
					{
						lang: 'html',
						title: 'In a Kora template',
						code: `<a href="{ url_for("posts.show", id=post.id) }">Read { post.title }</a>`
					}
				]
			},
			{
				id: 'group-guards',
				heading: 'Multi-Tenant Prefixes & Group Guards',
				paragraphs: [
					'Wrap any route or `Include(...)` subtree in `korent.Guard(middlewareFn, ...)` to run a check before every handler inside that group. Prefix path parameters on `Include` are automatically inherited by all child routes and OpenAPI entries.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Tenant-scoped group guarded by membership middleware',
						code: `fn requireTenantMember(ctx: *korent.Context) !bool {
    const slug = ctx.param("tenant_slug") orelse {
        try ctx.badRequest("Missing tenant");
        return false;
    };
    if (!try isMember(ctx, slug)) {
        try ctx.err(403, "Not a member of this workspace");
        return false;
    }
    return true;
}

.routes = korent.Routes(.{
    korent.Guard(
        requireTenantMember,
        korent.Include("/api/v1/tenants/:tenant_slug", .{
            korent.Get("/projects", listProjects).returns([]ProjectOut),
            korent.Post("/projects", createProject),
        }).tag("Tenant Projects"),
    ),
}),`
					}
				],
				table: {
					headers: ['Route Modifier / Helper', 'Behavior'],
					rows: [
						['`.name("users.show")`', 'Registers the route for `ctx.urlFor(...)`, `ctx.redirectTo(...)`, and Kora `url_for(...)`.'],
						['`.tag("Users")` / `.tags(&.{ ... })`', 'Groups routes under OpenAPI / Scalar sidebar tags.'],
						['`.returns(T)`', 'Declares the OpenAPI and `gen:ts` response schema for `!void` handlers.'],
						['`korent.Guard(mw, route)`', 'Wraps a single route or `Include(...)` group with a middleware guard.'],
						['`korent.loadUser(User)`', 'Middleware that loads an optional authenticated `User` into `ctx.user(User)` and Kora templates without failing on guests.']
					]
				}
			}
		]
	},
	{
		slug: 'middleware-and-security',
		title: 'Middleware, CORS, CSRF & Rate Limiting',
		group: 'User Guide',
		description:
			'Write custom global and per-route middleware, configure CORS allowlists, enable runtime Origin/Referer CSRF protection, add security headers with HSTS, and enforce rate limits.',
		sections: [
			{
				id: 'custom-middleware',
				heading: 'Global Middleware & Route Guards',
				paragraphs: [
					'A Korent middleware has the signature `fn (ctx: *korent.Context) anyerror!bool`. Return `true` to continue to the next middleware or route handler, or write a response and return `false` to short-circuit the request.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Request timing middleware',
						code: `fn requestIdMiddleware(ctx: *korent.Context) !bool {
    const req_id = ctx.header("x-request-id") orelse "generated-id";
    ctx.res.header("X-Request-ID", req_id);
    return true; // Continue to handler
}

var app = korent.Korent(.{
    .middleware = &.{
        requestIdMiddleware,
        korent.securityHeaders(.{}),
    },
    .routes = korent.Routes(.{ ... }),
});`
					}
				]
			},
			{
				id: 'cors-csrf-headers',
				heading: 'CORS, Runtime CSRF & Security Headers',
				paragraphs: [
					'Korent ships production-hardened HTTP security middleware directly in `Config`:'
				],
				bullets: [
					'**CORS (`korent.Cors`)**: Reflects matching `Origin` headers from `allow_origins` with `Vary: Origin` (required by browsers when `allow_credentials = true`).',
					'**Runtime CSRF (`korent.Csrf`)**: Checks `Origin`/`Referer` on state-changing requests (`POST`, `PUT`, `PATCH`, `DELETE`). Automatically inherits `CorsConfig.allow_origins` when `allowed_origins` is empty, allows same-host requests so Scalar `/docs` works out of the box, and supports `exempt_prefixes` for third-party webhooks.',
					'**Security Headers (`korent.securityHeaders`)**: Adds `X-Content-Type-Options: nosniff`, `X-Frame-Options`, `Referrer-Policy`, and enables `Strict-Transport-Security` (HSTS) automatically when `debug == false`.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Production CORS, CSRF, Security Headers & Rate Limiting',
						code: `var app = korent.Korent(.{
    .debug = false,
    .cors = korent.Cors(.{
        .allow_origins = &.{ "https://app.example.com" },
        .allow_credentials = true,
    }),
    .csrf = korent.Csrf(.{
        .allow_same_host = true,
        .exempt_prefixes = &.{ "/api/v1/webhooks/" },
    }),
    .rate_limit = korent.RateLimit(.{
        .max_requests = 120,
        .window_seconds = 60,
        .trust_proxy = true, // Enable only behind nginx / Cloudflare / ALB
    }),
    .middleware = &.{
        korent.securityHeaders(.{}),
    },
    .routes = korent.Routes(.{ ... }),
});`
					}
				],
				callouts: [
					{
						kind: 'technical',
						title: 'Rate Limit Fallback & Middleware Helpers',
						body: 'Without Redis, Korent tracks limits in memory for each process. Once Redis is configured, a Redis error returns `503`. Set `.trust_proxy = true` only when the app is reachable exclusively through a trusted proxy that strips or overwrites client forwarding headers.'
					}
				]
			},
			{
				id: 'compression',
				heading: 'Automatic Gzip Response Compression',
				paragraphs: [
					'Enable opt-in gzip compression with `Config.compression = korent.Compression(.{ ... })`. Korent compresses eligible text, JSON, HTML, CSS, JS, XML, and SVG responses above `min_bytes` when the client sends `Accept-Encoding: gzip`, adds `Vary: Accept-Encoding`, skips already-compressed binary assets (PNG, JPEG, WOFF2, PDF), and never inflates incompressible payloads.'
				],
				code: [
					{
						lang: 'zig',
						title: 'Enable gzip response compression',
						code: `var app = korent.Korent(.{
    .compression = korent.Compression(.{
        .min_bytes = 1024,
        .level = .fastest, // .fastest | .default | .best
    }),
    .routes = routes,
});`
					}
				]
			}
		]
	}
];

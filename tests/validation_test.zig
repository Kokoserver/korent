const std = @import("std");
const korent = @import("korent");
const v = korent.validation;

test "extended validators check strings, urls, slugs, passwords, dates, choices, and numbers" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    const Tag = struct {
        slug: v.SlugField(.{ .min_len = 2, .max_len = 20 }),
    };

    const Payload = struct {
        website: v.UrlField,
        password: v.PasswordField(.{ .min_len = 8, .require_special = true }),
        phone: ?v.PhoneField = null,
        birth_date: v.DateField,
        role: v.ChoiceField(&.{ "admin", "member" }),
        age: v.IntField(.{ .min = 18, .max = 120 }),
        score: v.FloatField(.{ .min = 0.0, .max = 100.0 }),
        tags: []const Tag,
    };

    var errors: std.ArrayList(v.FieldError) = .empty;
    const bad = Payload{
        .website = .{ .value = "ftp://bad.com" },
        .password = .{ .value = "weakpass" },
        .phone = .{ .value = "abc" },
        .birth_date = .{ .value = "2026-13-01" },
        .role = .{ .value = "superuser" },
        .age = .{ .value = 12 },
        .score = .{ .value = 150.5 },
        .tags = &.{ .{ .slug = .{ .value = "valid-slug" } }, .{ .slug = .{ .value = "Bad_Slug!" } } },
    };

    try v.validateStruct(alloc, bad, "", &errors);
    try std.testing.expectEqual(@as(usize, 8), errors.items.len);
    try std.testing.expectEqualStrings("website", errors.items[0].field);
    try std.testing.expectEqualStrings("tags[1].slug", errors.items[7].field);

    var ok_errors: std.ArrayList(v.FieldError) = .empty;
    const good = Payload{
        .website = .{ .value = "https://korent.dev" },
        .password = .{ .value = "Str0ng!Pass" },
        .phone = null,
        .birth_date = .{ .value = "2000-05-15" },
        .role = .{ .value = "admin" },
        .age = .{ .value = 25 },
        .score = .{ .value = 98.5 },
        .tags = &.{.{ .slug = .{ .value = "zig-web" } }},
    };

    try v.validateStruct(alloc, good, "", &ok_errors);
    try std.testing.expectEqual(@as(usize, 0), ok_errors.items.len);
}

test "ArrayField validates min_items, max_items, uniqueness, and inner elements" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    const InviteReq = struct {
        emails: v.ArrayField(v.EmailField, .{ .min_items = 1, .max_items = 3, .unique = true }),
        tags: v.ArrayField(v.SlugField(.{ .min_len = 2 }), .{ .min_items = 1 }),
    };

    var errs: std.ArrayList(v.FieldError) = .empty;
    const bad = InviteReq{
        .emails = .{ .items = &.{
            .{ .value = "ada@example.com" },
            .{ .value = "ada@example.com" },
            .{ .value = "not-an-email" },
        } },
        .tags = .{ .items = &.{} },
    };
    try v.validateStruct(alloc, bad, "", &errs);
    try std.testing.expectEqual(@as(usize, 3), errs.items.len);
    try std.testing.expectEqualStrings("emails", errs.items[0].field);
    try std.testing.expectEqualStrings("emails[2]", errs.items[1].field);
    try std.testing.expectEqualStrings("tags", errs.items[2].field);

    var ok_errs: std.ArrayList(v.FieldError) = .empty;
    const good = InviteReq{
        .emails = .{ .items = &.{
            .{ .value = "ada@example.com" },
            .{ .value = "grace@example.com" },
        } },
        .tags = .{ .items = &.{.{ .value = "launch" }} },
    };
    try v.validateStruct(alloc, good, "", &ok_errs);
    try std.testing.expectEqual(@as(usize, 0), ok_errs.items.len);
}

test "Embedded struct objects and dynamic ObjectField validation" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    const Address = struct {
        city: v.StringField(.{ .min_len = 2, .max_len = 80 }),
        zip: v.StringField(.{ .min_len = 5, .max_len = 10 }),
    };

    const Company = struct {
        name: v.StringField(.{ .min_len = 2 }),
        hq: Address,
        billing: ?Address = null,
        metadata: v.ObjectField(.{
            .min_keys = 1,
            .max_keys = 3,
            .required_keys = &.{"env"},
            .allowed_keys = &.{ "env", "tier", "region" },
        }),
    };

    var bad_meta: std.json.ObjectMap = .empty;
    try bad_meta.put(alloc, "unknown_key", .{ .string = "x" });

    var errs: std.ArrayList(v.FieldError) = .empty;
    const bad = Company{
        .name = .{ .value = "Acme" },
        .hq = .{ .city = .{ .value = "A" }, .zip = .{ .value = "10001" } },
        .billing = .{ .city = .{ .value = "Lagos" }, .zip = .{ .value = "12" } },
        .metadata = .{ .map = bad_meta },
    };
    try v.validateStruct(alloc, bad, "", &errs);
    try std.testing.expectEqual(@as(usize, 3), errs.items.len);
    try std.testing.expectEqualStrings("hq.city", errs.items[0].field);
    try std.testing.expectEqualStrings("billing.zip", errs.items[1].field);
    try std.testing.expectEqualStrings("metadata", errs.items[2].field);

    var good_meta: std.json.ObjectMap = .empty;
    try good_meta.put(alloc, "env", .{ .string = "prod" });
    try good_meta.put(alloc, "tier", .{ .string = "pro" });

    var ok_errs: std.ArrayList(v.FieldError) = .empty;
    const good = Company{
        .name = .{ .value = "Acme" },
        .hq = .{ .city = .{ .value = "Lagos" }, .zip = .{ .value = "10001" } },
        .billing = null,
        .metadata = .{ .map = good_meta },
    };
    try v.validateStruct(alloc, good, "", &ok_errs);
    try std.testing.expectEqual(@as(usize, 0), ok_errs.items.len);
}

test "BoolField and BooleanField validate required values and JSON round-trip" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    const SignupForm = struct {
        newsletter: v.BooleanField,
        accept_terms: v.BoolField(.{ .must_be = true }),
        is_bot: v.BoolField(.{ .must_be = false, .message = "Bots are not allowed" }),
    };

    // JSON parse + validation failure case
    const bad_json =
        \\{"newsletter":false,"accept_terms":false,"is_bot":true}
    ;
    const parsed_bad = try std.json.parseFromSliceLeaky(SignupForm, alloc, bad_json, .{});
    var errs: std.ArrayList(v.FieldError) = .empty;
    try v.validateStruct(alloc, parsed_bad, "", &errs);
    try std.testing.expectEqual(@as(usize, 2), errs.items.len);
    try std.testing.expectEqualStrings("accept_terms", errs.items[0].field);
    try std.testing.expectEqualStrings("Field must be true", errs.items[0].message);
    try std.testing.expectEqualStrings("is_bot", errs.items[1].field);
    try std.testing.expectEqualStrings("Bots are not allowed", errs.items[1].message);

    // JSON parse + validation success + stringify round-trip
    const good_json =
        \\{"newsletter":false,"accept_terms":true,"is_bot":false}
    ;
    const parsed_good = try std.json.parseFromSliceLeaky(SignupForm, alloc, good_json, .{});
    var ok_errs: std.ArrayList(v.FieldError) = .empty;
    try v.validateStruct(alloc, parsed_good, "", &ok_errs);
    try std.testing.expectEqual(@as(usize, 0), ok_errs.items.len);

    const encoded = try std.json.Stringify.valueAlloc(alloc, parsed_good, .{});
    try std.testing.expectEqualStrings(good_json, encoded);

    // Non-boolean JSON value should fail JSON parsing
    const invalid_type_json =
        \\{"newsletter":"yes","accept_terms":true,"is_bot":false}
    ;
    try std.testing.expectError(
        error.UnexpectedToken,
        std.json.parseFromSliceLeaky(SignupForm, alloc, invalid_type_json, .{}),
    );
}

test "validateStruct performs zero heap allocations on valid structs and formats nested paths" {
    const Tag = struct {
        slug: v.SlugField(.{ .min_len = 2 }),
    };
    const Profile = struct {
        email: v.EmailField,
    };
    const Request = struct {
        profile: Profile,
        tags: []const Tag,
    };

    const valid = Request{
        .profile = .{ .email = .{ .value = "ada@example.com" } },
        .tags = &.{ .{ .slug = .{ .value = "zig" } }, .{ .slug = .{ .value = "korent" } } },
    };
    var valid_errs: std.ArrayList(v.FieldError) = .empty;
    // failing_allocator guarantees zero heap allocations take place along the valid fast path
    try v.validateStruct(std.testing.failing_allocator, valid, "", &valid_errs);
    try std.testing.expectEqual(@as(usize, 0), valid_errs.items.len);

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    const invalid = Request{
        .profile = .{ .email = .{ .value = "not-an-email" } },
        .tags = &.{ .{ .slug = .{ .value = "zig" } }, .{ .slug = .{ .value = "BAD!" } } },
    };
    var errs: std.ArrayList(v.FieldError) = .empty;
    try v.validateStruct(alloc, invalid, "", &errs);
    try std.testing.expectEqual(@as(usize, 2), errs.items.len);
    try std.testing.expectEqualStrings("profile.email", errs.items[0].field);
    try std.testing.expectEqualStrings("tags[1].slug", errs.items[1].field);
}

test "validation.unwrap and Body/Form/QueryParams .unwrap() strip field wrappers cleanly" {
    const Address = struct {
        city: v.StringField(.{ .min_len = 1 }),
    };
    const CreateUser = struct {
        username: v.StringField(.{ .min_len = 3 }),
        email: v.EmailField,
        age: v.IntField(.{ .min = 18, .type = u8 }),
        bio: ?v.StringField(.{ .max_len = 100 }) = null,
        role: v.ChoiceField(&.{ "admin", "member" }),
        address: Address,
        id: korent.Uuid,
    };

    const uid = korent.Uuid.v4(std.testing.io);
    const raw_user = CreateUser{
        .username = .{ .value = "ada" },
        .email = .{ .value = "ada@example.com" },
        .age = .{ .value = 30 },
        .bio = .{ .value = "Zig dev" },
        .role = .{ .value = "admin" },
        .address = .{ .city = .{ .value = "Lagos" } },
        .id = uid,
    };
    const body = korent.Body(CreateUser){
        .data = korent.unwrap(raw_user),
        .raw = raw_user,
    };

    const data = body.data;
    // Plain Zig types directly from body.data — no `.value` or `.unwrap()` needed!
    const username: []const u8 = data.username;
    const email: []const u8 = data.email;
    const age: u8 = data.age;
    const bio: ?[]const u8 = data.bio;
    const role: []const u8 = data.role;
    const city: []const u8 = data.address.city;

    try std.testing.expectEqualStrings("ada", username);
    try std.testing.expectEqualStrings("ada@example.com", email);
    try std.testing.expectEqual(@as(u8, 30), age);
    try std.testing.expectEqualStrings("Zig dev", bio.?);
    try std.testing.expectEqualStrings("admin", role);
    try std.testing.expectEqualStrings("Lagos", city);
    try std.testing.expectEqualSlices(u8, &uid.bytes, &data.id.bytes);
    try std.testing.expectEqualStrings("ada", body.unwrap().username);
    try std.testing.expectEqualStrings("ada", body.raw.username.value);

    // Works on Form, QueryParams, XmlBody, and standalone korent.unwrap() too
    const SearchQuery = struct {
        q: ?v.StringField(.{}) = null,
        limit: v.IntField(.{ .min = 1, .max = 100, .type = u16 }),
    };
    const raw_q = SearchQuery{ .q = null, .limit = .{ .value = 25 } };
    const qp = korent.QueryParams(SearchQuery){
        .data = korent.unwrap(raw_q),
        .raw = raw_q,
    };
    const unwrapped_q = qp.data;
    try std.testing.expect(unwrapped_q.q == null);
    try std.testing.expectEqual(@as(u16, 25), unwrapped_q.limit);
    try std.testing.expectEqualStrings("ada", korent.unwrap(body.raw.username));
}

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
        age: v.IntField(u8, .{ .min = 18, .max = 120 }),
        score: v.FloatField(f64, .{ .min = 0.0, .max = 100.0 }),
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

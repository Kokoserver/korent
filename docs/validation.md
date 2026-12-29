# Request & Struct Validation (`src/validation/fields.zig`)

Korent parses and validates inputs before calling your handler. A malformed JSON body or an invalid typed query value can return `400 Bad Request`. A parsed payload that fails your validation rules returns `422 Unprocessable Entity` with errors for the affected fields. See the [cross field example](https://kokoserver.github.io/korent/docs/request-body#nested-and-cross-field).

## Built-in Validation Fields

| Field | Options / Rules |
| --- | --- |
| `v.StringField(opts)` | `min_len`, `max_len`, `not_blank`, `alphanumeric`, `prefix`, `suffix` |
| `v.EmailField` | Valid email syntax (`local@domain.tld`), max 254 bytes, OpenAPI `format: email` |
| `v.UrlField` | Valid `http://` or `https://` URL, OpenAPI `format: uri` |
| `v.SlugField(opts)` | Lowercase URL slug (`a-z`, `0-9`, `-`, no leading/trailing/double `-`) |
| `v.DateField` | Valid `YYYY-MM-DD` Gregorian date (including leap-year validation) |
| `v.IntField(opts)` | `min`, `max`, optional `.type = u8 \| i16 \| i32 \| i64` |
| `v.FloatField(opts)` | `min`, `max`, optional `.type = f32 \| f64` |
| `v.ArrayField(T, opts)` | `min_items`, `max_items`, validates each element recursively |
| `v.JsonObjectField` | Arbitrary JSON object (`Record<string, unknown>` in `gen:ts`) |

## Unwrap validated input

`Body(T)`, `Form(T)`, `QueryParams(T)`, and `XmlBody(T)` automatically unwrap validated fields onto `.data` as plain Zig values. For example, `StringField` becomes `[]const u8`, a bounded `IntField` becomes its configured integer type, and an optional string field becomes `?[]const u8`.

```zig
const v = korent.validation;

const CreateArticle = struct {
    title: v.StringField(.{ .min_len = 3, .max_len = 160, .not_blank = true }),
    slug: v.SlugField(.{}),
    author_email: v.EmailField,
    rating: v.IntField(.{ .min = 1, .max = 5, .type = u8 }),
    tags: v.ArrayField([]const u8, .{ .min_items = 1, .max_items = 10 }),
};

fn createArticle(ctx: *korent.Context, body: korent.Body(CreateArticle)) !void {
    try ctx.created(.{ .title = body.data.title, .rating = body.data.rating });
}
```

Korent validates the request before calling your handler, then unwraps `.data` without allocating (slices from the request remain valid for the current request). Use `.raw` if you ever need the original wrapped struct, `.unwrap()` as an alias for `.data`, `korent.unwrap(value)` for a standalone field or struct, and `korent.Unwrapped(T)` when naming the unwrapped type in a service signature.

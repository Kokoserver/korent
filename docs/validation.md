# Request & Struct Validation (`src/validation/fields.zig`)

Korent validates request payloads at comptime-generated boundaries (`korent.Body(T)`, `korent.Form(T)`, `korent.QueryParams(T)`) and automatically returns `422 Unprocessable Entity` with structured per-field errors.

## Built-in Validation Fields

| Field | Options / Rules |
| --- | --- |
| `v.StringField(opts)` | `min_len`, `max_len`, `not_blank`, `alphanumeric`, `prefix`, `suffix` |
| `v.EmailField` | Valid email syntax (`local@domain.tld`), max 254 bytes, OpenAPI `format: email` |
| `v.UrlField` | Valid `http://` or `https://` URL, OpenAPI `format: uri` |
| `v.SlugField` | Lowercase URL slug (`a-z`, `0-9`, `-`, no leading/trailing/double `-`) |
| `v.DateField` | Valid `YYYY-MM-DD` Gregorian date (including leap-year validation) |
| `v.IntField(opts)` | `min`, `max`, optional `.type = u8 \| i16 \| i32 \| i64` |
| `v.FloatField(opts)` | `min`, `max`, optional `.type = f32 \| f64` |
| `v.ArrayField(T, opts)` | `min_items`, `max_items`, validates each element recursively |
| `v.JsonObjectField` | Arbitrary JSON object (`Record<string, unknown>` in `gen:ts`) |

## Example

```zig
const v = korent.validation;

const CreateArticle = struct {
    title: v.StringField(.{ .min_len = 3, .max_len = 160, .not_blank = true }),
    slug: v.SlugField,
    author_email: v.EmailField,
    rating: v.IntField(.{ .min = 1, .max = 5, .type = u8 }),
    tags: v.ArrayField([]const u8, .{ .min_items = 1, .max_items = 10 }),
};

fn createArticle(ctx: *korent.Context, body: korent.Body(CreateArticle)) !void {
    const title = body.data.title.value;
    try ctx.created(.{ .title = title });
}
```

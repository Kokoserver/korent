# Kora HTML Templates (`src/template/`)

Kora is Korent's built-in HTML template engine with strict variable checking, automatic HTML escaping, control flow, reusable slot components, reverse routing (`url_for`), and CSRF helpers.

## Configuration

```zig
.templates = korent.Templates(.{
    .dir = "templates",
    .globals = &.{ .{ .name = "app_name", .value = .{ .string = "Korent" } } },
    .context = buildTemplateContext,
}),
```

## Rendering & Syntax

```zig
try ctx.render("posts/show.html", .{ .post = post });
```

- Escaped output: `{post.title}`
- Raw HTML output: `{! csrf_field() !}`
- Control flow: `@if (is_authenticated) { ... } @else { ... }` and `@for (item in items) { ... }`
- Variables & includes: `@set count = items | length`, `@include("partials/nav.html")`
- Components with slots: `components/Card.kora` using `<slot>` and `<template slot="header">`
- Named route URLs: `{url_for("posts.show", id=post.id)}`
- 20 built-in filters: `upper`, `lower`, `capitalize`, `trim`, `length`, `default`, `truncate`, `slugify`, `json`, `urlencode`, `escape`, `join`, `first`, `last`, `reverse`, `sort`, `abs`, `round`, `replace`, `split`.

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
- Use `<slot>` in `components/Card.kora` and pass a named slot with `<template slot="header">`. See the [complete card example](https://kokoserver.github.io/korent/docs/templates#kora-components).
- Named route URLs: `{url_for("posts.show", id=post.id)}`
- Built-in filters include `safe`, `escape`, `title`, `capitalize`, `lower`, `upper`, `trim`, `urlencode`, `default`, `length`, `join`, `replace`, `truncate`, `first`, `last`, `reverse`, `abs`, `int`, `string`, and `json`.

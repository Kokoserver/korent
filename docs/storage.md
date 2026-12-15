# Storage & Streaming Uploads/Downloads (`src/storage/`, `src/core/multipart.zig`)

## Configuring Storage

Choose local disk or S3-compatible object storage (AWS S3, Cloudflare R2, MinIO, Contabo):

```zig
// Local disk (rejects path traversal automatically)
.storage = korent.LocalStorage(.{ .dir = "./uploads" }),

// Or S3 / R2 / MinIO / Contabo
.storage = korent.S3(.{
    .bucket = "my-bucket",
    .region = "auto",
    .endpoint = "https://<account>.r2.cloudflarestorage.com",
    .access_key = env.get("S3_ACCESS_KEY", ""),
    .secret_key = env.get("S3_SECRET_KEY", ""),
    .public_base_url = "https://cdn.example.com",
}),
```

## Storage Operations

```zig
const store = ctx.storage orelse return error.StorageNotConfigured;
try store.put(ctx.arena, "avatars/u1.png", bytes, "image/png");
const data = try store.get(ctx.arena, "avatars/u1.png"); // returns error.ObjectNotFound on 404, error.S3AccessDenied on 403
try store.delete(ctx.arena, "avatars/u1.png");

// Direct browser uploads & private downloads (S3/R2/MinIO)
const put_url = try store.presignPutWithContentType(ctx.arena, "avatars/u1.png", "image/png", 300);
const get_url = try store.presignGet(ctx.arena, "avatars/u1.png", 300);
const cdn_url = try store.publicUrl(ctx.arena, "avatars/u1.png");
```

## Streaming Multipart Uploads & Chunked Downloads

- **Small forms**: `var form = try ctx.multipart();` parses fields and uploaded files into `ctx.arena`.
- **Large file uploads (streaming)**: `try ctx.multipartStream(.{}, onPart);` streams multipart parts incrementally without buffering the full upload in RAM.
- **Large file downloads (streaming)**: `try ctx.sendFileStream("./uploads/archive.zip", "application/zip");` streams files in chunks.

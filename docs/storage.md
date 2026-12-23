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

## Multipart uploads and chunked downloads

- Use `try ctx.multipart()` to parse fields and files from the request body.
- Use `try ctx.saveMultipartTo("./uploads", .{})` to write file parts to disk incrementally. The server has already buffered the HTTP request body when this helper runs. For direct-to-storage uploads, use a presigned PUT URL.
- Use `try ctx.streamFile("./uploads/archive.zip")` to send a file in chunks with MIME type detection. Use `streamDownload` to send it as an attachment.

## Upload directly from a browser

Both backends support server side reads and writes. Use the S3 backend for signed browser uploads and downloads. Authorize the user before issuing a URL, choose the object key on the server, and return the expected content type with the URL. Set the bucket CORS policy to allow your frontend origin, `PUT`, and the headers the browser sends.

```ts
const { url, contentType } = await getUploadUrl(file.type);
const response = await fetch(url, {
  method: 'PUT',
  headers: { 'Content-Type': contentType },
  body: file,
});
if (!response.ok) throw new Error('Upload failed');
```

`getUploadUrl` is your application endpoint. After upload, confirm the object and its size before marking it ready in your app. For uploads sent through Korent, set `Config.max_body_size` for the whole request and set a separate file limit in `saveMultipartTo` when appropriate.

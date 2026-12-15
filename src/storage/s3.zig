//! Pure-Zig S3-compatible object storage backend using AWS SigV4 (`AWS4-HMAC-SHA256`)
//! and path-style URLs (`{endpoint}/{bucket}/{key}`) for AWS S3, Cloudflare R2, MinIO, and Contabo.
//!
//! Zig 0.17.0 learning references:
//! - Streaming SHA-256 & HMAC-SHA256 (`std.crypto`):
//!   https://ziglang.org/documentation/0.17.0/std/#std.crypto
//! - `std.Uri.parse` & `std.http.Client`:
//!   https://ziglang.org/documentation/0.17.0/std/#std.Uri
//!
//! Assumptions & invariants:
//! - Path-style addressing (`/{bucket}/{encoded_key}`) is used for all S3 operations and
//!   presigned URLs; object keys are percent-encoded with `'/'` preserved verbatim.
//! - Non-default URI ports (such as MinIO on `:9000`) are included in the signed `Host` header.
//! - Callers own slices returned by `get`, `publicUrl`, `presign*`, and `SignedHeaders.auth_header`.

const std = @import("std");
const Sha256 = std.crypto.hash.sha2.Sha256;
const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
const encoding = @import("../core/encoding.zig");
const S3Config = @import("../core/config.zig").S3Config;

pub const S3Backend = struct {
    io: std.Io,
    cfg: S3Config,

    pub fn init(io: std.Io, cfg: S3Config) S3Backend {
        return .{ .io = io, .cfg = cfg };
    }

    pub fn put(self: S3Backend, allocator: std.mem.Allocator, key: []const u8, data: []const u8, content_type: []const u8) !void {
        const body = try self.signedRequest(allocator, .PUT, key, data, content_type);
        allocator.free(body);
    }

    pub fn get(self: S3Backend, allocator: std.mem.Allocator, key: []const u8) ![]u8 {
        return self.signedRequest(allocator, .GET, key, "", null);
    }

    pub fn delete(self: S3Backend, allocator: std.mem.Allocator, key: []const u8) !void {
        const body = try self.signedRequest(allocator, .DELETE, key, "", null);
        allocator.free(body);
    }

    /// Builds a public asset URL using `cfg.public_base_url` (CDN/R2 custom domain) when set,
    /// falling back to `{endpoint}/{bucket}/{key}`.
    pub fn publicUrl(self: S3Backend, allocator: std.mem.Allocator, key: []const u8) ![]u8 {
        const clean_key = std.mem.trimStart(u8, key, "/");
        var enc_buf: [512]u8 = undefined;
        var enc_sfa = std.heap.BufferFirstAllocator.init(&enc_buf, allocator);
        var enc_list: std.ArrayList(u8) = .empty;
        const enc_alloc = enc_sfa.allocator();
        defer enc_list.deinit(enc_alloc);
        try encoding.appendPercentEncoded(enc_alloc, &enc_list, clean_key, false);

        if (self.cfg.public_base_url) |base| {
            const clean_base = std.mem.trimEnd(u8, base, "/");
            return std.fmt.allocPrint(allocator, "{s}/{s}", .{ clean_base, enc_list.items });
        }
        const clean_endpoint = std.mem.trimEnd(u8, self.cfg.endpoint, "/");
        return std.fmt.allocPrint(allocator, "{s}/{s}/{s}", .{ clean_endpoint, self.cfg.bucket, enc_list.items });
    }

    /// Generates an AWS SigV4 presigned `GET` URL for temporary private file downloads.
    pub fn presignGet(self: S3Backend, allocator: std.mem.Allocator, key: []const u8, expires_seconds: u32) ![]u8 {
        const now: u64 = @intCast(std.Io.Clock.real.now(self.io).toSeconds());
        return presignUrlAt(allocator, self.cfg, .GET, key, expires_seconds, now);
    }

    /// Generates an AWS SigV4 presigned `PUT` URL so frontends can upload directly to S3 / R2 / MinIO.
    pub fn presignPut(self: S3Backend, allocator: std.mem.Allocator, key: []const u8, expires_seconds: u32) ![]u8 {
        const now: u64 = @intCast(std.Io.Clock.real.now(self.io).toSeconds());
        return presignUrlAt(allocator, self.cfg, .PUT, key, expires_seconds, now);
    }

    /// Generates an AWS SigV4 presigned `PUT` URL that strictly enforces `content_type` in `X-Amz-SignedHeaders`.
    pub fn presignPutWithContentType(
        self: S3Backend,
        allocator: std.mem.Allocator,
        key: []const u8,
        content_type: []const u8,
        expires_seconds: u32,
    ) ![]u8 {
        const now: u64 = @intCast(std.Io.Clock.real.now(self.io).toSeconds());
        return presignUrlWithContentTypeAt(allocator, self.cfg, .PUT, key, content_type, expires_seconds, now);
    }

    /// Generates an AWS SigV4 query-string presigned URL at an explicit Unix timestamp `epoch_secs`.
    /// Works with AWS S3, Cloudflare R2, MinIO, Contabo, and other S3-compatible providers.
    pub fn presignUrlAt(
        allocator: std.mem.Allocator,
        cfg: S3Config,
        method: std.http.Method,
        key: []const u8,
        expires_seconds: u32,
        epoch_secs: u64,
    ) ![]u8 {
        return presignUrlWithContentTypeAt(allocator, cfg, method, key, null, expires_seconds, epoch_secs);
    }

    pub fn presignUrlWithContentTypeAt(
        allocator: std.mem.Allocator,
        cfg: S3Config,
        method: std.http.Method,
        key: []const u8,
        content_type: ?[]const u8,
        expires_seconds: u32,
        epoch_secs: u64,
    ) ![]u8 {
        if (expires_seconds == 0 or expires_seconds > 604_800) return error.InvalidExpires;

        var scratch_buf: [2048]u8 = undefined;
        var scratch_sfa = std.heap.BufferFirstAllocator.init(&scratch_buf, allocator);
        var scratch_arena = std.heap.ArenaAllocator.init(scratch_sfa.allocator());
        defer scratch_arena.deinit();
        const scratch = scratch_arena.allocator();

        const clean_endpoint = std.mem.trimEnd(u8, cfg.endpoint, "/");
        const clean_key = std.mem.trimStart(u8, key, "/");

        var enc_key: std.ArrayList(u8) = .empty;
        try encoding.appendPercentEncoded(scratch, &enc_key, clean_key, false);

        const uri = try std.Uri.parse(clean_endpoint);
        const host_header = try formatHostHeader(scratch, uri);
        const base_path = std.mem.trimEnd(u8, uri.path.percent_encoded, "/");
        const canonical_uri = if (base_path.len > 0)
            try std.fmt.allocPrint(scratch, "{s}/{s}/{s}", .{ base_path, cfg.bucket, enc_key.items })
        else
            try std.fmt.allocPrint(scratch, "/{s}/{s}", .{ cfg.bucket, enc_key.items });

        const dates = formatAmzDate(epoch_secs);
        const scope = try std.fmt.allocPrint(scratch, "{s}/{s}/s3/aws4_request", .{ dates.date_stamp, cfg.region });
        const raw_credential = try std.fmt.allocPrint(scratch, "{s}/{s}", .{ cfg.access_key, scope });
        var enc_cred: std.ArrayList(u8) = .empty;
        try encoding.appendPercentEncoded(scratch, &enc_cred, raw_credential, true);

        const signed_headers = if (content_type != null) "content-type;host" else "host";
        const encoded_signed_headers = if (content_type != null) "content-type%3Bhost" else "host";

        var expires_buf: [20]u8 = undefined;
        const expires_str = encoding.formatUintBuf(&expires_buf, expires_seconds);
        const canonical_query = try std.fmt.allocPrint(
            scratch,
            "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential={s}&X-Amz-Date={s}&X-Amz-Expires={s}&X-Amz-SignedHeaders={s}",
            .{ enc_cred.items, dates.amz_date, expires_str, encoded_signed_headers },
        );

        var canon_hasher = Sha256.init(.{});
        canon_hasher.update(@tagName(method));
        canon_hasher.update("\n");
        canon_hasher.update(canonical_uri);
        canon_hasher.update("\n");
        canon_hasher.update(canonical_query);
        canon_hasher.update("\n");
        if (content_type) |ct| {
            canon_hasher.update("content-type:");
            canon_hasher.update(ct);
            canon_hasher.update("\n");
        }
        canon_hasher.update("host:");
        canon_hasher.update(host_header);
        canon_hasher.update("\n\n");
        canon_hasher.update(signed_headers);
        canon_hasher.update("\nUNSIGNED-PAYLOAD");

        var canon_hash: [Sha256.digest_length]u8 = undefined;
        canon_hasher.final(&canon_hash);
        const canon_hex = std.fmt.bytesToHex(canon_hash, .lower);

        const k_signing = try deriveSigningKey(allocator, cfg.secret_key, &dates.date_stamp, cfg.region);
        const sig = signStringToSign(&k_signing, &dates.amz_date, scope, &canon_hex);
        const sig_hex = std.fmt.bytesToHex(sig, .lower);

        return std.fmt.allocPrint(
            allocator,
            "{s}/{s}/{s}?{s}&X-Amz-Signature={s}",
            .{ clean_endpoint, cfg.bucket, enc_key.items, canonical_query, sig_hex },
        );
    }

    fn signedRequest(
        self: S3Backend,
        allocator: std.mem.Allocator,
        method: std.http.Method,
        key: []const u8,
        payload: []const u8,
        content_type: ?[]const u8,
    ) ![]u8 {
        var scratch_buf: [2048]u8 = undefined;
        var scratch_sfa = std.heap.BufferFirstAllocator.init(&scratch_buf, allocator);
        var scratch_arena = std.heap.ArenaAllocator.init(scratch_sfa.allocator());
        defer scratch_arena.deinit();
        const scratch = scratch_arena.allocator();

        const clean_endpoint = std.mem.trimEnd(u8, self.cfg.endpoint, "/");
        const clean_key = std.mem.trimStart(u8, key, "/");
        var enc_key: std.ArrayList(u8) = .empty;
        try encoding.appendPercentEncoded(scratch, &enc_key, clean_key, false);

        const endpoint_uri = try std.Uri.parse(clean_endpoint);
        const host = try formatHostHeader(scratch, endpoint_uri);
        const base_path = std.mem.trimEnd(u8, endpoint_uri.path.percent_encoded, "/");
        const canonical_uri = if (base_path.len > 0)
            try std.fmt.allocPrint(scratch, "{s}/{s}/{s}", .{ base_path, self.cfg.bucket, enc_key.items })
        else
            try std.fmt.allocPrint(scratch, "/{s}/{s}", .{ self.cfg.bucket, enc_key.items });
        const url = try std.fmt.allocPrint(scratch, "{s}/{s}/{s}", .{ clean_endpoint, self.cfg.bucket, enc_key.items });

        const now: u64 = @intCast(std.Io.Clock.real.now(self.io).toSeconds());
        const signed = try signRequest(allocator, self.cfg, method, host, canonical_uri, payload, now);
        defer allocator.free(signed.auth_header);

        var client = std.http.Client{
            .allocator = allocator,
            .io = self.io,
        };
        defer client.deinit();

        var aw = std.Io.Writer.Allocating.init(allocator);
        defer aw.deinit();

        var extra_headers = [_]std.http.Header{
            .{ .name = "x-amz-date", .value = &signed.amz_date },
            .{ .name = "x-amz-content-sha256", .value = &signed.payload_hex },
            .{ .name = "authorization", .value = signed.auth_header },
        };

        const res = try client.fetch(.{
            .location = .{ .url = url },
            .method = method,
            .payload = if (payload.len > 0) payload else null,
            .headers = .{
                .content_type = if (content_type) |ct| .{ .override = ct } else .default,
            },
            .extra_headers = &extra_headers,
            .response_writer = &aw.writer,
        });

        if (res.status == .not_found) return error.ObjectNotFound;
        if (res.status == .forbidden or res.status == .unauthorized) return error.S3AccessDenied;
        if (@backingInt(res.status) >= 300) {
            return error.S3RequestFailed;
        }
        return aw.toOwnedSlice();
    }

    pub const SignedHeaders = struct {
        amz_date: [16]u8,
        payload_hex: [Sha256.digest_length * 2]u8,
        auth_header: []u8,
    };

    pub fn signRequest(
        allocator: std.mem.Allocator,
        cfg: S3Config,
        method: std.http.Method,
        host: []const u8,
        canonical_uri: []const u8,
        payload: []const u8,
        epoch_secs: u64,
    ) !SignedHeaders {
        var scratch_buf: [512]u8 = undefined;
        var scratch_sfa = std.heap.BufferFirstAllocator.init(&scratch_buf, allocator);
        var scratch_arena = std.heap.ArenaAllocator.init(scratch_sfa.allocator());
        defer scratch_arena.deinit();
        const scratch = scratch_arena.allocator();

        const dates = formatAmzDate(epoch_secs);

        var payload_hash: [Sha256.digest_length]u8 = undefined;
        Sha256.hash(payload, &payload_hash, .{});
        const payload_hex = std.fmt.bytesToHex(payload_hash, .lower);

        const signed_headers = "host;x-amz-content-sha256;x-amz-date";

        var canon_hasher = Sha256.init(.{});
        canon_hasher.update(@tagName(method));
        canon_hasher.update("\n");
        canon_hasher.update(canonical_uri);
        canon_hasher.update("\n\nhost:");
        canon_hasher.update(host);
        canon_hasher.update("\nx-amz-content-sha256:");
        canon_hasher.update(&payload_hex);
        canon_hasher.update("\nx-amz-date:");
        canon_hasher.update(&dates.amz_date);
        canon_hasher.update("\n\n");
        canon_hasher.update(signed_headers);
        canon_hasher.update("\n");
        canon_hasher.update(&payload_hex);

        var canon_hash: [Sha256.digest_length]u8 = undefined;
        canon_hasher.final(&canon_hash);
        const canon_hex = std.fmt.bytesToHex(canon_hash, .lower);

        const scope = try std.fmt.allocPrint(scratch, "{s}/{s}/s3/aws4_request", .{ dates.date_stamp, cfg.region });
        const k_signing = try deriveSigningKey(allocator, cfg.secret_key, &dates.date_stamp, cfg.region);
        const sig = signStringToSign(&k_signing, &dates.amz_date, scope, &canon_hex);
        const sig_hex = std.fmt.bytesToHex(sig, .lower);

        const auth_header = try std.fmt.allocPrint(
            allocator,
            "AWS4-HMAC-SHA256 Credential={s}/{s}, SignedHeaders={s}, Signature={s}",
            .{ cfg.access_key, scope, signed_headers, sig_hex },
        );

        return .{
            .amz_date = dates.amz_date,
            .payload_hex = payload_hex,
            .auth_header = auth_header,
        };
    }

    const AmzDates = struct {
        date_stamp: [8]u8,
        amz_date: [16]u8,
    };

    fn formatAmzDate(epoch_secs: u64) AmzDates {
        const es = std.time.epoch.EpochSeconds{ .secs = epoch_secs };
        const yd = es.getEpochDay().calculateYearDay();
        const md = yd.calculateMonthDay();
        const ds = es.getDaySeconds();

        var out: AmzDates = undefined;
        _ = std.fmt.bufPrint(&out.date_stamp, "{d:0>4}{d:0>2}{d:0>2}", .{
            yd.year, md.month.numeric(), md.day_index + 1,
        }) catch unreachable;
        _ = std.fmt.bufPrint(&out.amz_date, "{s}T{d:0>2}{d:0>2}{d:0>2}Z", .{
            out.date_stamp, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute(),
        }) catch unreachable;
        return out;
    }

    fn formatHostHeader(arena: std.mem.Allocator, uri: std.Uri) ![]const u8 {
        const host_comp = uri.host orelse return error.InvalidS3Endpoint;
        const host_only = host_comp.percent_encoded;
        if (uri.port) |port| {
            const is_default_http = port == 80 and std.ascii.eqlIgnoreCase(uri.scheme, "http");
            const is_default_https = port == 443 and std.ascii.eqlIgnoreCase(uri.scheme, "https");
            if (!is_default_http and !is_default_https) {
                return std.fmt.allocPrint(arena, "{s}:{d}", .{ host_only, port });
            }
        }
        return host_only;
    }

    fn deriveSigningKey(
        allocator: std.mem.Allocator,
        secret_key: []const u8,
        date_stamp: *const [8]u8,
        region: []const u8,
    ) ![HmacSha256.mac_length]u8 {
        var stack_secret: [128]u8 = undefined;
        const needed = 4 + secret_key.len;
        const heap_secret = if (needed > stack_secret.len) try allocator.alloc(u8, needed) else null;
        defer if (heap_secret) |buf| allocator.free(buf);

        const k_secret = if (heap_secret) |buf| buf else stack_secret[0..needed];
        @memcpy(k_secret[0..4], "AWS4");
        @memcpy(k_secret[4..], secret_key);

        const k_date = hmac(k_secret, date_stamp);
        const k_region = hmac(&k_date, region);
        const k_service = hmac(&k_region, "s3");
        return hmac(&k_service, "aws4_request");
    }

    fn signStringToSign(
        k_signing: *const [HmacSha256.mac_length]u8,
        amz_date: *const [16]u8,
        scope: []const u8,
        canon_hex: *const [Sha256.digest_length * 2]u8,
    ) [HmacSha256.mac_length]u8 {
        var h = HmacSha256.init(k_signing);
        h.update("AWS4-HMAC-SHA256\n");
        h.update(amz_date);
        h.update("\n");
        h.update(scope);
        h.update("\n");
        h.update(canon_hex);
        var out: [HmacSha256.mac_length]u8 = undefined;
        h.final(&out);
        return out;
    }

    fn hmac(key: []const u8, msg: []const u8) [HmacSha256.mac_length]u8 {
        var out: [HmacSha256.mac_length]u8 = undefined;
        HmacSha256.create(&out, msg, key);
        return out;
    }
};

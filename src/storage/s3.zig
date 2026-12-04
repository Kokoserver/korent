//! Pure-Zig S3-compatible object storage backend using AWS SigV4 (`AWS4-HMAC-SHA256`)
//! and path-style URLs (`{endpoint}/{bucket}/{key}`) for AWS S3, Cloudflare R2, MinIO, and Contabo.

const std = @import("std");
const Sha256 = std.crypto.hash.sha2.Sha256;
const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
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
        const encoded_key = try uriEncode(allocator, clean_key, false);
        defer allocator.free(encoded_key);
        if (self.cfg.public_base_url) |base| {
            const clean_base = std.mem.trimEnd(u8, base, "/");
            return std.fmt.allocPrint(allocator, "{s}/{s}", .{ clean_base, encoded_key });
        }
        const clean_endpoint = std.mem.trimEnd(u8, self.cfg.endpoint, "/");
        return std.fmt.allocPrint(allocator, "{s}/{s}/{s}", .{ clean_endpoint, self.cfg.bucket, encoded_key });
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

        const clean_endpoint = std.mem.trimEnd(u8, cfg.endpoint, "/");
        const clean_key = std.mem.trimStart(u8, key, "/");

        const encoded_key = try uriEncode(allocator, clean_key, false);
        defer allocator.free(encoded_key);
        const canonical_uri = try std.fmt.allocPrint(allocator, "/{s}/{s}", .{ cfg.bucket, encoded_key });
        defer allocator.free(canonical_uri);

        const uri = try std.Uri.parse(clean_endpoint);
        const host_only = uri.host.?.percent_encoded;
        const host_header = if (uri.port) |port|
            try std.fmt.allocPrint(allocator, "{s}:{d}", .{ host_only, port })
        else
            try allocator.dupe(u8, host_only);
        defer allocator.free(host_header);

        const es = std.time.epoch.EpochSeconds{ .secs = epoch_secs };
        const yd = es.getEpochDay().calculateYearDay();
        const md = yd.calculateMonthDay();
        const ds = es.getDaySeconds();

        var date_stamp: [8]u8 = undefined;
        _ = std.fmt.bufPrint(&date_stamp, "{d:0>4}{d:0>2}{d:0>2}", .{
            yd.year, md.month.numeric(), md.day_index + 1,
        }) catch unreachable;

        var amz_date: [16]u8 = undefined;
        _ = std.fmt.bufPrint(&amz_date, "{s}T{d:0>2}{d:0>2}{d:0>2}Z", .{
            date_stamp, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute(),
        }) catch unreachable;

        const scope = try std.fmt.allocPrint(allocator, "{s}/{s}/s3/aws4_request", .{ date_stamp, cfg.region });
        defer allocator.free(scope);

        const raw_credential = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ cfg.access_key, scope });
        defer allocator.free(raw_credential);
        const encoded_credential = try uriEncode(allocator, raw_credential, true);
        defer allocator.free(encoded_credential);

        const signed_headers = if (content_type != null) "content-type;host" else "host";
        const encoded_signed_headers = if (content_type != null) "content-type%3Bhost" else "host";

        const canonical_query = try std.fmt.allocPrint(
            allocator,
            "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential={s}&X-Amz-Date={s}&X-Amz-Expires={d}&X-Amz-SignedHeaders={s}",
            .{ encoded_credential, amz_date, expires_seconds, encoded_signed_headers },
        );
        defer allocator.free(canonical_query);

        const canonical_headers = if (content_type) |ct|
            try std.fmt.allocPrint(allocator, "content-type:{s}\nhost:{s}\n", .{ ct, host_header })
        else
            try std.fmt.allocPrint(allocator, "host:{s}\n", .{host_header});
        defer allocator.free(canonical_headers);

        const canonical_req = try std.fmt.allocPrint(
            allocator,
            "{s}\n{s}\n{s}\n{s}\n{s}\nUNSIGNED-PAYLOAD",
            .{ @tagName(method), canonical_uri, canonical_query, canonical_headers, signed_headers },
        );
        defer allocator.free(canonical_req);

        var canon_hash: [Sha256.digest_length]u8 = undefined;
        Sha256.hash(canonical_req, &canon_hash, .{});
        const canon_hex = std.fmt.bytesToHex(canon_hash, .lower);

        const string_to_sign = try std.fmt.allocPrint(
            allocator,
            "AWS4-HMAC-SHA256\n{s}\n{s}\n{s}",
            .{ amz_date, scope, canon_hex },
        );
        defer allocator.free(string_to_sign);

        const k_secret = try std.fmt.allocPrint(allocator, "AWS4{s}", .{cfg.secret_key});
        defer allocator.free(k_secret);

        const k_date = hmac(k_secret, &date_stamp);
        const k_region = hmac(&k_date, cfg.region);
        const k_service = hmac(&k_region, "s3");
        const k_signing = hmac(&k_service, "aws4_request");
        const sig = hmac(&k_signing, string_to_sign);
        const sig_hex = std.fmt.bytesToHex(sig, .lower);

        return std.fmt.allocPrint(
            allocator,
            "{s}{s}?{s}&X-Amz-Signature={s}",
            .{ clean_endpoint, canonical_uri, canonical_query, sig_hex },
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
        const clean_endpoint = std.mem.trimEnd(u8, self.cfg.endpoint, "/");
        const clean_key = std.mem.trimStart(u8, key, "/");
        const canonical_uri = try std.fmt.allocPrint(allocator, "/{s}/{s}", .{ self.cfg.bucket, clean_key });
        defer allocator.free(canonical_uri);

        const url = try std.fmt.allocPrint(allocator, "{s}{s}", .{ clean_endpoint, canonical_uri });
        defer allocator.free(url);

        const uri = try std.Uri.parse(url);
        const host = uri.host.?.percent_encoded;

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

        if (@intFromEnum(res.status) >= 300) {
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
        const es = std.time.epoch.EpochSeconds{ .secs = epoch_secs };
        const yd = es.getEpochDay().calculateYearDay();
        const md = yd.calculateMonthDay();
        const ds = es.getDaySeconds();

        var date_stamp: [8]u8 = undefined;
        _ = std.fmt.bufPrint(&date_stamp, "{d:0>4}{d:0>2}{d:0>2}", .{
            yd.year, md.month.numeric(), md.day_index + 1,
        }) catch unreachable;

        var amz_date: [16]u8 = undefined;
        _ = std.fmt.bufPrint(&amz_date, "{s}T{d:0>2}{d:0>2}{d:0>2}Z", .{
            date_stamp, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute(),
        }) catch unreachable;

        var payload_hash: [Sha256.digest_length]u8 = undefined;
        Sha256.hash(payload, &payload_hash, .{});
        const payload_hex = std.fmt.bytesToHex(payload_hash, .lower);

        const signed_headers = "host;x-amz-content-sha256;x-amz-date";
        const canonical_req = try std.fmt.allocPrint(
            allocator,
            "{s}\n{s}\n\nhost:{s}\nx-amz-content-sha256:{s}\nx-amz-date:{s}\n\n{s}\n{s}",
            .{ @tagName(method), canonical_uri, host, payload_hex, amz_date, signed_headers, payload_hex },
        );
        defer allocator.free(canonical_req);

        var canon_hash: [Sha256.digest_length]u8 = undefined;
        Sha256.hash(canonical_req, &canon_hash, .{});
        const canon_hex = std.fmt.bytesToHex(canon_hash, .lower);

        const scope = try std.fmt.allocPrint(allocator, "{s}/{s}/s3/aws4_request", .{ date_stamp, cfg.region });
        defer allocator.free(scope);

        const string_to_sign = try std.fmt.allocPrint(
            allocator,
            "AWS4-HMAC-SHA256\n{s}\n{s}\n{s}",
            .{ amz_date, scope, canon_hex },
        );
        defer allocator.free(string_to_sign);

        const k_secret = try std.fmt.allocPrint(allocator, "AWS4{s}", .{cfg.secret_key});
        defer allocator.free(k_secret);

        const k_date = hmac(k_secret, &date_stamp);
        const k_region = hmac(&k_date, cfg.region);
        const k_service = hmac(&k_region, "s3");
        const k_signing = hmac(&k_service, "aws4_request");
        const sig = hmac(&k_signing, string_to_sign);
        const sig_hex = std.fmt.bytesToHex(sig, .lower);

        const auth_header = try std.fmt.allocPrint(
            allocator,
            "AWS4-HMAC-SHA256 Credential={s}/{s}, SignedHeaders={s}, Signature={s}",
            .{ cfg.access_key, scope, signed_headers, sig_hex },
        );

        return .{
            .amz_date = amz_date,
            .payload_hex = payload_hex,
            .auth_header = auth_header,
        };
    }

    fn hmac(key: []const u8, msg: []const u8) [HmacSha256.mac_length]u8 {
        var out: [HmacSha256.mac_length]u8 = undefined;
        HmacSha256.create(&out, msg, key);
        return out;
    }

    fn uriEncode(allocator: std.mem.Allocator, input: []const u8, encode_slash: bool) ![]u8 {
        const hex = "0123456789ABCDEF";
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        for (input) |c| {
            const is_unreserved = std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~';
            if (is_unreserved or (!encode_slash and c == '/')) {
                try out.append(allocator, c);
            } else {
                try out.appendSlice(allocator, &.{ '%', hex[c >> 4], hex[c & 0x0F] });
            }
        }
        return out.toOwnedSlice(allocator);
    }
};

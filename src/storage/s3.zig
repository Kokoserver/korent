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
};

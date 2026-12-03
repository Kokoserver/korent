//! HS256 JSON Web Token (JWT) signing and constant-time verification.
//! Uses `std.crypto.auth.hmac.sha2.HmacSha256` and `std.base64.url_safe_no_pad`.

const std = @import("std");
const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
const b64url = std.base64.url_safe_no_pad;
const config = @import("../core/config.zig");
const Uuid = @import("../types/uuid.zig").Uuid;
const redis = @import("../jobs/redis.zig");

const jwt_header_json = "{\"alg\":\"HS256\",\"typ\":\"JWT\"}";

/// Standard JWT payload claims supported by Korent.
pub const Claims = struct {
    sub: []const u8,
    role: []const u8 = "user",
    permissions: ?[]const []const u8 = null,
    jti: ?[]const u8 = null,
    token_type: []const u8 = "access",
    iat: i64 = 0,
    exp: i64,
};

/// Errors returned during JWT parsing or verification.
pub const Error = error{
    InvalidFormat,
    InvalidHeader,
    InvalidSignature,
    Expired,
    InvalidClaims,
    OutOfMemory,
};

/// Signs `claims` into an HS256 JWT string (`<header>.<payload>.<signature>`).
pub fn sign(allocator: std.mem.Allocator, secret: []const u8, claims: Claims) ![]u8 {
    return signPayload(allocator, secret, claims);
}

/// Serializes and signs an arbitrary JSON payload using the HS256 JWT format.
pub fn signPayload(allocator: std.mem.Allocator, secret: []const u8, payload: anytype) ![]u8 {
    // Step 1: Base64url-encode the fixed HS256 header.
    const header_b64_len = b64url.Encoder.calcSize(jwt_header_json.len);
    const header_b64 = try allocator.alloc(u8, header_b64_len);
    defer allocator.free(header_b64);
    _ = b64url.Encoder.encode(header_b64, jwt_header_json);

    // Step 2: Serialize and base64url-encode the claims JSON payload.
    const payload_json = try std.json.Stringify.valueAlloc(allocator, payload, .{ .emit_null_optional_fields = false });
    defer allocator.free(payload_json);

    const payload_b64_len = b64url.Encoder.calcSize(payload_json.len);
    const payload_b64 = try allocator.alloc(u8, payload_b64_len);
    defer allocator.free(payload_b64);
    _ = b64url.Encoder.encode(payload_b64, payload_json);

    // Step 3: Compute HMAC-SHA256 over "<header>.<payload>" and append the encoded signature.
    const signing_input = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ header_b64, payload_b64 });
    defer allocator.free(signing_input);

    var mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&mac, signing_input, secret);

    var sig_b64: [b64url.Encoder.calcSize(HmacSha256.mac_length)]u8 = undefined;
    _ = b64url.Encoder.encode(&sig_b64, &mac);

    return try std.fmt.allocPrint(allocator, "{s}.{s}", .{ signing_input, sig_b64 });
}

/// Signs an access token with a fresh UUIDv4 `jti` using `cfg.token_ttl_seconds`.
pub fn signForUser(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config.AuthConfig,
    sub: []const u8,
    role: []const u8,
) ![]u8 {
    return signUserToken(allocator, io, cfg, sub, role, null, "access", cfg.token_ttl_seconds);
}

/// Signs an access token carrying the user's explicit permission strings.
pub fn signForUserWithPermissions(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config.AuthConfig,
    sub: []const u8,
    role: []const u8,
    permissions: []const []const u8,
) ![]u8 {
    return signUserToken(allocator, io, cfg, sub, role, permissions, "access", cfg.token_ttl_seconds);
}

fn signUserToken(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config.AuthConfig,
    sub: []const u8,
    role: []const u8,
    permissions: ?[]const []const u8,
    token_type: []const u8,
    ttl_seconds: u64,
) ![]u8 {
    const now = std.Io.Clock.real.now(io).toSeconds();
    var jti_buf: [36]u8 = undefined;
    const jti = Uuid.v4(io).toString(&jti_buf);
    return sign(allocator, cfg.jwt_secret, .{
        .sub = sub,
        .role = role,
        .permissions = permissions,
        .jti = jti,
        .token_type = token_type,
        .iat = now,
        .exp = now + @as(i64, @intCast(ttl_seconds)),
    });
}

/// Signs a long-lived refresh token (`token_type = "refresh"`) with a fresh UUIDv4 `jti`.
pub fn signRefreshToken(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config.AuthConfig,
    sub: []const u8,
    role: []const u8,
    ttl_seconds: u64,
) ![]u8 {
    return signUserToken(allocator, io, cfg, sub, role, null, "refresh", ttl_seconds);
}

/// Signs a refresh token carrying the permissions that should survive a refresh.
pub fn signRefreshTokenWithPermissions(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config.AuthConfig,
    sub: []const u8,
    role: []const u8,
    ttl_seconds: u64,
    permissions: []const []const u8,
) ![]u8 {
    return signUserToken(allocator, io, cfg, sub, role, permissions, "refresh", ttl_seconds);
}

/// Marks a token's `jti` as revoked in Redis until it naturally expires.
pub fn revoke(allocator: std.mem.Allocator, rc: *redis.Client, jti: []const u8, ttl_seconds: u64) !void {
    const key = try std.fmt.allocPrint(allocator, "revoked:jwt:{s}", .{jti});
    defer allocator.free(key);
    try rc.setEx(allocator, key, if (ttl_seconds == 0) 1 else ttl_seconds, "1");
}

/// Checks whether a token's `jti` has been revoked in Redis.
pub fn isRevoked(allocator: std.mem.Allocator, rc: *redis.Client, jti: []const u8) bool {
    const key = std.fmt.allocPrint(allocator, "revoked:jwt:{s}", .{jti}) catch return false;
    defer allocator.free(key);
    const val = (rc.get(allocator, key) catch return false) orelse return false;
    allocator.free(val);
    return true;
}

/// Verifies `token` against `secret` and the current wall-clock time from `io`.
pub fn verify(allocator: std.mem.Allocator, io: std.Io, secret: []const u8, token: []const u8) Error!Claims {
    const now = std.Io.Clock.real.now(io).toSeconds();
    return verifyAt(allocator, secret, token, now);
}

const max_token_bytes: usize = 8192;

/// Verifies `token` against `secret` at an explicit Unix timestamp `now_sec`.
pub fn verifyAt(allocator: std.mem.Allocator, secret: []const u8, token: []const u8, now_sec: i64) Error!Claims {
    // Step 1: Guard against empty secrets, oversized tokens, and invalid segment counts.
    if (secret.len == 0) return error.InvalidSignature;
    if (token.len == 0 or token.len > max_token_bytes) return error.InvalidFormat;

    var it = std.mem.splitScalar(u8, token, '.');
    const header_b64 = it.next() orelse return error.InvalidFormat;
    const payload_b64 = it.next() orelse return error.InvalidFormat;
    const sig_b64 = it.next() orelse return error.InvalidFormat;
    if (it.next() != null) return error.InvalidFormat;

    // Step 2: Recompute HMAC-SHA256 and compare in constant time.
    const signing_input = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ header_b64, payload_b64 });
    defer allocator.free(signing_input);

    var expected_mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&expected_mac, signing_input, secret);

    const decoded_sig_len = b64url.Decoder.calcSizeForSlice(sig_b64) catch return error.InvalidSignature;
    if (decoded_sig_len != HmacSha256.mac_length) return error.InvalidSignature;
    var actual_mac: [HmacSha256.mac_length]u8 = undefined;
    b64url.Decoder.decode(&actual_mac, sig_b64) catch return error.InvalidSignature;

    if (!std.crypto.timing_safe.eql([HmacSha256.mac_length]u8, expected_mac, actual_mac)) {
        return error.InvalidSignature;
    }

    // Step 3: Decode header and confirm algorithm is HS256.
    const header_len = b64url.Decoder.calcSizeForSlice(header_b64) catch return error.InvalidHeader;
    const header_bytes = try allocator.alloc(u8, header_len);
    defer allocator.free(header_bytes);
    b64url.Decoder.decode(header_bytes, header_b64) catch return error.InvalidHeader;

    const Header = struct { alg: []const u8, typ: ?[]const u8 = null };
    const parsed_header = std.json.parseFromSlice(Header, allocator, header_bytes, .{
        .ignore_unknown_fields = true,
    }) catch return error.InvalidHeader;
    defer parsed_header.deinit();
    if (!std.mem.eql(u8, parsed_header.value.alg, "HS256")) {
        return error.InvalidHeader;
    }
    if (parsed_header.value.typ) |typ| {
        if (!std.mem.eql(u8, typ, "JWT")) return error.InvalidHeader;
    }

    // Step 4: Decode payload JSON into Claims and check expiration.
    const payload_len = b64url.Decoder.calcSizeForSlice(payload_b64) catch return error.InvalidClaims;
    const payload_bytes = try allocator.alloc(u8, payload_len);
    defer allocator.free(payload_bytes);
    b64url.Decoder.decode(payload_bytes, payload_b64) catch return error.InvalidClaims;

    const parsed_claims = std.json.parseFromSlice(Claims, allocator, payload_bytes, .{
        .ignore_unknown_fields = true,
    }) catch return error.InvalidClaims;
    defer parsed_claims.deinit();

    if (parsed_claims.value.exp <= now_sec) {
        return error.Expired;
    }

    // Step 5: Duplicate string slices into the caller's allocator.
    const sub = try allocator.dupe(u8, parsed_claims.value.sub);
    errdefer allocator.free(sub);
    const role = try allocator.dupe(u8, parsed_claims.value.role);
    errdefer allocator.free(role);
    const jti = if (parsed_claims.value.jti) |j| try allocator.dupe(u8, j) else null;
    errdefer if (jti) |j| allocator.free(j);
    const token_type = try allocator.dupe(u8, parsed_claims.value.token_type);
    errdefer allocator.free(token_type);
    const permissions = if (parsed_claims.value.permissions) |values| blk: {
        const out = try allocator.alloc([]const u8, values.len);
        var initialized: usize = 0;
        errdefer {
            for (out[0..initialized]) |permission| allocator.free(permission);
            allocator.free(out);
        }
        for (values, 0..) |permission, i| {
            out[i] = try allocator.dupe(u8, permission);
            initialized += 1;
        }
        break :blk out;
    } else null;

    return .{
        .sub = sub,
        .role = role,
        .permissions = permissions,
        .jti = jti,
        .token_type = token_type,
        .iat = parsed_claims.value.iat,
        .exp = parsed_claims.value.exp,
    };
}

/// Releases all allocator-owned data returned by `verify` or `verifyAt`.
pub fn freeClaims(allocator: std.mem.Allocator, claims: Claims) void {
    allocator.free(claims.sub);
    allocator.free(claims.role);
    if (claims.permissions) |permissions| {
        for (permissions) |permission| allocator.free(permission);
        allocator.free(permissions);
    }
    if (claims.jti) |jti| allocator.free(jti);
    allocator.free(claims.token_type);
}

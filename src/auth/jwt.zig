//! HS256 JSON Web Token (JWT) signing and constant-time verification.
//! Uses `std.crypto.auth.hmac.sha2.HmacSha256` and `std.base64.url_safe_no_pad`.
//!
//! Contributor notes (Security & Performance):
//! - **Signature check first**: `verifyAt` always verifies the HMAC-SHA256 tag in
//!   constant time (`std.crypto.timing_safe.eql`) before decoding or JSON-parsing
//!   untrusted header/payload bytes, mitigating parser-DoS and oracle attacks.
//! - **Algorithm pinning**: Only `"HS256"` (and optional `"typ": "JWT"`) is accepted.
//!   Tokens signed by Korent hit a zero-allocation fast path that compares the raw
//!   header segment directly against the comptime-encoded `jwt_header_b64`.
//! - **Allocation profile**:
//!   - `signPayload` performs 2 allocations total (serialized JSON + final token buffer)
//!     by encoding directly into the final `<header>.<payload>.<sig>` buffer.
//!   - `verifyAt` slices `signing_input` directly from the input `token` (0 allocs)
//!     and decodes typical headers/payloads onto the stack before falling back to heap.
//!   - Returned `Claims` strings are owned by the caller's `allocator`; free with
//!     `freeClaims` unless using a per-request arena.

const std = @import("std");
const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
const b64url = std.base64.url_safe_no_pad;
const config = @import("../core/config.zig");
const Uuid = @import("../types/uuid.zig").Uuid;
const redis = @import("../jobs/redis.zig");

const jwt_header_json = "{\"alg\":\"HS256\",\"typ\":\"JWT\"}";

/// Comptime base64url-encoded HS256 JWT header (`eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9`).
/// Eliminates runtime header encoding on every `signPayload` and enables a fast-path
/// check in `verifyAt` for Korent-issued tokens.
const jwt_header_b64: [b64url.Encoder.calcSize(jwt_header_json.len)]u8 = blk: {
    var buf: [b64url.Encoder.calcSize(jwt_header_json.len)]u8 = undefined;
    _ = b64url.Encoder.encode(&buf, jwt_header_json);
    break :blk buf;
};

const jwt_sig_b64_len = b64url.Encoder.calcSize(HmacSha256.mac_length);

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
/// Assembles `<header>.<payload>.<signature>` in a single output allocation.
pub fn signPayload(allocator: std.mem.Allocator, secret: []const u8, payload: anytype) ![]u8 {
    // Step 1: Serialize the claims payload to compact JSON.
    const payload_json = try std.json.Stringify.valueAlloc(allocator, payload, .{ .emit_null_optional_fields = false });
    defer allocator.free(payload_json);

    // Step 2: Allocate the exact final token buffer once: `<header>.<payload>.<sig>`.
    const payload_b64_len = b64url.Encoder.calcSize(payload_json.len);
    const signing_len = jwt_header_b64.len + 1 + payload_b64_len;
    const total_len = signing_len + 1 + jwt_sig_b64_len;

    const out = try allocator.alloc(u8, total_len);
    errdefer allocator.free(out);

    // Step 3: Write the comptime header, separator, and base64url-encoded payload directly into `out`.
    @memcpy(out[0..jwt_header_b64.len], &jwt_header_b64);
    out[jwt_header_b64.len] = '.';
    _ = b64url.Encoder.encode(out[jwt_header_b64.len + 1 .. signing_len], payload_json);

    // Step 4: Compute HMAC-SHA256 over the contiguous `<header>.<payload>` prefix and encode the signature.
    var mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&mac, out[0..signing_len], secret);

    out[signing_len] = '.';
    _ = b64url.Encoder.encode(out[signing_len + 1 ..], &mac);
    return out;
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
    var key_buf: [128]u8 = undefined;
    const key = if (std.fmt.bufPrint(&key_buf, "revoked:jwt:{s}", .{jti})) |k|
        k
    else |_|
        try std.fmt.allocPrint(allocator, "revoked:jwt:{s}", .{jti});
    defer if (key.ptr != &key_buf) allocator.free(key);
    try rc.setEx(allocator, key, if (ttl_seconds == 0) 1 else ttl_seconds, "1");
}

/// Checks whether a token's `jti` has been revoked in Redis.
pub fn isRevoked(allocator: std.mem.Allocator, rc: anytype, jti: []const u8) !bool {
    var key_buf: [128]u8 = undefined;
    const key = if (std.fmt.bufPrint(&key_buf, "revoked:jwt:{s}", .{jti})) |k|
        k
    else |_|
        try std.fmt.allocPrint(allocator, "revoked:jwt:{s}", .{jti});
    defer if (key.ptr != &key_buf) allocator.free(key);
    const val = (try rc.get(allocator, key)) orelse return false;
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

    // Step 2: Recompute HMAC-SHA256 over the contiguous `<header>.<payload>` slice
    // directly inside `token` (zero allocation) and compare in constant time.
    const signing_input = token[0 .. header_b64.len + 1 + payload_b64.len];

    var expected_mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&expected_mac, signing_input, secret);

    const decoded_sig_len = b64url.Decoder.calcSizeForSlice(sig_b64) catch return error.InvalidSignature;
    if (decoded_sig_len != HmacSha256.mac_length) return error.InvalidSignature;
    var actual_mac: [HmacSha256.mac_length]u8 = undefined;
    b64url.Decoder.decode(&actual_mac, sig_b64) catch return error.InvalidSignature;

    if (!std.crypto.timing_safe.eql([HmacSha256.mac_length]u8, expected_mac, actual_mac)) {
        return error.InvalidSignature;
    }

    // Step 3: Validate the JWT header is HS256.
    // Fast path: Korent-issued tokens match the pre-encoded header byte-for-byte,
    // skipping base64 decoding and JSON parsing entirely.
    if (!std.mem.eql(u8, header_b64, &jwt_header_b64)) {
        const header_len = b64url.Decoder.calcSizeForSlice(header_b64) catch return error.InvalidHeader;
        var header_stack: [256]u8 = undefined;
        const header_heap: ?[]u8 = if (header_len <= header_stack.len) null else try allocator.alloc(u8, header_len);
        defer if (header_heap) |buf| allocator.free(buf);
        const header_bytes = if (header_heap) |buf| buf else header_stack[0..header_len];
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
    }

    // Step 4: Decode payload JSON into Claims (using stack buffer for typical payloads) and check expiration.
    const payload_len = b64url.Decoder.calcSizeForSlice(payload_b64) catch return error.InvalidClaims;
    var payload_stack: [2048]u8 = undefined;
    const payload_heap: ?[]u8 = if (payload_len <= payload_stack.len) null else try allocator.alloc(u8, payload_len);
    defer if (payload_heap) |buf| allocator.free(buf);
    const payload_bytes = if (payload_heap) |buf| buf else payload_stack[0..payload_len];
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

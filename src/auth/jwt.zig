//! HS256 JSON Web Token (JWT) signing and constant-time verification (RFC 7519).
//! Uses `std.crypto.auth.hmac.sha2.HmacSha256` and `std.base64.url_safe_no_pad`.
//!
//! Zig 0.17.0 learning references:
//! - Compile-time evaluation (`comptime`): https://ziglang.org/documentation/0.17.0/#comptime
//! - `errdefer` cleanup on error paths: https://ziglang.org/documentation/0.17.0/#errdefer
//! - `std.heap.StackFallbackAllocator`: stack buffer with heap fallback for temporary allocations
//! - `std.crypto.timing_safe.eql`: constant-time MAC comparison preventing timing side-channels
//!
//! Security & performance assumptions:
//! - **Signature check first**: `verifyAt` / `verifyAtLeaky` always verify the HMAC-SHA256 tag
//!   in constant time before base64-decoding or JSON-parsing untrusted header/payload bytes,
//!   mitigating parser-DoS and oracle attacks.
//! - **Algorithm pinning**: Only `"HS256"` (and optional `"typ": "JWT"`) is accepted.
//!   Tokens signed by Korent hit a zero-allocation fast path that compares the raw header
//!   segment directly against the comptime-encoded `jwt_header_b64`.
//! - **Token size cap**: Tokens larger than `max_token_bytes` (8192 bytes) are rejected upfront
//!   to bound stack/heap work on untrusted `Authorization` headers.
//! - **Allocation profile**:
//!   - `signPayload` serializes typical payloads (< 1 KiB) on the stack via `std.Io.Writer.fixed`
//!     and performs only 1 heap allocation for the final `<header>.<payload>.<sig>` token.
//!   - `verifyAt` slices `signing_input` directly from `token` (0 allocs) and uses
//!     `stackFallback(4096, allocator)` for temporary JSON parse state; caller frees returned
//!     `Claims` via `freeClaims`.
//!   - `verifyAtLeaky` / `verifyLeaky` are designed for per-request arenas (`req.arena`):
//!     they parse with `std.json.parseFromSliceLeaky` and never require `freeClaims`.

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
/// Assembles `<header>.<payload>.<signature>` in a single output allocation when the
/// serialized JSON fits inside a 1 KiB stack buffer.
pub fn signPayload(allocator: std.mem.Allocator, secret: []const u8, payload: anytype) ![]u8 {
    // Step 1: Serialize the claims payload into a 1 KiB stack writer; fall back to heap only for large payloads.
    var json_stack: [1024]u8 = undefined;
    var fw = std.Io.Writer.fixed(&json_stack);
    var json_heap: ?[]u8 = null;
    defer if (json_heap) |buf| allocator.free(buf);

    const payload_json: []const u8 = if (std.json.Stringify.value(
        payload,
        .{ .emit_null_optional_fields = false },
        &fw,
    )) |_|
        fw.buffered()
    else |err| switch (err) {
        error.WriteFailed => blk: {
            const heap_buf = try std.json.Stringify.valueAlloc(allocator, payload, .{ .emit_null_optional_fields = false });
            json_heap = heap_buf;
            break :blk heap_buf;
        },
    };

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
    const clamped_ttl: i64 = @intCast(@min(ttl_seconds, @as(u64, std.math.maxInt(i64))));
    var jti_buf: [36]u8 = undefined;
    const jti = Uuid.v4(io).toString(&jti_buf);
    return sign(allocator, cfg.jwt_secret, .{
        .sub = sub,
        .role = role,
        .permissions = permissions,
        .jti = jti,
        .token_type = token_type,
        .iat = now,
        .exp = now +| clamped_ttl,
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
/// Assumes `rc` implements `get(allocator, key) !?[]u8` (duck-typed for Redis mocks in tests).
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
/// Caller owns returned strings and must release them with `freeClaims`.
pub fn verify(allocator: std.mem.Allocator, io: std.Io, secret: []const u8, token: []const u8) Error!Claims {
    const now = std.Io.Clock.real.now(io).toSeconds();
    return verifyAt(allocator, secret, token, now);
}

/// Arena-optimized variant of `verify` for request handlers (`req.arena`).
/// Never call `freeClaims` on the returned `Claims`.
pub fn verifyLeaky(arena: std.mem.Allocator, io: std.Io, secret: []const u8, token: []const u8) Error!Claims {
    const now = std.Io.Clock.real.now(io).toSeconds();
    return verifyAtLeaky(arena, secret, token, now);
}

const max_token_bytes: usize = 8192;

fn verifySignatureAndHeader(
    scratch_alloc: std.mem.Allocator,
    secret: []const u8,
    token: []const u8,
) Error![]const u8 {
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
        const header_heap: ?[]u8 = if (header_len <= header_stack.len) null else try scratch_alloc.alloc(u8, header_len);
        defer if (header_heap) |buf| scratch_alloc.free(buf);
        const header_bytes = if (header_heap) |buf| buf else header_stack[0..header_len];
        b64url.Decoder.decode(header_bytes, header_b64) catch return error.InvalidHeader;

        const Header = struct { alg: []const u8, typ: ?[]const u8 = null };
        const parsed_header = std.json.parseFromSlice(Header, scratch_alloc, header_bytes, .{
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

    return payload_b64;
}

/// Verifies `token` against `secret` at an explicit Unix timestamp `now_sec`.
/// Caller owns the returned `Claims` strings and must call `freeClaims(allocator, claims)`.
pub fn verifyAt(allocator: std.mem.Allocator, secret: []const u8, token: []const u8, now_sec: i64) Error!Claims {
    // Use a 4 KiB stack fallback for temporary JSON parser internals so standard JWTs
    // only allocate the returned Claims strings on `allocator`.
    var parse_buf: [4096]u8 = undefined;
    var parse_sfa = std.heap.BufferFirstAllocator.init(&parse_buf, allocator);
    const parse_alloc = parse_sfa.allocator();

    const payload_b64 = try verifySignatureAndHeader(parse_alloc, secret, token);

    const payload_len = b64url.Decoder.calcSizeForSlice(payload_b64) catch return error.InvalidClaims;
    var payload_stack: [2048]u8 = undefined;
    const payload_heap: ?[]u8 = if (payload_len <= payload_stack.len) null else try allocator.alloc(u8, payload_len);
    defer if (payload_heap) |buf| allocator.free(buf);
    const payload_bytes = if (payload_heap) |buf| buf else payload_stack[0..payload_len];
    b64url.Decoder.decode(payload_bytes, payload_b64) catch return error.InvalidClaims;

    const parsed_claims = std.json.parseFromSlice(Claims, parse_alloc, payload_bytes, .{
        .ignore_unknown_fields = true,
    }) catch return error.InvalidClaims;
    defer parsed_claims.deinit();

    if (parsed_claims.value.exp <= now_sec) {
        return error.Expired;
    }

    // Duplicate string slices into the caller's allocator so `parsed_claims` can be freed.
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

/// Arena-optimized variant of `verifyAt`.
/// Assumption: `arena` MUST be an arena allocator (such as `req.arena`); temporary parse state
/// and decoded payload bytes are retained until the arena is reset/deinitialized.
pub fn verifyAtLeaky(arena: std.mem.Allocator, secret: []const u8, token: []const u8, now_sec: i64) Error!Claims {
    const payload_b64 = try verifySignatureAndHeader(arena, secret, token);

    const payload_len = b64url.Decoder.calcSizeForSlice(payload_b64) catch return error.InvalidClaims;
    const payload_bytes = try arena.alloc(u8, payload_len);
    b64url.Decoder.decode(payload_bytes, payload_b64) catch return error.InvalidClaims;

    const claims = std.json.parseFromSliceLeaky(Claims, arena, payload_bytes, .{
        .ignore_unknown_fields = true,
    }) catch return error.InvalidClaims;

    if (claims.exp <= now_sec) {
        return error.Expired;
    }
    return claims;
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

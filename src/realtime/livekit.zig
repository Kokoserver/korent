//! LiveKit integration for 1:1 & group audio/video calls, screen sharing, and recording (Egress).
//! Pure Zig (zero extra dependencies):
//! - HS256 LiveKit access token signing (`createToken` / `createTokenAt`)
//! - Constant-time LiveKit webhook verification (`verifyWebhook` / `verifyWebhookAt`)
//! - LiveKit Egress Twirp HTTP client (`startRoomRecording` / `stopRecording`)
//!
//! Zig 0.17.0 learning references:
//! - Streaming HMAC-SHA256 & constant-time compare (`std.crypto`):
//!   https://ziglang.org/documentation/0.17.0/std/#std.crypto
//! - `std.json.parseFromSliceLeaky`:
//!   https://ziglang.org/documentation/0.17.0/std/#std.json.parseFromSliceLeaky
//!
//! Assumptions & invariants:
//! - Webhook verification enforces `alg == "HS256"` in the decoded JWT header, constant-time
//!   signature comparison, issuer match (`iss == cfg.api_key`), expiry (`exp > now_sec`),
//!   and constant-time SHA-256 body digest match before parsing `WebhookEvent`.
//! - `verifyWebhook`, `startRoomRecording`, and `stopRecording` parse JSON via
//!   `parseFromSliceLeaky` into `allocator`; pass a request-scoped arena (`ctx.arena`).

const std = @import("std");
const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
const Sha256 = std.crypto.hash.sha2.Sha256;
const b64url = std.base64.url_safe_no_pad;
const b64std = std.base64.standard;
const config = @import("../core/config.zig");
const jwt = @import("../auth/jwt.zig");

pub const Error = error{
    InvalidFormat,
    InvalidHeader,
    InvalidSignature,
    InvalidIssuer,
    InvalidBodyHash,
    Expired,
    InvalidClaims,
    LiveKitRequestFailed,
    OutOfMemory,
};

/// Options for minting a LiveKit participant or server access token.
pub const TokenOptions = struct {
    identity: []const u8,
    name: ?[]const u8 = null,
    metadata: ?[]const u8 = null,
    room: ?[]const u8 = null,
    room_join: bool = true,
    room_create: bool = false,
    room_admin: bool = false,
    room_record: bool = false,
    can_publish: bool = true,
    can_subscribe: bool = true,
    can_publish_data: bool = true,
    /// When `false`, restricts publishing to camera + microphone (disables screen sharing).
    can_screen_share: bool = true,
    ttl_seconds: u64 = 600,
};

const VideoGrant = struct {
    roomJoin: ?bool = null,
    room: ?[]const u8 = null,
    roomCreate: ?bool = null,
    roomAdmin: ?bool = null,
    roomRecord: ?bool = null,
    canPublish: ?bool = null,
    canSubscribe: ?bool = null,
    canPublishData: ?bool = null,
    canPublishSources: ?[]const []const u8 = null,
};

const TokenPayload = struct {
    iss: []const u8,
    sub: []const u8,
    nbf: i64,
    exp: i64,
    name: ?[]const u8 = null,
    metadata: ?[]const u8 = null,
    video: VideoGrant,
};

const no_screen_share_sources = [_][]const u8{ "camera", "microphone" };

/// Signs a LiveKit HS256 access token using the current wall-clock time from `io`.
pub fn createToken(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config.LiveKitConfig,
    opts: TokenOptions,
) ![]u8 {
    const now = std.Io.Clock.real.now(io).toSeconds();
    return createTokenAt(allocator, cfg, opts, now);
}

/// Signs a LiveKit HS256 access token at an explicit Unix timestamp `now_sec`.
pub fn createTokenAt(
    allocator: std.mem.Allocator,
    cfg: config.LiveKitConfig,
    opts: TokenOptions,
    now_sec: i64,
) ![]u8 {
    const exp_sec = blk: {
        const ttl = std.math.cast(i64, opts.ttl_seconds) orelse break :blk std.math.maxInt(i64);
        break :blk std.math.add(i64, now_sec, ttl) catch std.math.maxInt(i64);
    };
    const payload = TokenPayload{
        .iss = cfg.api_key,
        .sub = opts.identity,
        .nbf = now_sec,
        .exp = exp_sec,
        .name = opts.name,
        .metadata = opts.metadata,
        .video = .{
            .roomJoin = if (opts.room_join) true else null,
            .room = opts.room,
            .roomCreate = if (opts.room_create) true else null,
            .roomAdmin = if (opts.room_admin) true else null,
            .roomRecord = if (opts.room_record) true else null,
            .canPublish = opts.can_publish,
            .canSubscribe = opts.can_subscribe,
            .canPublishData = opts.can_publish_data,
            .canPublishSources = if (opts.can_publish and !opts.can_screen_share) &no_screen_share_sources else null,
        },
    };

    return jwt.signPayload(allocator, cfg.api_secret, payload);
}

// ============================================================================
// Webhook Verification (Room, Participant, and Egress/Recording Events)
// ============================================================================

pub const RoomInfo = struct {
    sid: ?[]const u8 = null,
    name: ?[]const u8 = null,
    numParticipants: ?u32 = null,
    creationTime: ?i64 = null,
};

pub const ParticipantInfo = struct {
    sid: ?[]const u8 = null,
    identity: ?[]const u8 = null,
    name: ?[]const u8 = null,
    metadata: ?[]const u8 = null,
};

pub const FileResult = struct {
    filename: ?[]const u8 = null,
    duration: ?i64 = null,
    size: ?i64 = null,
    location: ?[]const u8 = null,
};

pub const EgressInfo = struct {
    egressId: ?[]const u8 = null,
    roomName: ?[]const u8 = null,
    status: ?[]const u8 = null,
    startedAt: ?i64 = null,
    endedAt: ?i64 = null,
    @"error": ?[]const u8 = null,
    fileResults: []const FileResult = &.{},
};

pub const WebhookEvent = struct {
    event: []const u8,
    id: ?[]const u8 = null,
    createdAt: ?i64 = null,
    room: ?RoomInfo = null,
    participant: ?ParticipantInfo = null,
    egressInfo: ?EgressInfo = null,
};

const WebhookClaims = struct {
    iss: []const u8,
    sha256: []const u8,
    exp: i64,
};

/// Verifies a LiveKit webhook `Authorization` JWT + SHA-256 body hash and parses `WebhookEvent`.
/// Caller should pass a request arena allocator (`ctx.arena`) to own parsed strings.
pub fn verifyWebhook(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config.LiveKitConfig,
    auth_header: []const u8,
    raw_body: []const u8,
) !WebhookEvent {
    const now = std.Io.Clock.real.now(io).toSeconds();
    return verifyWebhookAt(allocator, cfg, auth_header, raw_body, now);
}

/// Verifies a LiveKit webhook at an explicit Unix timestamp `now_sec`.
pub fn verifyWebhookAt(
    allocator: std.mem.Allocator,
    cfg: config.LiveKitConfig,
    auth_header: []const u8,
    raw_body: []const u8,
    now_sec: i64,
) !WebhookEvent {
    if (cfg.api_secret.len == 0) return error.InvalidSignature;

    const token = if (std.mem.startsWith(u8, auth_header, "Bearer "))
        auth_header["Bearer ".len..]
    else
        auth_header;

    var it = std.mem.splitScalar(u8, token, '.');
    const header_b64 = it.next() orelse return error.InvalidFormat;
    const payload_b64 = it.next() orelse return error.InvalidFormat;
    const sig_b64 = it.next() orelse return error.InvalidFormat;
    if (it.next() != null) return error.InvalidFormat;

    // Step 1: Verify HS256 header and signature in constant time (zero heap allocations).
    const JwtHeader = struct {
        alg: []const u8,
    };
    const hdr_len = b64url.Decoder.calcSizeForSlice(header_b64) catch return error.InvalidHeader;
    if (hdr_len > 256) return error.InvalidHeader;
    var hdr_buf: [256]u8 = undefined;
    b64url.Decoder.decode(hdr_buf[0..hdr_len], header_b64) catch return error.InvalidHeader;

    var claims_buf: [2048]u8 = undefined;
    var claims_sfa = std.heap.BufferFirstAllocator.init(&claims_buf, allocator);
    var claims_arena = std.heap.ArenaAllocator.init(claims_sfa.allocator());
    defer claims_arena.deinit();
    const scratch = claims_arena.allocator();

    const parsed_hdr = std.json.parseFromSliceLeaky(JwtHeader, scratch, hdr_buf[0..hdr_len], .{
        .ignore_unknown_fields = true,
    }) catch return error.InvalidHeader;
    if (!std.mem.eql(u8, parsed_hdr.alg, "HS256")) return error.InvalidHeader;

    var mac_hmac = HmacSha256.init(cfg.api_secret);
    mac_hmac.update(header_b64);
    mac_hmac.update(".");
    mac_hmac.update(payload_b64);
    var expected_mac: [HmacSha256.mac_length]u8 = undefined;
    mac_hmac.final(&expected_mac);

    const decoded_sig_len = b64url.Decoder.calcSizeForSlice(sig_b64) catch return error.InvalidSignature;
    if (decoded_sig_len != HmacSha256.mac_length) return error.InvalidSignature;
    var actual_mac: [HmacSha256.mac_length]u8 = undefined;
    b64url.Decoder.decode(&actual_mac, sig_b64) catch return error.InvalidSignature;

    if (!std.crypto.timing_safe.eql([HmacSha256.mac_length]u8, expected_mac, actual_mac)) {
        return error.InvalidSignature;
    }

    // Step 2: Decode webhook JWT claims and check iss + exp.
    const payload_len = b64url.Decoder.calcSizeForSlice(payload_b64) catch return error.InvalidClaims;
    var stack_payload: [2048]u8 = undefined;
    const heap_payload = if (payload_len > stack_payload.len) try scratch.alloc(u8, payload_len) else null;
    const payload_bytes = if (heap_payload) |buf| buf else stack_payload[0..payload_len];
    b64url.Decoder.decode(payload_bytes, payload_b64) catch return error.InvalidClaims;

    const claims = std.json.parseFromSliceLeaky(WebhookClaims, scratch, payload_bytes, .{
        .ignore_unknown_fields = true,
    }) catch return error.InvalidClaims;

    if (!std.mem.eql(u8, claims.iss, cfg.api_key)) return error.InvalidIssuer;
    if (claims.exp <= now_sec) return error.Expired;

    // Step 3: Verify base64(SHA-256(raw_body)) in constant time.
    var body_digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(raw_body, &body_digest, .{});

    var expected_b64: [b64std.Encoder.calcSize(Sha256.digest_length)]u8 = undefined;
    _ = b64std.Encoder.encode(&expected_b64, &body_digest);

    if (claims.sha256.len != expected_b64.len) return error.InvalidBodyHash;
    var actual_b64: [expected_b64.len]u8 = undefined;
    @memcpy(&actual_b64, claims.sha256);
    if (!std.crypto.timing_safe.eql([expected_b64.len]u8, expected_b64, actual_b64)) {
        return error.InvalidBodyHash;
    }

    // Step 4: Parse the verified webhook event JSON (allocating into caller's allocator/arena).
    const parsed_event = std.json.parseFromSliceLeaky(WebhookEvent, allocator, raw_body, .{
        .ignore_unknown_fields = true,
    }) catch return error.InvalidClaims;
    return parsed_event;
}

// ============================================================================
// Recording (Egress) Twirp HTTP Client
// ============================================================================

pub const RecordingOptions = struct {
    room_name: []const u8,
    layout: []const u8 = "grid", // "grid", "speaker", or "single-speaker"
    audio_only: bool = false,
    filepath: []const u8, // e.g. "recordings/{room_name}-{time}.mp4"
    s3: ?config.S3Config = null,
};

/// Converts `wss://...` -> `https://...` and `ws://...` -> `http://...` for LiveKit's Twirp API.
pub fn wsToHttpUrl(allocator: std.mem.Allocator, ws_url: []const u8) ![]u8 {
    const trimmed = std.mem.trimEnd(u8, ws_url, "/");
    if (std.mem.startsWith(u8, trimmed, "wss://")) {
        return std.fmt.allocPrint(allocator, "https://{s}", .{trimmed["wss://".len..]});
    }
    if (std.mem.startsWith(u8, trimmed, "ws://")) {
        return std.fmt.allocPrint(allocator, "http://{s}", .{trimmed["ws://".len..]});
    }
    return allocator.dupe(u8, trimmed);
}

/// Starts a LiveKit Room Composite recording (Egress) and returns the raw JSON response (`EgressInfo`).
pub fn startRoomRecording(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config.LiveKitConfig,
    opts: RecordingOptions,
) !EgressInfo {
    const S3Out = struct {
        access_key: []const u8,
        secret: []const u8,
        region: []const u8,
        bucket: []const u8,
        endpoint: []const u8,
        force_path_style: bool = true,
    };
    const FileOut = struct {
        filepath: []const u8,
        s3: ?S3Out = null,
    };
    const ReqBody = struct {
        room_name: []const u8,
        layout: []const u8,
        audio_only: bool,
        file_outputs: []const FileOut,
    };

    const file_outputs = [_]FileOut{.{
        .filepath = opts.filepath,
        .s3 = if (opts.s3) |s| .{
            .access_key = s.access_key,
            .secret = s.secret_key,
            .region = s.region,
            .bucket = s.bucket,
            .endpoint = s.endpoint,
        } else null,
    }};

    const payload = try std.json.Stringify.valueAlloc(allocator, ReqBody{
        .room_name = opts.room_name,
        .layout = opts.layout,
        .audio_only = opts.audio_only,
        .file_outputs = &file_outputs,
    }, .{ .emit_null_optional_fields = false });
    defer allocator.free(payload);

    const resp_body = try twirpPost(allocator, io, cfg, "/twirp/livekit.Egress/StartRoomCompositeEgress", payload);
    return std.json.parseFromSliceLeaky(EgressInfo, allocator, resp_body, .{
        .ignore_unknown_fields = true,
    }) catch return error.LiveKitRequestFailed;
}

/// Stops an active LiveKit recording (Egress) by `egress_id`.
pub fn stopRecording(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config.LiveKitConfig,
    egress_id: []const u8,
) !EgressInfo {
    const payload = try std.json.Stringify.valueAlloc(allocator, .{ .egress_id = egress_id }, .{});
    defer allocator.free(payload);

    const resp_body = try twirpPost(allocator, io, cfg, "/twirp/livekit.Egress/StopEgress", payload);
    return std.json.parseFromSliceLeaky(EgressInfo, allocator, resp_body, .{
        .ignore_unknown_fields = true,
    }) catch return error.LiveKitRequestFailed;
}

fn twirpPost(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config.LiveKitConfig,
    twirp_path: []const u8,
    payload: []const u8,
) ![]u8 {
    const base_http = try wsToHttpUrl(allocator, cfg.url);
    defer allocator.free(base_http);
    const url = try std.fmt.allocPrint(allocator, "{s}{s}", .{ base_http, twirp_path });
    defer allocator.free(url);

    const tok = try createToken(allocator, io, cfg, .{
        .identity = "korent-server",
        .room_join = false,
        .room_record = true,
        .can_publish = false,
        .can_subscribe = false,
        .ttl_seconds = 60,
    });
    defer allocator.free(tok);

    const auth_hdr = try std.fmt.allocPrint(allocator, "Bearer {s}", .{tok});
    defer allocator.free(auth_hdr);

    var client = std.http.Client{ .allocator = allocator, .io = io };
    defer client.deinit();

    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();

    var extra_headers = [_]std.http.Header{
        .{ .name = "authorization", .value = auth_hdr },
    };

    const res = try client.fetch(.{
        .location = .{ .url = url },
        .method = .POST,
        .payload = payload,
        .headers = .{ .content_type = .{ .override = "application/json" } },
        .extra_headers = &extra_headers,
        .response_writer = &aw.writer,
    });

    if (@backingInt(res.status) >= 300) return error.LiveKitRequestFailed;
    return aw.toOwnedSlice();
}

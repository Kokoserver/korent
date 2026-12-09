const std = @import("std");
const korent = @import("korent");

test "Hub join and leave tracks room membership" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var hub = korent.WsHub.init(io, allocator);
    defer hub.deinit();

    var dummy1: korent.WsConn = undefined;
    var dummy2: korent.WsConn = undefined;

    try hub.join("lobby", &dummy1);
    try hub.join("lobby", &dummy2);
    try std.testing.expectEqual(@as(usize, 2), hub.roomCount("lobby"));

    hub.leave("lobby", &dummy1);
    try std.testing.expectEqual(@as(usize, 1), hub.roomCount("lobby"));

    hub.leave("lobby", &dummy2);
    try std.testing.expectEqual(@as(usize, 0), hub.roomCount("lobby"));
}

test "SSE Stream formats multi-line events and sends text/event-stream" {
    const allocator = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();

    var stream = korent.sse.Stream.init(arena_state.allocator());
    try stream.send(.{ .id = "1", .event = "token", .data = "hello\nworld" });

    try std.testing.expectEqualStrings(
        "id: 1\nevent: token\ndata: hello\ndata: world\n\n",
        stream.bytes(),
    );
}

test "livekit.createTokenAt signs valid HS256 token and restricts screen share when disabled" {
    const allocator = std.testing.allocator;
    const cfg = korent.LiveKit(.{
        .url = "wss://demo.livekit.cloud",
        .api_key = "APIkey123",
        .api_secret = "super-secret-livekit-key-32bytes!",
    });

    const tok = try korent.livekit.createTokenAt(allocator, cfg, .{
        .identity = "user-7",
        .name = "Ada",
        .room = "standup",
        .can_screen_share = false,
        .ttl_seconds = 600,
    }, 1_700_000_000);
    defer allocator.free(tok);

    var parts = std.mem.splitScalar(u8, tok, '.');
    _ = parts.next().?;
    const payload_b64 = parts.next().?;
    _ = parts.next().?;
    try std.testing.expect(parts.next() == null);

    const dec_len = try std.base64.url_safe_no_pad.Decoder.calcSizeForSlice(payload_b64);
    const payload = try allocator.alloc(u8, dec_len);
    defer allocator.free(payload);
    try std.base64.url_safe_no_pad.Decoder.decode(payload, payload_b64);

    try std.testing.expect(std.mem.indexOf(u8, payload, "\"iss\":\"APIkey123\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, payload, "\"sub\":\"user-7\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, payload, "\"room\":\"standup\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, payload, "\"canPublishSources\":[\"camera\",\"microphone\"]") != null);

    const http_url = try korent.livekit.wsToHttpUrl(allocator, "wss://demo.livekit.cloud/");
    defer allocator.free(http_url);
    try std.testing.expectEqualStrings("https://demo.livekit.cloud", http_url);
}

test "livekit.verifyWebhookAt validates signature, sha256 body hash, and parses egress_ended" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    const cfg = korent.LiveKit(.{
        .url = "wss://demo.livekit.cloud",
        .api_key = "APIkey123",
        .api_secret = "webhook-secret-key",
    });

    const raw_body =
        \\{"event":"egress_ended","id":"EV_1","createdAt":1700000050,"egressInfo":{"egressId":"EG_99","roomName":"standup","status":"EGRESS_COMPLETE","fileResults":[{"filename":"standup.mp4","size":102400}]}}
    ;

    // Build a valid LiveKit webhook JWT with sha256 = base64(SHA-256(raw_body))
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(raw_body, &digest, .{});
    var digest_b64: [std.base64.standard.Encoder.calcSize(digest.len)]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&digest_b64, &digest);

    const header_json = "{\"alg\":\"HS256\",\"typ\":\"JWT\"}";
    const claims_json = try std.fmt.allocPrint(alloc, "{{\"iss\":\"APIkey123\",\"sha256\":\"{s}\",\"exp\":1700000300}}", .{digest_b64});

    const h_b64 = try alloc.alloc(u8, std.base64.url_safe_no_pad.Encoder.calcSize(header_json.len));
    _ = std.base64.url_safe_no_pad.Encoder.encode(h_b64, header_json);
    const p_b64 = try alloc.alloc(u8, std.base64.url_safe_no_pad.Encoder.calcSize(claims_json.len));
    _ = std.base64.url_safe_no_pad.Encoder.encode(p_b64, claims_json);
    const signing_input = try std.fmt.allocPrint(alloc, "{s}.{s}", .{ h_b64, p_b64 });

    var mac: [std.crypto.auth.hmac.sha2.HmacSha256.mac_length]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&mac, signing_input, cfg.api_secret);
    var s_b64: [std.base64.url_safe_no_pad.Encoder.calcSize(mac.len)]u8 = undefined;
    _ = std.base64.url_safe_no_pad.Encoder.encode(&s_b64, &mac);
    const auth_hdr = try std.fmt.allocPrint(alloc, "{s}.{s}", .{ signing_input, s_b64 });

    const ev = try korent.livekit.verifyWebhookAt(alloc, cfg, auth_hdr, raw_body, 1_700_000_100);
    try std.testing.expectEqualStrings("egress_ended", ev.event);
    try std.testing.expectEqualStrings("EG_99", ev.egressInfo.?.egressId.?);
    try std.testing.expectEqual(@as(usize, 1), ev.egressInfo.?.fileResults.len);
    try std.testing.expectEqualStrings("standup.mp4", ev.egressInfo.?.fileResults[0].filename.?);

    // Tampered body must fail with InvalidBodyHash
    try std.testing.expectError(error.InvalidBodyHash, korent.livekit.verifyWebhookAt(alloc, cfg, auth_hdr, raw_body ++ " ", 1_700_000_100));
    // Expired token must fail with Expired
    try std.testing.expectError(error.Expired, korent.livekit.verifyWebhookAt(alloc, cfg, auth_hdr, raw_body, 1_700_000_999));
}

test "Hub.join deduplicates duplicate conn joins for the same room" {
    const allocator = std.testing.allocator;
    var hub = korent.WsHub.init(std.testing.io, allocator);
    defer hub.deinit();

    var dummy: korent.WsConn = undefined;
    try hub.join("chat", &dummy);
    try hub.join("chat", &dummy);
    try std.testing.expectEqual(@as(usize, 1), hub.roomCount("chat"));

    hub.leave("chat", &dummy);
    try std.testing.expectEqual(@as(usize, 0), hub.roomCount("chat"));
}

# Audio & Video Calls Guide (LiveKit + Korent)

Build 1:1 and group audio/video calls, screen sharing, incoming-call ringing, and cloud/S3 recording (Egress) by pairing Korent with **LiveKit** (LiveKit Cloud or self-hosted Docker).

## 1. Configure LiveKit in `Korent(.{ ... })`

```zig
const app = korent.Korent(.{
    .auth = korent.Auth(.{ .jwt_secret = env.require("JWT_SECRET") catch unreachable }),
    .livekit = korent.LiveKit(.{
        .url = env.get("LIVEKIT_URL", "ws://127.0.0.1:7880"),
        .api_key = env.require("LIVEKIT_API_KEY") catch unreachable,
        .api_secret = env.require("LIVEKIT_API_SECRET") catch unreachable,
    }),
    .routes = &.{
        korent.Post("/api/calls/:room/token", joinCall),
        korent.Post("/api/calls/:room/record/start", startRecording),
        korent.Post("/api/calls/record/:egress_id/stop", stopRecording),
        korent.Post("/api/webhooks/livekit", livekitWebhook),
    },
});
```

## 2. Issue Short-Lived Room Tokens (1:1, Group, Screen Share)

```zig
fn joinCall(ctx: *korent.Context, room: []const u8, user: korent.CurrentUser(User)) !void {
    const token = try ctx.livekitToken(.{
        .identity = user.sub,
        .name = user.data.username.value,
        .room = room,
        .can_publish = true,
        .can_subscribe = true,
        .can_screen_share = true, // set false to restrict to camera + mic
        .ttl_seconds = 600,
    });
    try ctx.ok(.{ .token = token, .url = ctx.livekit.?.url });
}
```

## 3. Ringing / Call Invites via `WsHub`

Connect each logged-in user to a personal WebSocket room (`user:<id>`) using `korent.Ws`. When User A calls User B, broadcast an incoming-call event to `user:<B>` via `ctx.hub.?.broadcast(...)`; when User B accepts, both call `POST /api/calls/:room/token` and join the LiveKit room.

## 4. Recording (Egress) & Webhook Verification

```zig
fn startRecording(ctx: *korent.Context, room: []const u8, _: korent.AuthUser) !void {
    const lk = ctx.livekit orelse return ctx.serverError("LiveKit not configured");
    const info = try korent.livekit.startRoomRecording(ctx.arena, ctx.io, lk, .{
        .room_name = room,
        .layout = "grid",
        .filepath = "recordings/{room_name}-{time}.mp4",
    });
    try ctx.ok(info);
}

fn livekitWebhook(ctx: *korent.Context) !void {
    const ev = ctx.verifyLivekitWebhook() catch return ctx.unauthorized("Invalid LiveKit webhook");
    if (std.mem.eql(u8, ev.event, "egress_ended")) {
        // Persist ev.egressInfo.?.fileResults to your database
    }
    try ctx.ok(.{ .received = ev.event });
}
```

## 5. SvelteKit / Frontend (`livekit-client`)

```ts
import { Room } from 'livekit-client';

const { token, url } = await api.postApiCallsByRoomToken({ room: 'team-standup' });
const room = new Room();
await room.connect(url, token);
await room.localParticipant.enableCameraAndMicrophone();
// Screen share:
await room.localParticipant.setScreenShareEnabled(true);
```

# Audio & Video Calls Guide (LiveKit + Korent)

Build 1:1 and group audio/video calls, screen sharing, incoming-call ringing, and cloud/S3 recording (Egress) by pairing Korent with **LiveKit** (LiveKit Cloud or self-hosted Docker).

## 1. Configure LiveKit in `Korent(.{ ... })`

```zig
var app = korent.Korent(.{
    .auth = korent.Auth(.{ .jwt_secret = try env.require("JWT_SECRET") }),
    .livekit = korent.LiveKit(.{
        .url = env.get("LIVEKIT_URL", "ws://127.0.0.1:7880"),
        .api_key = try env.require("LIVEKIT_API_KEY"),
        .api_secret = try env.require("LIVEKIT_API_SECRET"),
    }),
    .routes = korent.Routes(.{
        korent.Post("/api/calls/:room/token", joinCall).returns(RoomAccess),
        korent.Post("/api/calls/:room/record/start", startRecording),
        korent.Post("/api/calls/record/:egress_id/stop", stopRecording),
        korent.Post("/api/webhooks/livekit", livekitWebhook),
    }),
});
defer app.deinit();
```

## 2. Issue Short-Lived Room Tokens (1:1, Group, Screen Share)

The routes in this guide are application examples. Supply your own room membership and recording authorization checks before issuing tokens or changing recording state.

```zig
const RoomAccess = struct { token: []const u8, url: []const u8 };

fn joinCall(ctx: *korent.Context, room: []const u8, user: korent.CurrentUser(User)) !void {
    if (!try canJoinRoom(ctx, user.sub, room)) return ctx.forbidden("Room access denied");
    const token = try ctx.livekitToken(.{
        .identity = user.sub,
        .name = user.data.username.value,
        .room = room,
        .can_publish = true,
        .can_subscribe = true,
        .can_screen_share = true, // set false to restrict to camera + mic
        .ttl_seconds = 600,
    });
    try ctx.ok(RoomAccess{ .token = token, .url = ctx.livekit.?.url });
}
```

## 3. Ringing / Call Invites via `WsHub`

After authenticating a WebSocket connection, assign it to a personal room based on the authenticated user ID. When a caller invites another user, broadcast an incoming-call event to the recipient's room with `hub.broadcast(recipient_room, message, null)`. Both participants can request their own room token after the recipient accepts.

## 4. Start and stop a recording

Implement `saveRecordingRoom` and `findRecordingRoom` in your application. Store each LiveKit egress ID with its room so the stop handler can check access to the actual recording.

```zig
fn startRecording(ctx: *korent.Context, room: []const u8, user: korent.AuthUser) !void {
    if (!try canRecordRoom(ctx, user.sub, room)) return ctx.forbidden("Recording access denied");
    const lk = ctx.livekit orelse return ctx.serverError("LiveKit not configured");
    const info = try korent.livekit.startRoomRecording(ctx.arena, ctx.io, lk, .{
        .room_name = room,
        .layout = "grid",
        .filepath = "recordings/{room_name}-{time}.mp4",
    });
    if (info.egressId) |id| try saveRecordingRoom(ctx, id, room);
    try ctx.ok(info);
}

fn stopRecording(ctx: *korent.Context, egress_id: []const u8, user: korent.AuthUser) !void {
    const room = (try findRecordingRoom(ctx, egress_id)) orelse
        return ctx.notFound("Recording not found");
    if (!try canRecordRoom(ctx, user.sub, room)) return ctx.forbidden("Recording access denied");
    const lk = ctx.livekit orelse return ctx.serverError("LiveKit not configured");
    const info = try korent.livekit.stopRecording(ctx.arena, ctx.io, lk, egress_id);
    try ctx.ok(info);
}

fn livekitWebhook(ctx: *korent.Context) !void {
    const ev = ctx.verifyLivekitWebhook() catch return ctx.unauthorized("Invalid LiveKit webhook");
    // Process recording metadata from ev.egressInfo when present.
    try ctx.ok(.{ .received = ev.event });
}
```

## 5. SvelteKit / Frontend (`livekit-client`)

Run `zig build run -- gen:ts frontend/src/lib/api.ts` from your backend project after mounting the routes. The example below calls the API from the browser on the same origin. See [frontend integration](frontend-guide.md) for development proxies and cookies.

```ts
import { Room } from 'livekit-client';
import { createApiClient } from '$lib/api';

const api = createApiClient({ baseUrl: window.location.origin });
const { token, url } = await api.postApiCallsByRoomToken({ room: 'team-standup' });
const room = new Room();
await room.connect(url, token);
await room.localParticipant.enableCameraAndMicrophone();
// Screen share:
await room.localParticipant.setScreenShareEnabled(true);

// Call this when the user leaves or the component is destroyed.
await room.disconnect();
```

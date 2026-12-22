# Realtime: WebSockets, SSE & LiveKit (`src/realtime/`)

## WebSockets & Room Hub (`korent.Ws`, `korent.WsHub`)

```zig
korent.Ws("/ws/chat", onChatMessage)
```

When available, `ctx.hub` provides a `*korent.WsHub`. Use `try hub.join(room, conn)` and `hub.leave(room, conn)` to manage membership. Call `hub.broadcast(room, msg, null)` to send to everyone, or pass the sender's connection as the third argument to exclude it.

## Server-Sent Events (`korent.sse`)

Build an SSE response with one or more event frames.

```zig
var stream = ctx.sseStream();
try stream.send(.{ .event = "notification", .data = "hello" });
ctx.sendSse(&stream);
```

This helper buffers event frames in the request arena and sends them as a `text/event-stream` response.

## LiveKit WebRTC Calls (`korent.livekit`)

Configure `.livekit = korent.LiveKit(.{ .url = ..., .api_key = ..., .api_secret = ... })` to mint room access tokens (`ctx.livekitToken`), verify webhooks (`ctx.verifyLivekitWebhook`), and manage room recordings. See the full [Calls Guide](./calls-guide.md).

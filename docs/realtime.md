# Realtime: WebSockets, SSE & LiveKit (`src/realtime/`)

## WebSockets & Room Hub (`korent.Ws`, `korent.WsHub`)

```zig
korent.Ws("/ws/chat", onChatMessage)
```

Use `ctx.hub` (`*korent.WsHub`) to join/leave named rooms (`hub.join(room, conn)`, `hub.leave(room, conn)`) and broadcast payloads (`hub.broadcast(room, msg)`).

## Server-Sent Events (`korent.sse`)

Stream real-time unidirectional updates over standard HTTP:

```zig
var stream = try korent.sse.Stream.init(ctx.res);
try stream.sendEvent("notification", "{\"msg\":\"hello\"}");
try stream.sendComment("keepalive");
```

## LiveKit WebRTC Calls (`korent.livekit`)

Configure `.livekit = korent.LiveKit(.{ .url = ..., .api_key = ..., .api_secret = ... })` to mint room access tokens (`ctx.livekitToken`), verify webhooks (`ctx.verifyLivekitWebhook`), and manage room recordings. See the full [Calls Guide](./calls-guide.md).

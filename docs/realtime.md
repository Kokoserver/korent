# Realtime: WebSockets, SSE & LiveKit (`src/realtime/`)

## WebSockets & Room Hub (`korent.Ws`, `korent.WsHub`)

```zig
korent.Ws("/ws/chat", onChatMessage)
```

When available, `ctx.hub` provides a `*korent.WsHub`. Use `try hub.join(room, conn)` and `hub.leave(room, conn)` to manage membership. Call `hub.broadcast(room, msg, null)` to send to everyone, or pass the sender's connection as the third argument to exclude it.

Guard the handshake before allowing a connection to join a private room. Check membership in your application using the authenticated user and the requested room. When you manage subscriptions yourself, call `hub.leave` when the connection closes. The built in `korent.Ws` handler removes its automatic room membership on close.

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

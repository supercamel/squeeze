# WebSockets

Register a literal path on an HTTP/1.1 listener. Squeeze supports text, binary, fragmented messages, ping, pong and the closing handshake. WebSocket compression and extended CONNECT over HTTP/2 or HTTP/3 are unavailable.

## Run an echo service

[examples/02-http/websocket.nut](../../examples/02-http/websocket.nut)

Run `./tools/squeeze run examples/02-http/websocket.nut`. Open [the service root](http://127.0.0.1:8080/) and run the following code in that tab's developer console.

~~~javascript
const ws = new WebSocket("ws://127.0.0.1:8080/echo")
ws.onmessage = event => console.log(event.data)
ws.onopen = () => ws.send("hello")
~~~

Expect `Ready` and `hello`. Call `ws.close()` to finish. Use `wss://` with a TLS listener.

## Registration

Both `app.websocket(path, options, handler)` and `app.websocket(path, handler, options)` work. A group accepts the options-first form. The handler receives `(ws, req)`. The request describes the original HTTP upgrade. Returning from the handler ends the session.

| Option | Behavior |
|---|---|
| `public` or `authenticated` | Declare access as for HTTP routes. Protected sessions can also require `permissions` and `authorize` |
| `requireTLS` | When true, reject plaintext upgrades |
| `protocols` | Ordered list of subprotocol tokens. The first server preference offered by the client wins. A configured list requires a match |
| `requireOrigin` | True by default and mandatory in strict mode |
| `origins` | Development-only list of allowed origin strings. Omitting it requires a same-origin request |

CORS grants do not control upgrades. An HTTP hook can reject the request before switching protocols. A valid Origin does not establish identity.

## Message API

- `await ws.receive()` returns `{data=..., binary=...}` for a complete message or `null` when closed. Only one receive can be pending. Transport failures may throw.
- `await ws.send(data, binary=false)` sends a Squirrel byte string. Text must be valid UTF-8. Serialize sends and await each one.
- `await ws.close(code=1000, reason="")` sends a close frame. The UTF-8 reason must fit in 123 bytes. Repeated calls after closing return without another frame.

## Session budgets

The defaults allow 32 sessions per server and 8 per peer. Messages can contain at most 65,536 bytes and 128 data frames. The receive deadline uses `idleMs`. Connection slots remain occupied after the HTTP handler slot is released.

Authentication is checked again before sending application data and before delivering a completed message to the handler. A failed recheck or a rate denial closes with code 1008. Authorize individual application operations separately. See [rate limits](../reference/rates.md).

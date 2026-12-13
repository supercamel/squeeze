# Troubleshooting

Start with the smallest failing stage. For example, a server that never prints a listening address needs startup checks before any HTTP request can help.

## Startup

| Symptom | Check |
|---|---|
| SQGI cannot load a module | Run `sqgi --version` and `sqgi src/cli.nut --help` from the checkout. Squirrel imports need the `.nut` suffix. Check path and filename case |
| Windows cannot find `squeeze.cmd` | For the prebuilt library run `sqgi.exe .\site.nut` as in [Windows with Ooblerg](../start/windows.md). The examples in this checkout use `.\tools\squeeze.cmd` |
| Missing GI namespace | Check the matching library and typelib are installed for this architecture. On Linux try `./tools/run-sqgi` from the [local build](../start/install.md#native-builds) |
| Address already in use | Choose another port, or pass `--port 0` and read the bound address. HTTP/3 needs UDP as well as TCP |
| Managed server refuses to bind | `S.Server` needs a pinned worker. Use `S.loopback()` for a local program or follow the [production guide](../../PRODUCTION.md) |
| A worker never becomes ready | Check platform containment, deployment pins, file permissions, fixed upstream availability and the registration function. Watch [restart counters](monitoring.md#readiness) |
| Worker budget rejected | Check total memory, minimum per-worker resources and integer division in [pool sizing](workers.md#size-a-pool) |
| GTK window stops responding | Let GTK own the event loop. Call `listen` once and keep handlers asynchronous. See [GTK4](../guides/gtk.md) |

## HTTP responses

Use `curl -i` against the listener to see the status and headers together. These are common causes. An application may also return its own status.

| Status | First checks |
|---|---|
| 400 | Request syntax, UTF-8, [JSON field names, types and bounds](../reference/json.md) |
| 403 | Check the exact `Origin`, TLS requirement, provider result, permissions and [authorization callback](../guides/access.md) |
| 404 or 405 | Check [method and path matching](../reference/routes.md#matching), including trailing slash and group prefix |
| 408 | Read deadline expired. HTTP/1 logs a timeout event and closes the connection without a response |
| 413 | Check route `bodyBytes`, server body limits and upload burst capacity |
| 415 | Send `Content-Type: application/json` for a route with a JSON contract |
| 416 | Requested byte range outside the [download](../guides/files.md#download-an-attachment) |
| 421 | Check the authority against the [host allowlist](../reference/servers.md#host-policy). Include a nonstandard port |
| 429 | Review `Retry-After` when present and inspect [per-address and route buckets](../reference/rates.md) |
| 431 | Request header limits exceeded |
| 500 | Check handler exceptions, projected output and response size. Avoid returning exception details to a client |
| 503 | Check work slots, output and request budgets, peer table capacity and multiplexed handler deadlines |

If the browser fails while curl works, inspect the preflight, cookies and [browser policy](../reference/browser.md). The host policy and the browser's origin check apply independently. For an upgrade, confirm the client uses HTTP/1.1 and offers a permitted [WebSocket subprotocol](../guides/websockets.md).

## TLS and protocol selection

1. Verify the certificate covers the hostname or IP in the URL. For a development certificate pass the correct file to `curl --cacert`.
2. Check `curl --version` for the desired protocol. Try HTTP/1.1 over TLS before opting into HTTP/2 or HTTP/3.
3. Check the first response line for the negotiated HTTP version. HTTP/2 needs ALPN. HTTP/3 needs a reachable UDP socket on the advertised port.
4. Repeat the [negotiation tests](tls.md#hybrid-key-exchange) after changing the TLS backend, launcher or runtime environment.

A connection closed before HTTP parsing, or a stream reset after its headers were sent, may have no new HTTP status to inspect. Correlate [events and resource counters](monitoring.md) with the client's observation.

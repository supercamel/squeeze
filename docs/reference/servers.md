# Servers and listeners

Import the Squirrel module beside your script. Configure all routes and policies before opening a listener.

~~~squirrel
local S = import("squeeze.nut")
local app = S.loopback({connections=32}, {connectionsPerIp=8})
app.get("/", {public=true}, @(req) "ready\n")
app.run(8080)
~~~

## Constructors

The server constructors accept up to three positional tables, `limits`, `rates` and `security`. Each defaults to an empty table. Strict listeners require the default browser policy.

| Expression | Behavior |
|---|---|
| `S.loopback(limits={}, rates={})` | Strict standalone server with the loopback host policy selected |
| `S.StandaloneServer(...)` | Strict route and response checks. The caller chooses hosts and owns process isolation |
| `S.Server(...)` | Strict managed server. A direct bind fails without a pinned managed worker |
| `S.DevelopmentServer(...)` | Adds raw responses, custom streams and browser policy overrides. Default browser protections still apply |
| `S.Applications()` | Supervisor for one or more apps. Use [workers and applications](../deploy/workers.md) for its separate API |

`S.limits(overrides)` returns a validated copy of the server settings. See [operating limits](../../LIMITS.md) for every field and [rate limits](rates.md) for the second constructor argument.

## Host policy

`app.allow_loopback()` restricts binding to loopback. It accepts the bound numeric address and, for a loopback listener, `localhost`. It handles ports allocated at bind time.

`app.allow_hosts(names)` takes a nonempty array of authorities. Include the port unless using HTTP on 80 or HTTPS on 443. Bracket IPv6 literals. Host matching is case-insensitive. Call this before a wildcard bind. An unexpected authority returns 421.

~~~squirrel
local app = S.StandaloneServer().allow_hosts(["localhost:8080", "127.0.0.1:8080"])
app.get("/", {public=true}, @(req) "ready")
app.listen(8080, "127.0.0.1")
app.run()
~~~

The bind address selects a network interface. The host policy controls accepted HTTP authorities. Choosing a hostname does not select the interface. Plain HTTP outside loopback requires the development profile and `allowPublicHttp=true`.

## Listener lifecycle

| Method | Behavior |
|---|---|
| `app.listen(port, host="127.0.0.1")` | Bind TCP to a numeric IP. Return the actual port, including when requesting 0 |
| `app.listen_https(port, options, host="127.0.0.1")` | Configure [TLS and protocol negotiation](../deploy/tls.md). Return the bound port |
| `app.run(port)` | Bind a local HTTP listener and run the main loop. Rejects an already listening server |
| `app.run()` | Run the loop for listeners you already started. Omit it when [GTK owns the loop](../guides/gtk.md) |
| `app.stop()` | Stop accepting, close idle work and begin [shutdown](../deploy/monitoring.md#shutdown). Repeated calls are safe |
| `app.production()` | Reinstate strict checks and the managed-worker requirement before binding. Does not create a supervisor |

An app can own several listeners. Their routes and per-server budgets are shared. Strict configuration closes on the first bind. Create a new instance to restart a stopped server.

## Related APIs

- [Route registration](routes.md) covers `get`, `post`, `route`, `group` and `use`.
- [Access control](../guides/access.md) explains `authenticate`. [Browser policy](browser.md) covers `security`.
- [Files](../guides/files.md) covers `open_file` and `open_download`. [WebSockets](../guides/websockets.md) covers `websocket`.
- [Monitoring](../deploy/monitoring.md) describes event queues, counters and diagnostics.

# API index

`S` is the module returned by `import("squeeze.nut")`. `app` is a server, `req` and `res` belong to one exchange, and `ws` is an upgraded connection. [Registration modules](cli.md#run-a-module) receive `app` from the launcher.

## Build and run a server

Call the server methods below on `app`. Functions with an `S.` prefix belong to the module.

| API | Purpose |
|---|---|
| [`S.loopback`, `S.StandaloneServer`, `S.Server`, `S.DevelopmentServer`](servers.md#constructors) | Choose the process model and HTTP policy |
| [`S.ReverseProxy`, `proxy_host`](../deploy/proxy.md) | Route HTTPS requests by hostname to local HTTP services |
| [`S.limits`](../../LIMITS.md) | Merge and validate operating limits |
| [`allow_hosts`, `allow_loopback`](servers.md#host-policy) | Declare accepted authorities |
| [`security`](browser.md#defaults) | Set browser response and origin policy |
| [`authenticate`](../guides/access.md#provider-and-authorizer-contracts) | Install an identity provider |
| [`get`, `post`, `route`](routes.md#matching) | Match a method and path |
| [`group`](routes.md#groups) | Share a prefix and policy |
| [`rate_limit`](rates.md) | Limit requests for a route |
| [`use`](routes.md#hooks-and-ordering) | Add a hook before handlers |
| [`websocket`](../guides/websockets.md#registration) | Register an upgrade endpoint |
| [`open_file`](../guides/files.md#serve-a-text-file), [`open_download`](../guides/files.md#download-an-attachment), [`S.asset`](../guides/files.md#cache-a-fixed-asset) | Serve known content |
| [`listen`](servers.md#listener-lifecycle), [`listen_https`](../deploy/tls.md#listener-options) | Bind a listener |
| [`run`](servers.md#listener-lifecycle), [`stop`](../deploy/monitoring.md#shutdown) | Enter the event loop or begin shutdown |

## Handle a request

| API | Purpose |
|---|---|
| [`req.params`, `req.headers`, `req.json()` and other request fields](messages.md#request-fields) | Read a captured path, identity, metadata or body |
| [`S.jsonLimits`, `S.parseJson`, `S.schema`, `S.pickFields`](json.md#standalone-helpers) | Parse, validate and project data |
| [`res.status`, `res.header`](messages.md#response-methods) | Choose a status and add headers |
| [`res.text`, `res.json`, `res.bytes`](messages.md#response-methods) | Set a buffered body |
| [`res.cookie`, `res.clear_cookie`](browser.md#cookies) | Set or expire a cookie |
| [`res.stream`](../guides/files.md#stream-a-response) | Write a response incrementally |
| [`S.fail`](messages.md#framing-and-errors) | Raise an HTTP error |
| [`ws.receive`, `ws.send`, `ws.close`](../guides/websockets.md#message-api) | Exchange WebSocket messages |

## Supervise and observe

| API | Purpose |
|---|---|
| [`S.Applications`, `apps.add`, `apps.run`](../deploy/workers.md#application-options) | Host managed modules |
| [`S.applicationDigest`, `take_secret`, `upstream`](../deploy/workers.md#application-options) | Prepare release pins and access startup resources |
| [`S.partition`](../deploy/workers.md#size-a-pool) | Compute per-worker shares |
| [`S.Supervisor`, `S.isWorker`, `S.worker`](../deploy/workers.md#low-level-supervision) | Run a custom parent and worker script |
| [`apps.ready`, `apps.status`](../deploy/monitoring.md#readiness), [`apps.stop`](../deploy/monitoring.md#shutdown) | Observe or drain application pools |
| [`rate_stats`, `work_stats`, `buffer_stats`](../deploy/monitoring.md#server-snapshots) | Check admission and resource usage |
| [`security_stats`, `security_events`](../deploy/monitoring.md#consume-security-events) | Read event totals and drain pending events |

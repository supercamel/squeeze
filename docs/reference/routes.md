# Routes and hooks

Register routes before binding. The methods return the server or group, so calls can be chained.

~~~squirrel
app.get("/health", {public=true}, @(req) "ready")
app.post("/echo", {public=true, input={x="string"}, output={x="string"}},
         @(req) req.json())
app.route("DELETE", "/draft/:id", {authenticated=true, bodyBytes=0},
          function(req, res) {res.status(204)})
~~~

The DELETE example demonstrates response framing only. A protected route also requires an [authentication provider](../guides/access.md).

## Matching

- `app.get(path, options, handler)` and `app.post(path, options, handler)` are shortcuts for `app.route(method, path, options, handler)`. Use uppercase standard methods. Access must be declared in strict mode.
- The first matching registration for the requested method wins. An earlier `/items/:id` can match `/items/latest` before a later literal. Register the literal first when it should win.
- A parameter captures one nonempty path segment. The query is excluded and percent encoding is preserved. `/items` and `/items/` are distinct.
- HEAD uses an explicit HEAD handler if available, otherwise the first matching GET. The server suppresses the body and skips stream producers.
- `app.get_fallback(options, handler)` handles GET and HEAD only when no path matches. An explicit POST-only path still rejects GET. The fallback uses normal route admission and access checks.
- With a matching path but no method, automatic OPTIONS returns 204 with `Allow`. Other unsupported methods return 405. A missing path returns 404. Explicit OPTIONS handlers take priority.

## Handler signatures

| Form | Contract |
|---|---|
| `@(req) "ok"` | A single ordinary Squirrel parameter selects return-value handling. Return a string for plain text |
| `@(req) {id=req.params.id}` | Declare an `output` schema for JSON. The result is projected before encoding |
| `function(req, res) { ... }` | Set [the response](messages.md#response-methods) directly. Return values are ignored |
| `async function(req, res) { ... }` | Await I/O and send the response when ready. Check `req.cancelled` after waits |

SQGI exposes async closures as native functions without parameter metadata. For a task-returning operation, use a normal one-parameter wrapper such as `@(req) lookup(req.params.id)`, or use the explicit async form with two arguments.

## Policy fields

| Option | Meaning |
|---|---|
| `public=true` or `authenticated=true` | Choose one. Strict routes can inherit it from a group |
| `permissions`, `authorize` | Required permission names and a synchronous predicate for authenticated routes |
| `requireTLS` | Reject plaintext requests with 403 when true |
| `bodyBytes` | Maximum input bytes. Zero rejects nonempty or chunked bodies. Cannot exceed the server limit |
| `handlerMs` | Positive handler deadline in milliseconds. Can only tighten the server value |
| `contentTypes` | Nonempty array of exact media types without wildcards. A matching type allows a UTF-8 charset. Encoded content or unsupported parameters return 415 |
| `json` | Parse JSON once with [parser bounds](json.md#parser-bounds). Defaults the content type to application/json |
| `input` | Validate the parsed request against a schema before hooks. Implies JSON |
| `validate` | Additional synchronous predicate on the validated input. Requires `input`. Return exactly `true` or the request receives 400 |
| `output` | Project the response through a JSON schema. A route cannot also declare a download |
| `downloadBytes` | Maximum attachment bytes, up to 1 GiB. Requires GET and zero body allowance |

In strict mode, GET and HEAD default to zero body bytes unless you provide a JSON input policy or explicit limit. Every route allowing a body must declare `input`. For a bodyless POST, PATCH or DELETE explicitly set `bodyBytes=0`. Registration compiles the policy. Changing the original table later does not reconfigure the route.

## Groups

~~~squirrel
local api = app.group("/api", {public=true, handlerMs=1500})
local notes = api.group("/notes", {handlerMs=500})
notes.get("", @(req) "All notes")
notes.get("/:id", @(req) req.params.id)
~~~

Prefixes start with a slash and have no trailing slash. An empty child path means the prefix itself. A group supports `get`, `post`, `route`, `group` and `websocket`. It creates ordinary registrations, with no effect on routes added outside the group.

Groups accept access declarations, required permissions, an authorizer, TLS, body and time limits. A child can require authentication on a public group, add permissions, require TLS or lower a limit. It cannot make an authenticated group public, replace an inherited authorizer or raise a limit. Keep body and time limits out of groups containing WebSocket registrations.

## Hooks and ordering

`app.use(fn)` registers a synchronous or asynchronous hook. Return `false` to stop dispatch and send the current response. A hook can reject an upgrade before it switches protocols.

~~~squirrel
app.use(function(req, res) {
    res.header("X-Request-ID", req.requestId)
    return true
})
~~~

Admission selects a route and performs access checks before hooks. The body is available and any input schema has run. Changing `req.path` or `req.method` cannot switch handlers. Captures are assigned to `req.params` when the route handler runs. Use the authorizer's `view.params` for resource checks. Automatic CORS preflight follows a separate path.

## Proxy a single route or stream a local file

For a whole virtual host use `server.proxy` in the [service configuration](../deploy/service.md). A Squirrel application with a mix of local routes, downloads and backend calls can use the flexible response API.

~~~squirrel
local app = S.DevelopmentServer({responseBytes=1048576}).allow_loopback()
local catalog = S.proxyRoute("http://localhost:8081", {
    headers=["User-Agent"],
    timeoutMs=5000
})
app.get("/catalog", {public=true, bodyBytes=0}, catalog)
app.get("/guide", {public=true, bodyBytes=0}, function(req, res) {
    return S.sendFile(req, res, "/srv/public", "/guide.pdf", "application/pdf")
})
app.run(8080)
~~~

`S.proxyRoute` connects to a fixed loopback HTTP origin through GIO. It sends the original method, target, Host and body, sets the forwarding scheme and peer address, and forwards only the additional request headers you list. Include `Content-Type` for typed request bodies. Use `target=@(req) "/new-path"` to replace the entire request target, including the query. Set `timeoutMs` below the route deadline. The default is 90% of the server’s handler time limit.

The handler returns the upstream status, content type and bounded body. It discards cookies and other upstream response headers and never follows redirects. A synchronous `onResponse(req, res, reply)` hook can inspect `reply.status`, `reply.mime` and `reply.accel` (the optional X-Accel-Redirect value). Return true after providing a response to skip the upstream body. Always check any internal redirect against the exact expected resource before serving a file.

`S.sendFile` streams GET and HEAD responses with ETag, Last-Modified and single byte ranges. Use a trusted, read-only tree with an absolute document root and a slash-prefixed path. Each of up to 24 components must pass `S.publicName(name)`, which accepts ASCII letters, digits and `-_.+~`, excludes leading dots and limits names to 255 bytes. Symlinks below the root are rejected. Only trusted publishers should be able to modify this tree.

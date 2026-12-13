# Production profile and access policies

Use this profile for services that can run with preopened resources, including JSON APIs and binary downloads. Use a managed TCP worker pool. Linux requires an unprivileged account and SqGuard. Windows requires SqWin and an [AppContainer deployment](#windows-production). Restricted upstream connections are Linux-only.

## Run the example

On Linux, from the project root with the [worker prerequisites](REFERENCE.md#worker-supervision) installed, run

```sh
make guard
./tools/run-sqgi examples/04-workers/production.nut
```

In another terminal, try the public routes.

```sh
curl http://127.0.0.1:8082/health
curl --range 0-2 http://127.0.0.1:8082/bulletin
curl -H 'Origin: http://127.0.0.1:8082' -H 'Content-Type: application/json' \
     --data '{"a":30,"b":12}' http://127.0.0.1:8082/sum
```

The range request returns `The`. The sum request returns `{"sum":42}`. An extra input field yields 400. The [supervisor](examples/04-workers/production.nut) pins the exact bytes of the [application module](examples/04-workers/apps/strict.nut). After reviewing a change to that module, update the configured digest using `sha256sum examples/04-workers/apps/strict.nut`. Line ending changes affect the digest.

## What startup enforces

Production is the default for `S.Applications().add(name,spec)` and `S.Server()`. Omit the production flag. The supervisor requires a trusted `sha256` and partitions aggregate budgets. The worker verifies the script, loads trusted resources, checks platform containment, registers routes and checks configuration before accepting requests or reporting readiness. Direct calls to `S.Server().listen(...)` cannot supply this process boundary and fail before binding.

- Use `app.allow_hosts([...])` with explicit authorities, including ports where appropriate. For a loopback-only listener, `app.allow_loopback()` accepts the bound address and localhost at its actual port, including an ephemeral port. Off loopback, configure HTTPS. Use the default browser policy. Strict cookies require Secure, HttpOnly and SameSite Lax or Strict.
- Declare each HTTP and WebSocket route as public or authenticated. Supply a provider when any route requires authentication. WebSockets require same-origin checks.
- Strict GET and HEAD routes default to `bodyBytes=0` when no JSON input or body limit is specified. For other methods declare `bodyBytes=0` or an input schema. A nonempty JSON response requires a declared output schema. Routes without an output contract can return plain text or an empty body. Declare `downloadBytes` for binary downloads. Contract mismatches detected before writing headers return a generic 500.
- Finish configuring routes, hooks, authentication, hosts and browser policy before serving. A failed registration leaves the worker unready. Check `apps.status(name)` for readiness, restarts and paused slots.

## Bounded downloads

The [demo supervisor](examples/04-workers/production.nut) supplies this entry in the application specification. Each worker opens the file once before lockdown.

```squirrel
files={bulletin={path=dir+"/apps/bulletin.txt",maxBytes=4096,stream=true}}
```

Register the resulting handler in the [application module](examples/04-workers/apps/strict.nut).

```squirrel
app.get("/bulletin",{public=true,bodyBytes=0,downloadBytes=4096},files.bulletin)
```

Use trusted, immutable regular files. Keep the containing directories under publisher control. The worker records the size at startup and keeps a single descriptor per file. Replace files atomically and recycle workers for updates. Modifying an open file in place can mix representations or interrupt an active transfer. The file handler seeks and reads one chunk at a time, releasing the shared descriptor for other readers before waiting for the client. No request parameter selects a filesystem path.

- `maxBytes` bounds the startup file size. `downloadBytes` bounds the selected response length. Both take integer values from 1 through 1 GiB. Set them to the same value for ordinary file routes.
- Declare GET with `bodyBytes=0` and either public or authenticated access. The route cannot also declare a JSON output schema. The server sets `Content-Disposition: attachment` and requires `application/octet-stream`. The default cache policy remains `no-store`.
- HEAD returns the full length without starting the producer. GET supports a single byte range. Unsatisfiable offsets return 416. Multiple ranges and If-Range fall back to a full response because this handler supplies no validator.
- For generated data, use `res.bytes(data)` for small responses or `res.stream(producer,"application/octet-stream",length)` for a known length. Await each `write(chunk)`. Stop on cancellation or any write error. Stream producers must supply exactly the declared number of bytes. Once output starts, a failed transfer closes HTTP/1 or resets the affected HTTP/2 or HTTP/3 stream.
- `responseBytes` limits each individual write and any fully buffered body. The preopened handler writes at most 32 KiB per chunk and respects smaller configured buffer limits. Producer slots, output budgets, rate limits and the write deadline still apply. Size `writeMs` for the whole transfer.

Rebuild the SqMux library and typelib together for incremental HTTP/2 and HTTP/3 downloads. The managed profile supports HTTP/1 and HTTP/2. Direct HTTP/3 requires a standalone listener. In development mode, generic streams also use incremental output. They may omit the length. HTTP/2 and HTTP/3 limit generic producers to `chunks` nonempty writes.

## Windows production

Run the supervisor inside a deployment-owned [AppContainer](https://learn.microsoft.com/en-us/windows/win32/secauthz/appcontainer-isolation). Grant read and execute access only to the trusted runtime, libraries and code. Grant read access to the files and credentials the application needs. Choose network capabilities for its intended listener. Use separate container identities for applications with different trust requirements.

Squeeze checks [TokenIsAppContainer](https://learn.microsoft.com/en-us/windows/win32/api/winnt/ne-winnt-token_information_class) before binding and independently in each worker before loading application files. The worker also enters a [Job Object](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects) with memory, CPU time and process limits. A normal desktop launch is refused. There is no automatic switch to portable mode.

The check verifies membership. It cannot tell whether the deployment granted more filesystem access or network capabilities than intended. The Linux filter separately prohibits new file opens after startup. Windows retains the access granted to its container. The [Windows CI fixture](tests/windows-container.cpp) provisions a temporary profile for a readiness test, with read and execute access to a private copy of the runtime and example. Production deployments must supply their own profile.

## Explicit alternatives

| Entry point | HTTP policy | Worker controls |
|---|---|---|
| `S.Applications()` with default application settings | Strict | Required pin, platform containment and aggregate budget defaults |
| `S.Applications()` with `production=false` on that application | Strict | Portable managed workers. Pins and aggregate budgets are optional. Linux still requires the preloaded filter |
| `S.StandaloneServer()` | Strict | Direct listeners or a manually configured `S.Supervisor`. No automatic pin or sandbox |
| `S.DevelopmentServer()` | Flexible | Intended for local development and protocol tests, including raw bodies, assets and streaming |

Managed pools support TCP, including HTTPS, HTTP/2 and HTTP/1 WebSocket upgrades. Use a standalone server for direct HTTP/3. Calling `app.production()` on an alternative server restores the managed requirement. It cannot create a supervisor or install a filter by itself.

## Authorization

The application owns identity verification. Supply a synchronous, bounded function that returns a verified identity or null. The example below assumes the application has implemented `verifiedIdentity` and `loadProfile`.

```squirrel
app.authenticate(function(view) {
    return verifiedIdentity(view.headers)
})
app.get("/users/:id",{
    authenticated=true,
    permissions=["profile.read"],
    authorize=@(view,identity) view.params.id==identity.id,
    bodyBytes=0,
    output={type="object",fields={
        id="string",
        displayName="string",
        department={type="string",permission="department.read"}
    }}
},function(req,res) {
    res.json(loadProfile(req.principal.id))
})
```

The provider receives a fresh snapshot of `method`, `path`, `params`, `peerIp`, `secure` and `headers`. Validate identity from trusted application state. Never treat client-supplied identifiers or permissions as proof. The return value requires an `id` string of 1–256 bytes. Optional `permissions` is an array of up to 256 distinct, case-sensitive HTTP tokens of at most 128 bytes each. A route requires every declared permission. The optional resource authorizer must return exactly true. A rejection, exception or invalid identity yields 403. Use `public=true` for deliberately open endpoints.

Authorization runs before HTTP/1 body reads or a 100 Continue. Multiplexed transports may have already buffered data in the native codec. Squeeze checks access before transferring the body into Squirrel. It checks again after a nonempty upload and after hooks before invoking a protected handler. The handler receives `req.principal.id` and a permission lookup table. Response projection uses a separate snapshot. Protected routes disable shared response caching through the browser policy.

Providers and authorizers can run repeatedly. Keep them free of side effects and blocking I/O. Make resource ownership checks at the data store when committing changes, especially across asynchronous work. See the [OWASP authorization guidance](https://cheatsheetseries.owasp.org/cheatsheets/Authorization_Cheat_Sheet.html).

WebSocket policies accept the same access options in `app.websocket(path,options,handler)` or `app.websocket(path,handler,options)`. Set `requireTLS=true` to require a secure upgrade. Squeeze rechecks access before upgrade, before sending application data and before delivering each complete incoming message. A changed identity or lost grant closes the connection with 1008. Idle connections are checked at their next message boundary. Provider state must reflect revocation across workers. The application still authorizes message-specific operations. See [OWASP WebSocket guidance](https://cheatsheetseries.owasp.org/cheatsheets/WebSocket_Security_Cheat_Sheet.html).

## JSON contracts

Use a type string or a table with `type`. Supported types are `object`, `array`, `string`, `integer`, `number`, `bool` and `null`. Use `fields` for objects and `items` for arrays. Fields are required by default. A field can declare `optional=true`. Output fields may require one `permission`.

- `min` and `max` are inclusive numeric bounds, UTF-8 byte counts for strings or element counts for arrays. Schema limits include 32 nested levels, 1,024 declaration nodes, 256 fields per object, 4,096 items per array and 65,536 bytes per string. A traversal visits up to 16,384 nodes. Existing JSON parser and HTTP budgets also apply.
- `input` enables JSON decoding. Unknown input fields, missing required fields and type mismatches fail with 400 before hooks. Add a synchronous predicate such as `validate=@(v) v.start<=v.finish` for cross-field constraints. Keep predicates read-only.
- `output` constructs a new object tree containing only approved fields. Extra values are omitted before encoding. Use `res.json(value)`. An untyped body or stream cannot replace that projected response.
- For a flat object outside the strict profile, `res.json(value,{fields=["id","displayName"]})` selects scalar fields. Use a schema for nested objects. Fields marked as public, plain text, headers and WebSocket content still require application review.

## Worker resources and recovery

| Application option | Behavior |
|---|---|
| `sha256` | Expected lowercase SHA-256 of the application module |
| `dependencies` | Up to 32 trusted file paths mapped to expected lowercase SHA-256 values |
| `secrets` | Up to 16 names mapped to local file paths. Each file contains 1–4,096 bytes |
| `upstreams` | Up to four names mapped to fixed loopback addresses and TCP ports on Linux |
| `budget` | Aggregate ceilings divided into fixed worker shares |
| `pool.quarantineAfter` | Pause a slot after this many consecutive failures, default 5 |
| `pool.quarantineMs` | Minimum pause in milliseconds, default 60,000, minimum 1,000 |

**Integrity and privileges.** The supervisor and each new worker check pinned files up to 256 MiB each. Keep expected hashes in a trusted deployment configuration. Keep directories, files and loader search paths under administrator control. A digest check and subsequent import are separate operations. Pins cover listed files only. They do not authenticate the runtime, already loaded code, transitive imports or which library a dynamic loader selects. The module's top-level code runs before lockdown and must be trusted.

**Secrets.** With `secrets={apiKey="/run/service/key"}`, call `app.take_secret("apiKey")` once during registration. Secret contents stay out of the supervisor record, environment and command line. Files are read by each worker at startup, including replacements. The value includes any trailing newline. Unclaimed references are dropped after registration. The VM cannot guarantee memory erasure. Protect files with OS permissions, rotate them by replacing workers and avoid logging or returning secret values. See [OWASP secrets management](https://cheatsheetseries.owasp.org/cheatsheets/Secrets_Management_Cheat_Sheet.html).

**Connections.** With `upstreams={localService={host="127.0.0.1",port=9000}}`, `app.upstream("localService")` returns one already connected GIO TCP stream per worker. Only `127.0.0.1` and `::1` are accepted. Proxies are disabled. Startup uses a one-second socket timeout. The process cannot open replacement connections after lockdown. Use a trusted local service, authenticate the peer at the application layer when needed and coordinate concurrent use of the stream. These raw sockets provide no built-in TLS, reconnection or message framing.

**Capacity.** The profile uses the server defaults as group-wide ceilings for `connections`, `handlers`, `handshakes`, `webSockets`, `bodyReaders`, `producers`, `requestBytes`, `outputBytes` and `codecBytes`. Outside the profile only explicitly budgeted resources are partitioned. Each worker gets the smaller of its local limit and the aggregate cap divided by the worker count, rounded down. A cap below the worker count is invalid. Spare capacity stays with each worker. Rate buckets and per-IP accounting remain per process. Use OS limits for total memory and CPU.

**Recovery.** A slot retries with exponential backoff and pauses after repeated failures. The failure streak resets after 30 seconds with a heartbeat or on entry to quarantine. Planned recycling does not count as failure. A paused slot retries automatically after its timer. Other slots continue independently. The supervisor retains each listener, so clients may wait while every slot is paused. Route traffic only to ready applications.

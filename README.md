# Squeeze

Squeeze is a standalone HTTP server library for SQGI Squirrel. The default server runs in Squirrel on the GLib main loop. GIO provides sockets, async streams and TLS. Optional C++ bindings expose nghttp2 and quiche through GObject Introspection. All protocols call the same Squirrel routes. No separate web server is required.

**Status** — Early implementation, tested on Linux arm64 with SQGI 0.3.8. The [Windows workflow](.github/workflows/windows.yml) runs cross-built x64 binaries on Windows Server 2022, including worker, TLS, WebSocket and HTTP/2 tests. The library has limited production history and no independent security audit. The example binds to loopback.

**[Production is the default](PRODUCTION.md)** — Start a managed application with `S.Applications()`. Its `S.Server` requires a verified module, platform containment (Linux preloaded filter or Windows AppContainer and Job Object), explicit hosts, route access declarations and bounded input and output contracts. The supervisor partitions application budgets across workers. There is no automatic fallback if containment is unavailable.

**Windows x64** — [Install `squeeze` with Ooblerg](docs/start/windows.md). It pulls in SQGI and the prebuilt runtime dependencies.

- **Web service** — Register routes in `site.nut` and run `squeeze run site.nut`. [Build a JSON API](docs/start/tutorial.md).
- **Existing app** — Use `local S = import("squeeze.nut")` and attach `S.loopback()` to your GLib or GTK loop. [Embed and package the app](docs/start/embed.md).

Follow the [examples guide](examples/README.md) from a single route through a task API, a browser poll and managed worker pools. Each example includes a run command and a request to try.

## Documentation

The [Squeeze handbook](docs/index.md) includes a [first API tutorial](docs/start/tutorial.md), [GTK4 embedding guide](docs/guides/gtk.md), [route reference](docs/reference/routes.md) and [deployment guides](docs/deploy/workers.md). Preview the complete searchable site from the checkout with MkDocs.

~~~sh
python3 -m venv build/docs-env
. build/docs-env/bin/activate
python -m pip install -r tools/docs-requirements.txt
python -m mkdocs serve
~~~

Open [the local handbook](http://127.0.0.1:8000/). See [Build the docs](docs/contributing/docs.md) for Windows setup, static builds, checks and Read the Docs configuration.

## Start with one file

Save this as `site.nut`. The launcher supplies a strict loopback server and starts listening after the module registers its routes.

```squirrel
return function(app) {
    app.get("/", {public=true}, @(req) "Hello from Squeeze!")
}
```

Run `squeeze run site.nut` (`./tools/squeeze run site.nut` from a Linux checkout) and visit [localhost:8080](http://localhost:8080/). From a Windows checkout use `.\tools\squeeze.cmd run site.nut`. You can also run `sqgi src/cli.nut run site.nut` on either platform. The [quick example](examples/01-basics/quick.nut) adds JSON routes. With the launchers on your PATH, the commands are simply `squeeze run`, `squeeze build` and `squeeze serve`.

| Command | Behavior |
|---|---|
| `squeeze run site.nut --port 8080` | Runs the registration module in one process with strict HTTP checks on loopback. No worker sandbox or pin. |
| `squeeze build site.nut` | Writes or replaces `site.squeeze` with a version and the module's SHA-256 digest. The build reads the file without executing it. |
| `squeeze serve site.squeeze --workers 4 --port 8080` | Verifies the adjacent `site.nut` and starts a managed loopback pool. Announces readiness once all workers report in. |

The default port is 8080. Use `--port 0` to allocate a free port. Managed serving defaults to two workers. The CLI reserves a virtual memory allowance of at least 512 MiB per worker and partitions the default aggregate budgets across the pool. Use `S.Applications` for public TLS, dependency pins, per-application settings, file access or custom budgets.

**Keep the manifest and module together in a trusted directory.** Build after reviewing changes and deploy both files. The manifest checks one file and carries no signature. Someone who can change both files can replace the application. The supervisor and every new worker verify the pin. Managed serving requires the Linux worker prerequisites or a Windows AppContainer with the necessary grants. Startup fails if containment is unavailable.

## Managed example

On Linux, install the [worker prerequisites](#worker-supervision) and libseccomp development headers, then run the [two-worker example](examples/04-workers/production.nut) as an unprivileged user.

```sh
make guard
./tools/run-sqgi examples/04-workers/production.nut
```

Check `http://127.0.0.1:8082/health`. See [the profile guide](PRODUCTION.md) for a JSON request and deployment details.

### Ooblerg package

The package name is `squeeze`. Its module is installed at `share/sqgi/squeeze/squeeze.nut` relative to the target prefix. On Linux install SQGI and the GIO TLS backend on the target. Keep the adjacent `src/` directory with the module. For an extracted Linux package, set `prefix` to its absolute `usr` directory and run

```sh
export GI_TYPELIB_PATH="$prefix/lib/girepository-1.0${GI_TYPELIB_PATH:+:$GI_TYPELIB_PATH}"
export LD_LIBRARY_PATH="$prefix/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
sqgi -e 'local S=import("'"$prefix"'/share/sqgi/squeeze/squeeze.nut"); print(S.Server().strict+"\n")'
```

Linux x86-64 and ARM64 packages include SqGuard and SqMux for HTTP/2. Install GLib, libseccomp, nghttp2 and util-linux on the host. Windows x64 uses the `mingw64` prefix and includes SqWin and SqMux. Use the [Windows package](docs/start/windows.md) for the launcher or the [native build guide](docs/contributing/native.md) for the Ooblerg toolchain. See [Windows and Linux](#windows-and-linux) for platform differences. The optional [hybrid TLS backend](#hybrid-key-exchange-on-linux) and [QUIC build](#direct-http2-and-http3) are separate.

The [package installer](tools/install-ooblerg.sh) takes the target triple and prefix, with a required staging directory in `DESTDIR`. For a native Linux build, run `DESTDIR="$PWD/build/package" tools/install-ooblerg.sh "$(gcc -dumpmachine)" /usr` after installing the HTTP/2 and guard build dependencies.

### Embed HTTP in a GTK4 desktop app

Run `sqgi examples/03-apps/gtk4.nut` with GTK 4 and its typelib installed. The [desktop counter](examples/README.md#gtk4-desktop-counter) shares state between GTK buttons and a loopback JSON API. Call `server.listen(0)` during activation, let GTK drive the GLib main loop and call `server.stop()` on shutdown.

### Android

Add `"packages": ["extras-squeeze"]` and `"sdk": "noble-android-r11"` under `platforms.android`. The [Android example](examples/android/README.md) builds a GTK 4 app from the Ooblerg catalog for ARM64 and x86-64. Use `tools/android.sh build` with a configured Android SDK and JDK 21. The example shares the GTK main loop and exposes only read-only loopback routes. Any app on the device may be able to connect.

The package supplies the Squirrel modules for the standalone server. It excludes the native desktop worker, HTTP/2 and QUIC backends. Run `python3 tests/android.py` to check both manifests and the compiled runtime layout on a build host.

### Portable server

The [standalone example](examples/02-http/server.nut) explicitly selects `S.StandaloneServer()` for Windows, Linux and direct HTTP/3. It keeps strict HTTP rules and runs without managed worker containment.

From this directory, with SQGI and GIO installed, run

```sh
sqgi examples/02-http/server.nut 8080
```

In another terminal

```sh
curl http://127.0.0.1:8080/users/42
curl -H 'Origin: http://127.0.0.1:8080' -H 'Content-Type: application/json' \
     --data '{"name":"SQGI"}' http://127.0.0.1:8080/label
```

The [development example](examples/02-http/development.nut) uses `S.DevelopmentServer()` for raw bodies and streaming. Run `sqgi examples/02-http/development.nut 8081` to try `/echo` and `/events` on loopback.

For HTTPS, use GIO 2.70 or newer, install a GIO TLS backend such as glib-networking and supply a certificate chain and matching private key in PEM format.

```sh
./tools/run-sqgi examples/02-http/server.nut 8443 cert.pem key.pem
```

### Transport policy

Plain HTTP defaults to loopback only. For HTTPS, pass `minTls="1.3"` in the `listen_https` options to require TLS 1.3 for HTTP traffic over TCP. The default `"1.2"` accepts TLS 1.2 and 1.3. Squeeze checks the [version reported by GIO](https://docs.gtk.org/gio/method.TlsConnection.get_protocol_version.html) after the handshake and before serving HTTP, including HTTP/2 and WebSocket upgrades. Unknown versions close the connection. For a handshake-level restriction, configure the system TLS backend as well.

HTTP/3 uses quiche's TLS 1.3 implementation. Squeeze puts [X25519MLKEM768](https://www.rfc-editor.org/rfc/rfc10024.html) first in the configured groups, followed by X25519, P-256 and P-384. The pinned build must accept that list for the listener to start. The hybrid group combines classical and post-quantum key exchange. Classical clients can still connect. This setting leaves certificate signatures unchanged.

GIO chooses the TCP backend. Its build, system policy and the client determine the negotiated group independently of QUIC. TLS 1.3 alone gives no assurance of hybrid key exchange. Repeat the [local negotiation tests](#test) after changing either library or its configuration.

### Windows and Linux

On Windows follow the [Ooblerg package guide](docs/start/windows.md) first. The prebuilt package includes both native bindings. The build commands below are for contributors rebuilding them.

HTTP/1, HTTPS and WebSockets use SQGI, GLib and GIO directly on both platforms. The single-process server does not load the worker binding. On Windows put the SQGI runtime, GIO typelibs and desired TLS backend on their usual search paths. In PowerShell, launch the example directly.

```powershell
sqgi examples/02-http/server.nut 8080
sqgi examples/02-http/server.nut 8443 cert.pem key.pem
```

For a worker pool, build the Windows binding in a **MinGW64 shell** with GNU Make, a C++17 compiler, GLib development files including `gio-windows-2.0`, pkg-config and GObject Introspection tools. For HTTP/2 also install nghttp2 development files. Use the same architecture and GLib installation as SQGI.

```sh
make windows-workers WIN_CXX=g++
make windows-mux WIN_CXX=g++
```

The targets are independent. `SqWin` handles shared listener transfer and worker limits. `SqMux` handles the optional multiplexed protocols. In PowerShell, add the trusted build directory to this session before using either module.

```powershell
$modules = (Resolve-Path ./build/windows).Path
$env:PATH = "$modules;$env:PATH"
$env:GI_TYPELIB_PATH = "$modules;$env:GI_TYPELIB_PATH"
sqgi examples/04-workers/workers.nut 8080
sqgi examples/02-http/server.nut 8443 cert.pem key.pem h2
```

For HTTP/3 use the pinned [quiche source and lockfile](tools/quiche.env) and build its Windows C API with Cargo, the Windows GNU target, CMake, Perl, libclang and the upstream TLS build dependencies. In the MinGW64 shell, set `WIN_QUICHE` to the source directory containing `include/quiche.h`.

```sh
export WIN_QUICHE=/path/to/quiche-0.30.1
(cd "$WIN_QUICHE" && cargo build --locked --release --features ffi --target x86_64-pc-windows-gnu)
make windows-mux WIN_CXX=g++ WIN_QUICHE="$WIN_QUICHE"
```

If Cargo uses a separate target directory, pass `WIN_QUICHE_LIB` pointing to the folder containing `libquiche.dll.a` and `quiche.dll`. The build copies the DLL alongside the bridge. Keep the matching MinGW runtime, GLib and nghttp2 DLLs on PATH. Use `h3` in place of `h2` in the example to start both protocols.

To cross-build the bindings from Linux, use an x64 MinGW compiler and the Windows SDK from the SQGI build. Set `WIN_PKG_CONFIG` to a Windows-targeting pkg-config wrapper. The host scanner also needs the Linux GIO and nghttp2 development packages. It builds an isolated host copy of the bridge to obtain the GI metadata. The Windows build leaves the Linux runtime artifacts alone.

The Windows example uses the installed GIO TLS backend. The Linux hybrid TLS build and AppImage packaging instructions below are Linux-specific. Check TLS negotiation on the actual target before relying on a particular key exchange.

### Hybrid key exchange on Linux

For HTTPS, HTTP/2 and secure WebSockets, the [launcher](tools/run-sqgi) prefers the project-local GIO OpenSSL backend when built. A fresh checkout uses the system TLS backend and prints a notice until you install the module. Running `sqgi` directly retains the host's GIO configuration. The library leaves the process-wide choice to its host application.

To build and verify the module on Linux, install GCC, Make, Perl, Meson, Ninja, pkg-config, GLib/GIO development headers, gettext, curl, tar, xz, binutils and Python with venv support. Use a trusted, writable project directory. Build the [HTTP/2 or HTTP/3 bridge](#direct-http2-and-http3) first to include HTTP/2 in the TCP negotiation check.

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -r tests/hybrid-requirements.txt
make hybrid
make check-hybrid
./tools/run-sqgi examples/02-http/server.nut 8443 cert.pem key.pem
```

The [build helper](tools/build-hybrid-tls.sh) checks source SHA-256 pins, links OpenSSL 3.5.10 into the glib-networking 2.80.1 module, and tests the new module over loopback before installing it in `build/gio`. A compatible client must negotiate X25519MLKEM768. The helper checks HTTP/1.1 and also HTTP/2 when the bridge is present. HTTP/3 retains quiche's independent TLS stack.

| Launcher setting | TCP behavior |
|---|---|
| `SQUEEZE_TLS=auto` (default) | Prefer the local backend. Fall back to system GIO only when the `build/gio` path is absent. |
| `SQUEEZE_TLS=hybrid` | Require the local module and check GIO's selected server type before binding HTTPS. |
| `SQUEEZE_TLS=system` | Leave backend selection to the host. |

**Hybrid is a preference for key exchange.** Classical clients remain supported in every mode. The backend check cannot guarantee a particular group on each connection. The launcher sets GIO options for the whole process, including any outbound GIO TLS and child workers. In hybrid mode it uses `build/gio` as the only dynamic GIO module directory, ignores inherited extra module paths and clears the inherited OpenSSL curve list override. Keep that directory dedicated to the built module. A missing module, a symlink for the directory or module, or a different GIO backend stops startup. The launcher assumes the checkout, build directory and process environment are trusted. Applications that need other dynamic GIO plugins can use system mode. To compare your distro backend, run `SQUEEZE_TLS=system ./tools/with-tls .venv/bin/python tests/tls_groups.py` with the bridge built.

**Maintenance** — Ubuntu updates its own packages independently. Its updates do not patch this embedded OpenSSL copy. Track [OpenSSL releases](https://openssl-library.org/source/) and [glib-networking releases](https://download.gnome.org/sources/glib-networking/), review the pins and rebuild, rerun the negotiation and protocol tests, then restart workers. When the system backend meets your requirements, use `SQUEEZE_TLS=system` to take advantage of distro updates.

For the Linux example with all protocols built, [sqgipkg.hybrid.json](sqgipkg.hybrid.json) packages the module under `gio_modules`, alongside the separate HTTP/2 and HTTP/3 libraries. Run `sqgipkg check --manifest sqgipkg.hybrid.json` after building the artifacts for the target architecture. Launch the packaged example with `GIO_USE_TLS=openssl SQUEEZE_TLS=hybrid` to select OpenSSL and reject an unexpected backend.

## Write a server

For a direct script beside `squeeze.nut`, use the SQGI file import. `S.loopback(limits, rates)` is shorthand for `S.StandaloneServer(limits, rates).allow_loopback()`. It accepts the bound loopback address and localhost at the assigned port. Use `app.listen(...)` or `app.listen_https(...)` followed by `app.run()` when you need explicit listener control.

```squirrel
local S = import("squeeze.nut")
local app = S.loopback()
app.get("/", {public=true}, @(req) "Hello!")

app.websocket("/ws", {public=true}, async function(ws, req) {
    while (true) {
        local msg = await ws.receive()
        if (msg == null) break
        await ws.send(msg.data, msg.binary)
    }
})

app.run(8080)
```

### Returning values

A Squirrel handler with exactly one request parameter returns plain text by default. With an `output` schema Squeeze projects and encodes the result as JSON, including strings and scalar values. Returning a table without a schema fails. Use the two-parameter form `function(req, res)` for explicit status, headers, cookies and streaming. Its return value is ignored. SQGI hides the arity of native and async closures, so use `async function(req, res)` or return a task from a normal one-parameter handler such as `@(req) lookup(req.params.id)`.

```squirrel
app.post("/sum", {
    public=true, bodyBytes=256,
    input={a="integer", b="integer"},
    output={sum="integer"}
}, function(req) {
    local v = req.json()
    return {sum=v.a + v.b}
})
```

Route-level `input` and `output` accept a nonempty field map as shorthand for `{type="object", fields=...}`. Use the full grammar for nested objects, empty maps and fields named `type`. The same validation, field permissions and output projection apply to both forms.

### Route groups

```squirrel
// Configure app.authenticate(provider) before listening.
local api = app.group("/api", {authenticated=true, requireTLS=true})
local users = api.group("/users", {permissions=["users.read"]})
users.get("/:id", {output={id="string"}}, @(req) {id=req.params.id})
```

Groups expand into normal routes in registration order. Use a prefix like `/api`, an empty child path for the prefix itself, or `/` for its trailing slash. Access must be declared on the route or inherited. A child can require authentication on a public group, add required permissions, require TLS, and lower `handlerMs` or `bodyBytes`. It cannot remove authentication, replace an inherited `authorize` function, relax TLS or raise limits. Group restrictions apply only to routes registered through that group.

WebSockets accept both `app.websocket(path, options, handler)` and the original `app.websocket(path, handler, options)`. Use `group.websocket(path, options, handler)` to inherit access and TLS. Omit `options` when inheriting the entire policy. HTTP body and handler limits are invalid WebSocket options.

### Handler details

- Use `app.route(method, path, policy, handler)` for other methods. Routes match in registration order. Parameters capture one nonempty segment. An explicit HEAD handler takes precedence over the GET fallback.
- The server selects the route before hooks run. Hooks can still short-circuit dispatch, including a WebSocket upgrade. Changing the request path or method in a hook cannot switch handlers. The server retains the original HTTP version, [HEAD semantics](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.3.2) and WebSocket negotiation across application callbacks. Return `false` to end dispatch and send the current response. Handlers may be asynchronous. Use `req.cancelled` to stop application work after a handler deadline.
- Requests expose `requestId`, `method`, `version`, `secure`, `headers`, `target`, `path`, `query`, `params`, `body` and `json()`. Header names are lowercase. Paths, captured values and query strings retain percent encoding. JSON decoding can throw. Validate input against the application's schema.
- The strict profile supports plain text, schema-projected JSON, empty HTTP responses and [declared binary downloads](PRODUCTION.md#bounded-downloads). With `S.DevelopmentServer()`, responses offer `status(n)`, `header(name,value)`, `text(s)`, `bytes(s,mime)`, `json(value)` and `stream(producer,mime)`. Choose one body. Await each call to the producer's writer. See [the development example](examples/02-http/development.nut) for server-sent events. The serializer owns all framing headers. For known lengths, use `res.stream(producer,mime,length)`. HTTP/1 sends Content-Length, checks every write against the declared byte count and closes the connection if the producer finishes short. HEAD sends the declared length without running the producer. HTTP/2 and HTTP/3 accept both known-length and open-ended streams. Each write is limited by `responseBytes`. Generic producers on those transports can submit at most `chunks` nonempty writes. Declared downloads use their byte limit instead. For a single range, `S.byteRange(value,size)` returns inclusive offsets, returns null for an unsupported range or throws HTTP 416 for invalid offsets.
- In development mode, `S.asset(bytes,mime,compress)` prepares a fixed representation at registration. It handles ETags, If-None-Match, If-Range, a single byte range and optional gzip. For a small local asset, load a trusted fixed filename at startup with `GLib.file_get_contents`. Never construct a filesystem path from a request.
- WebSocket routes match an exact path. By default, the handshake requires an Origin matching the connection scheme and authority. In development mode, a route’s `origins` list replaces same-origin matching. For a native client, `requireOrigin=false` allows the header to be absent while still checking any supplied value. Set `protocols=["chat"]` to require a negotiated subprotocol. Authenticate in a hook. [Origin validation](https://cheatsheetseries.owasp.org/cheatsheets/WebSocket_Security_Cheat_Sheet.html) does not authenticate clients.
- `app.listen(port,ip)` and `app.listen_https(port,options,ip)` return the bound port. The default IP is `127.0.0.1`. Port zero selects an ephemeral port. A server can have multiple listeners. In an existing GLib application use its main loop instead of calling `app.run()`. `app.stop()` closes listeners, stops QUIC and closes HTTP/1 sockets still waiting for a complete request head. Admitted TCP work gets a grace period.
- Set `app.onError` to receive unexpected HTTP/1 handler errors. Avoid logging credentials or request bodies. Client-facing failures use generic status text.

## Route policies and bounded JSON

For explicit access control, use `public=true` or `authenticated=true` with `app.authenticate(fn)`. Protected routes can require `permissions` and a resource-specific `authorize` callback. WebSockets support the same controls and recheck access for each incoming and outgoing application message. See [authorization](PRODUCTION.md#authorization) and [JSON contracts](PRODUCTION.md#json-contracts) for examples and the provider contract.

Pass a policy table immediately before the handler in `get`, `post` or `route`. Only development mode permits omitting the policy. For example, an HTTPS endpoint can require a small JSON object.

```squirrel
local label={type="object",fields={name={type="string",min=1,max=128}}}
app.post("/label", {
    public=true,
    requireTLS=true,
    bodyBytes=1024,
    handlerMs=1000,
    input=label,
    output=label,
    json={properties=1, stringBytes=128}
}, function(req, res) {
    res.json(req.json())
})
```

- Registration snapshots the policy. Body and handler limits can only tighten the server defaults. Set `bodyBytes=0` to prohibit nonempty or chunked bodies. Strict GET and HEAD routes default to zero unless they declare JSON input or an explicit body limit. A GET policy also covers implicit HEAD.
- `requireTLS` rejects plaintext with 403. `contentTypes` matches exact media types case-insensitively, permits an optional UTF-8 charset and rejects Content-Encoding or other parameters with 415.
- HTTP/1 checks declared sizes and media types before 100 Continue or body reads. Chunked input is charged incrementally. HTTP/2 and HTTP/3 check after bounded native buffering and before copying into Squirrel. CORS preflights and WebSocket upgrades use separate policies.
- `json={}` requires application/json unless you supply a content type list. It parses once before hooks and caches the result for `req.json()`. Without a JSON route policy, `req.json()` parses on demand with the same default bounds. Validate the decoded value against your own schema.

[The JSON reader](src/json.nut) validates UTF-8, builds containers in Squirrel and uses SQGI to decode bounded string and number tokens. It rejects duplicate decoded keys, malformed input, non-finite numbers and integer tokens outside signed 64-bit range with 400. Decimal and exponent forms use floating-point conversion. Use strings when exact decimal precision matters.

| JSON option | Default maximum |
|---|---:|
| `depth` | 32 nested containers |
| `properties` | 256 members per object |
| `elements` | 4,096 values per array |
| `stringBytes` | 65,536 encoded bytes between quotes, including escapes, for keys and values |
| `numberBytes` | 64 bytes per token |
| `nodes` | 16,384 values including containers |
| `budgetBytes` | 4,194,304 estimated bytes per parse |

Exceeding a bound returns 413. `S.parseJson(data, options)` exposes the same [parser limits](https://www.rfc-editor.org/rfc/rfc8259.html#section-9) outside a request. The budget charges the input length, 128 bytes per node, and 64 bytes plus twice the encoded length per string including keys. Actual VM allocations vary. Use process limits for a hard address-space ceiling.

## Security events

Each server generates its own `req.requestId` and records rejection and error events in a bounded in-memory queue. Call `app.security_events()` to drain an array of JSON strings. The only fields are `requestId`, `protocol`, `status` and `timeUs` (Unix time in microseconds). The fixed schema excludes peer addresses, headers, URLs, bodies, cookies and exception text. The JSON encoder handles escaping. See [the loopback example](examples/02-http/server.nut) for periodic draining.

`app.security_stats()` returns `queued`, `dropped` and counters in `byStatus`, including events suppressed by rate or queue limits. The defaults are `eventQueue=256` and `eventsPerSecond=20` with an initial burst of 20. Status indicates the local decision. Stream timeouts use 408 even when the transport sends a reset. WebSocket policy closures use their close code. This is a rejection log with selected transport events. It does not capture every connection or replace an application audit trail. The separate `onError` callback receives raw errors and needs its own [logging safeguards](https://cheatsheetseries.owasp.org/cheatsheets/Logging_Cheat_Sheet.html).

## Browser security

The [browser policy](src/security.nut) is mandatory in the strict profile. The following overrides, including custom CORS, require `S.DevelopmentServer()`. Pass them to `app.security(options)` or the third constructor argument.

| Option | Default | Behavior |
|---|---|---|
| `allowPublicHttp` | `false` | Require explicit opt-in before serving plaintext HTTP outside loopback, including in TCP workers. |
| `framing` | `"deny"` | Adds CSP `frame-ancestors 'none'` and `X-Frame-Options: DENY`. Use `"sameorigin"` for same-origin embedding or `false` to manage framing yourself. |
| `nosniff` | `true` | Adds `X-Content-Type-Options: nosniff`. Set accurate MIME types for scripts and stylesheets. |
| `referrerPolicy` | `"no-referrer"` | Sets one Referrer-Policy directive. Use `false` to omit it. |
| `resourcePolicy` | `"same-origin"` | Sets [Cross-Origin-Resource-Policy](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Cross-Origin-Resource-Policy) for no-CORS resource loads. Also accepts `"same-site"`, `"cross-origin"` or `false` to omit it. |
| `openerPolicy` | `"same-origin"` | Sets [Cross-Origin-Opener-Policy](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Cross-Origin-Opener-Policy). Also accepts `"same-origin-allow-popups"`, `"unsafe-none"` or `false` to omit it. |
| `allowRawCookies` | `false` | Require `res.cookie` and `res.clear_cookie` for Set-Cookie fields. Set to `true` only for trusted code that validates cookies itself. |
| `csp` | `default-src 'self'; base-uri 'none'; object-src 'none'; form-action 'self'` | Sets one application policy. The framing directive is appended separately. Use `csp=false` to omit the resource policy while retaining the framing setting. |
| `csrf` | `true` | Requires a matching HTTP(S) Origin for every method except GET, HEAD and OPTIONS. |
| `cors` | Unset | Sends no cross-origin grants. Configure an origin allowlist to enable built-in preflight handling. |
| `hsts` | `false` | On HTTPS only, `true` sets a one-year max-age. An integer specifies seconds and zero requests removal. |

The [default CSP](https://developer.mozilla.org/en-US/docs/Web/HTTP/Guides/CSP) restricts resource loading to the same origin, blocks inline scripts and styles, disables embedded objects and base URLs, and limits form submissions to the same origin. Continue to escape untrusted content. [HSTS](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Strict-Transport-Security) persists across browser visits and applies across ports. Enable it for hosts committed to HTTPS.

### Browser requirements

- Clients must supply an Origin for writes and WebSocket upgrades. Missing or rejected origins receive 403 before the application hooks run.
- Use HTTPS outside loopback. Configure `allow_hosts` for DNS names and wildcard listeners. An unlisted authority receives 421.
- Use the [cookie helpers](#cookies). Strict cookies require HTTPS and HttpOnly. SameSite must be Lax or Strict.
- Allow enough header capacity for the baseline security policy. Use the [operating limits](LIMITS.md) to size response and payload budgets.

Squeeze adds policy headers to ordinary responses, including responses returned early by hooks. Avoid setting managed fields again in handlers. Repeated response headers other than Set-Cookie fail serialization. Allow sufficient space in `headers` and `headerBytes` for policy fields and application headers.

Before a response starts, a handler exception discards the handler's body, cookies and headers. Only integer `httpError` values from 400 through 599 can select an error status. A malformed status becomes 500. Generated errors use a fresh set of policy headers. If the full policy exceeds the error header budget or the native response queue cannot accept the body, the minimal error still carries `Cache-Control: no-store`.

### Response caching

Squeeze sends [`Cache-Control: no-store`](https://www.rfc-editor.org/rfc/rfc9111.html#section-5.2.2.5) by default, including on errors. Fixed `S.asset` responses default to [`no-cache`](https://www.rfc-editor.org/rfc/rfc9111.html#section-5.2.2.4), allowing storage with revalidation before reuse. Set one Cache-Control field to change the policy for a genuinely public representation.

```squirrel
app.get("/version", {public=true,bodyBytes=0}, function(req, res) {
    res.header("Cache-Control", "public, max-age=60").text("1.0")
})
```

The server honors that choice only for GET and HEAD with status 200, 203, 204, 206 or 304. A request carrying Cookie, Authorization or Proxy-Authorization always forces `no-store`. So do responses that set or clear cookies, carry authentication fields or grant credentialed CORS access. The server records request eligibility before hooks run. On eligible cacheable responses it adds Cookie and Authorization to Vary, preserving existing keys and `Vary: *`.

Keep the default for personalized data. The framework cannot infer identity from custom fields, query parameters or application state. Cache directives depend on client and intermediary compliance.

### Origin checks and CORS

`csrf=true` uses [Origin validation](https://cheatsheetseries.owasp.org/cheatsheets/Cross-Site_Request_Forgery_Prevention_Cheat_Sheet.html). The expected origin comes from the connection scheme and Host or authority. Use `allow_hosts` for public listeners. A nonempty `csrfOrigins` array replaces that comparison with an explicit allowlist. Include the local origin in this list if local forms must also work. Missing or opaque origins receive 403 on protected methods, including requests from non-browser clients. Squeeze does not issue CSRF tokens or fall back to Referer. Keep GET, HEAD and OPTIONS free of state changes.

For a credentialed API used by a separate browser application, configure both checks explicitly.

```squirrel
app.security({
    csrf=true,
    csrfOrigins=["https://ui.example.test"],
    cors={
        origins=["https://ui.example.test"],
        methods=["GET","HEAD","POST"],
        headers=["Content-Type","X-Requested-With"],
        exposeHeaders=["ETag"],
        credentials=true,
        maxAge=600
    }
})
```

- Supply complete HTTP or HTTPS origins without paths. Host case and explicit default ports are normalized. Wildcards and `null` are rejected. WebSocket upgrades keep their separate route-level origin policy.
- [CORS](https://developer.mozilla.org/en-US/docs/Web/HTTP/Guides/CORS) defaults to GET and HEAD, no extra request or exposed headers, no credentials and a 600-second preflight cache. Unlisted cross-origin requests receive 403. A permitted preflight returns 204 before hooks or routing. The real request still passes through normal authorization and route handling. CORS does not grant a CSRF exemption.
- Host and rate checks run first. Origin checks precede HTTP/1 body reads, 100 Continue and copying a multiplexed body into Squirrel. CORS adds Origin to Vary while preserving existing cache keys, including Accept-Encoding.

### Cookies

Cookie helpers work independently of `app.security()`. For an HTTPS response, issue or clear a host-only cookie with matching paths.

```squirrel
res.cookie("__Host-preference", "compact", {maxAge=3600, sameSite="Strict"})
// On a later response
res.clear_cookie("__Host-preference")
```

The defaults are `path="/"`, `secure=true`, `httpOnly=true` and `sameSite="Lax"`. Omitting `maxAge` creates a session cookie. Clearing sets Max-Age to zero. Each call emits a separate Set-Cookie field. Encode arbitrary values into cookie-safe text first. The helpers enforce a 4,096-byte field value limit and reject unsupported attributes including Domain.

Secure cookies require HTTPS. Only development mode accepts `secure=false` for a non-sensitive local HTTP preference. The helpers enforce [cookie prefix and SameSite requirements](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Set-Cookie), including Secure for SameSite=None. The server rejects raw Set-Cookie fields and edits to helper-generated values by default. The server-wide `allowRawCookies=true` option bypasses helper checks for raw fields while retaining `no-store`. Session storage and authentication remain application responsibilities.

The HTTP/2 bridge marks Set-Cookie, Cookie, Authorization, Proxy-Authorization, WWW-Authenticate, Proxy-Authenticate, Authentication-Info and Proxy-Authentication-Info response fields as never-indexed in HPACK. This setting is specific to HTTP/2.

## Admission and shutdown

Strict servers require `app.allow_hosts(...)` or `app.allow_loopback()`. The latter restricts binding to loopback and accepts the bound IP literal and `localhost` on each listener. Development servers can infer the bound address without a declaration. Include the bound port unless it is 80 for HTTP or 443 for HTTPS. IPv6 literals use brackets. Port zero uses the actual port assigned by the OS.

`app.allow_hosts(["example.test", "example.test:443"])` replaces these inferred lists across all listeners. List every permitted spelling including any explicit port. Matching ignores ASCII case and preserves port spelling and trailing dots. A wildcard bind (`0.0.0.0` or `::`) has no single concrete address, so configure the list before binding.

An unlisted authority returns 421. HTTP/1.0 may omit Host only in development mode with inferred listener defaults. An explicit list requires Host on every request. HTTP/1 checks authority before reading the body or sending 100 Continue. HTTP/2 and HTTP/3 check the normalized authority after native buffering and before copying the body into Squirrel. Forwarding headers have no role in this decision.

TLS and WebSocket configuration reject unknown options and incorrectly typed flags at setup. WebSocket origins must be an array of exact HTTP or HTTPS origins without paths. Protocols must be an array of tokens. Registration snapshots both lists.

The following controls supplement the [operating limits](LIMITS.md). Pass them in the application’s `limits` table or to `S.StandaloneServer({...})`.

| Setting | Default | Behavior |
|---|---:|---|
| `requestBytes` | 16,777,216 | Request body bytes reserved across all active Squirrel exchanges on this server. |
| `requestBytesPerIp` | 4,194,304 | Active request body bytes per transport IP. |
| `outputBytes` | 33,554,432 | Response payload bytes held by Squirrel exchanges across protocols. |
| `outputBytesPerIp` | 8,388,608 | Active response payload bytes per transport IP. |
| `codecBytes` | 33,554,432 | Combined body bytes in native HTTP/2 and HTTP/3 queues across this server’s listeners. |
| `handshakes` / `handshakesPerIp` | 32 / 4 | Pending TLS and QUIC handshakes across listeners and per IP. |
| `bodyReaders` / `bodyReadersPerIp` | 32 / 8 | Incomplete uploads across protocols and per IP. |
| `handlersPerIp` | 16 | Concurrent handler tasks per transport IP, including suspended callbacks. |
| `webSockets` | 32 | Active WebSocket sessions across TCP listeners. |
| `webSocketsPerIp` | 8 | Active WebSocket sessions per IP. |
| `producers` | 16 | Shared slots for streaming responses across all protocols. A full pool returns 503 before output. HEAD skips the producer. |
| `producersPerIp` | 4 | Streaming response producers per transport IP. |
| `writeMs` | 30,000 | Covers HTTP/1 output and HTTP/2 or HTTP/3 producer execution. Also bounds queued native responses until the codec hands them off to the transport. |
| `shutdownMs` | 10,000 | Maximum grace period after `app.stop()` for active TCP connections, including WebSockets. QUIC stops immediately. |

The **first** constructor table controls concurrent work. The **second** table controls arrival rates, even where the handshake settings share names. For example, `S.Server({handshakesPerIp=2}, {handshakesPerIp={rate=5,burst=10}})` permits two pending handshakes per IP and a burst of ten starts with five tokens refilled per second.

A full handshake pool closes new TCP connections or drops new QUIC starts after address validation. Established connections release their handshake slots. HTTP/1 reserves a reader before sending 100 Continue. HTTP/2 and HTTP/3 reserve in the native adapter when request headers leave the input stream open. Finishing, resetting or expiring the upload returns its slot. Retained bytes remain subject to [body budgets](#body-budgets). Excess multiplexed uploads receive a stream reset. For HTTP/1 uploads and response producers, a per-IP refusal returns 429 and server exhaustion returns 503.

`app.work_stats()` returns snapshots named `handshakes`, `bodyReaders` and `producers`. Each reports `active`, `peers`, `peerRejected` and `serverRejected` without addresses. Counters and capacity are local to each server instance.

HTTP/2 and HTTP/3 apply `bodyMs` to each request from the native request header callback until input completion, and `writeMs` separately to queued response data. The bridge checks deadlines approximately every 50 ms on HTTP/2 and 10 ms on HTTP/3. Expiry resets that stream and releases its buffered body. Connection deadlines still cover earlier transport work and final socket flushing. See [the bridge](native/codec.hpp) for the distinction between the native and handler phases.

A multiplexed producer timeout before the first nonempty write returns 503 while the transport is available. After commitment, failure resets that stream. HTTP/1 closes a response that has already started. Check `req.cancelled` after each wait and release application resources promptly. Timed-out handlers and producers keep their respective slots until they return. Squeeze checks elapsed time when a callback returns, even when the GLib timer has yet to run. Synchronous code can still block the VM until it returns. Use the [worker watchdog](#worker-supervision) for process-level recovery. These limits do not set a total process memory ceiling.

### Rate limits

Every `S.Server()` enables [token buckets](src/ratelimit.nut). Supply an optional second table to override individual policies. The first table still contains the existing size, duration and concurrency limits.

```squirrel
local app = S.StandaloneServer({connections=128}, {
    requests={rate=600, burst=900},
    requestsPerIp={rate=40, burst=80},
    connectionsPerIp=12,
    maxPeers=4096
})
app.rate_limit("POST", "/jobs/:id", {rate=10, burst=3, periodMs=60000})
```

A full bucket permits `burst` events immediately. Credit refills continuously at `rate` events per `periodMs` (default 1,000), capped at the burst size. The example allows three job submissions immediately and restores one every six seconds. Event rates and bursts accept integers from 1 through 1,000,000. Byte rates and bursts accept 1 through 1,073,741,824. Periods accept 1 through 3,600,000 milliseconds.

| Event | Server setting | Rate / second | Burst | Address setting | Rate / second | Burst |
|---|---|---:|---:|---|---:|---:|
| Parsed HTTP requests, including WebSocket upgrades | `requests` | 1,000 | 2,000 | `requestsPerIp` | 100 | 200 |
| TCP starts and validated QUIC starts | `starts` | 500 | 1,000 | `startsPerIp` | 40 | 80 |
| TLS and QUIC handshake starts | `handshakes` | 100 | 200 | `handshakesPerIp` | 20 | 40 |
| Upload payload bytes | `upload` | 128 MiB | 256 MiB | `uploadPerIp` | 16 MiB | 32 MiB |
| Download payload bytes | `download` | 128 MiB | 256 MiB | `downloadPerIp` | 16 MiB | 32 MiB |
| Incoming WebSocket data messages, pings and pongs | `messages` | 2,000 | 4,000 | `messagesPerIp` | 100 | 200 |

- `connectionsPerIp` defaults to 24 concurrent TCP and QUIC connections combined. Connection and handshake admission happens before the TLS handshake or after QUIC address validation and before allocating the QUIC connection. Denied TCP connections close. Denied QUIC starts are dropped.
- `req.peerIp` comes from the transport. IPv4-mapped IPv6 addresses share the IPv4 allowance. Forwarding headers are ignored. Clients behind a shared gateway or proxy can share an allowance. Each server instance and worker has independent state.
- `app.rate_limit(method, path, policy)` adds a per-address rule. All matching rules apply. Parameter values and query strings share a bucket for that rule. GET rules also cover HEAD. Rejected requests consume no request tokens. Application errors after admission still count.
- HTTP admission runs after parsing, before hooks, HTTP/1 body reads and 100 Continue. HTTP/2 and HTTP/3 have already buffered the request in native code. A rate rejection returns an empty 429 with a whole-second `Retry-After`. HTTP/1 closes the connection. Other multiplexed streams can continue. WebSocket rate rejection closes with code 1008. Fragment continuations and close frames consume no extra tokens.
- `maxPeers` bounds the address table at 8,192 entries by default. The limiter removes up to 16 stale records per lookup or stats read. The default idle period is 120,000 ms (`idleMs` in the **second** table). The effective period is at least the longest per-address refill time. A full table refuses new addresses and preserves existing allowances. An HTTP request without a tracking slot receives 503. Active connection counts are tracked separately until close.

`app.rate_stats()` returns a snapshot. The `requestsAccepted` and `requestsRejected` counters describe limiter decisions, independent of final HTTP status. The `connections`, `handshakes` and `messages` counters use the same suffixes. Handshake rejections include concurrent handshake denials before the token checks. `trackedPeers`, `activePeers`, `tableFull` and `expired` describe address tracking. The library exposes no public metrics endpoint.

Payload buckets charge admitted HTTP body bytes and WebSocket payloads, including ping and pong. They exclude headers, framing, WebSocket close frames, handshake bytes and retransmissions. Fixed uploads reserve their declared size. HTTP/1 chunks and streaming writes are charged individually. The multiplexed adapters charge streaming writes per chunk and buffered bodies at handoff. Reservations are not refunded after a disconnect. `rate_stats()` includes `uploadBytes`, `downloadBytes`, `uploadRejected` and `downloadRejected`.

Temporary exhaustion returns 429 when a response can still be sent. An individual upload larger than a full bucket receives 413 and an oversized buffered download receives 503. Once streaming starts, refusal ends the stream. A WebSocket byte refusal closes with code 1008. Size bursts for the largest individual body or chunk you plan to admit. These are application budgets. They cannot cap upstream traffic or protect a saturated link.

### Body budgets

`bodyBytes` still limits each individual request. Size the live byte budgets independently. This example permits eight full-size uploads across the application, with at most two per IP.

```squirrel
local app = S.StandaloneServer({
    bodyBytes = 1048576,
    requestBytes = 8 * 1048576,
    requestBytesPerIp = 2 * 1048576,
    outputBytes = 16 * 1048576,
    outputBytesPerIp = 4 * 1048576,
    codecBytes = 16 * 1048576
})
```

- HTTP/1 reserves fixed-length bodies before sending 100 Continue. Chunked requests reserve each chunk after decoding its size and before reading its contents. Server-wide exhaustion returns 503 and per-IP exhaustion returns 429. Either ends the HTTP/1 connection.
- HTTP/2 and HTTP/3 charge the native pool as request data arrives. A full native pool can reset the HTTP/2 stream or close the QUIC connection. Squeeze reserves application bytes before copying a completed request into Squirrel. Failed admission returns 503 or 429 before the handler runs. Successful handoff releases the native request charge.
- Response helpers reserve payload bytes when the handler sets the body. The server also checks the final body before output. HTTP/1 retains fixed responses until the exchange ends and charges streaming writes while they are pending. On HTTP/2 and HTTP/3, producers queue one chunk per stream in SqMux and wait for transport credit before continuing. A blocked write holds its application reservation and its native copy counts against `codecBytes`. An exhausted budget discards the unsent response and its headers. An HTTP/1 stream that already started must close.
- Queued HTTP/2 and HTTP/3 responses share the native pool with incoming bodies. A buffered response that cannot fit becomes an empty 503 without the original headers. An interrupted download after commitment resets its stream. Size the pool to accommodate concurrent responses as well as uploads.
- A reset reported by the codec marks the affected request cancelled. Check `req.cancelled` in handlers and producers. The server keeps the application charge until the exchange and any outstanding application task have both finished, including after a timeout.

`app.buffer_stats()` returns a snapshot of `requestBytes`, `outputBytes`, `codecBytes`, `uploadPeers` and `downloadPeers`. The peer counts include addresses holding nonempty reservations. No peer addresses appear in the snapshot.

These counters measure logical payload bytes. Temporary copies, allocation overhead, headers, Squirrel response objects, WebSocket messages, buffers inside protocol libraries and data retained by the application after return are outside their scope. Each SQGI worker has its own budgets.

## Direct HTTP/2 and HTTP/3

The optional GI namespace is `SqMux-1.0`. Rebuild both the module and typelib when updating from an earlier checkout to pick up the shared handshake and upload admission APIs. Build prerequisites include a C++17 compiler, Make, pkg-config, GObject Introspection tools, GLib/GIO development headers and libnghttp2 development headers. A plain build enables HTTP/2 over TLS with HTTP/1.1 fallback.

```sh
make
./tools/run-sqgi examples/02-http/server.nut 8443 cert.pem key.pem h2
```

HTTP/3 also needs the quiche C API. The build helper downloads the pinned quiche 0.30.1 source crate, verifies its SHA-256 digest and uses its Cargo.lock. It needs a modern Rust toolchain (tested with 1.100.1), Cargo, libclang with headers, CMake, Perl, curl and sha256sum. Rust is used to build the upstream dependency. Squeeze's own native code is C++.

```sh
./tools/build-quiche.sh
./tools/run-sqgi examples/02-http/server.nut 8443 cert.pem key.pem h3
```

With an existing quiche source tree built using `cargo build --release --locked --features ffi`, run `make QUICHE=/absolute/path/to/quiche`. The build copies the shared library next to the GI module. The launcher adds that build directory to the loader and typelib search paths. Use a trusted build directory.

For a standalone server, configure the routes and hosts first, then enable either or both protocols explicitly.

```squirrel
app.listen_https(8443, {
    certificate="cert.pem", private_key="key.pem",
    http2=true, http3=true
})
```

TCP and UDP use the same port. HTTPS responses advertise HTTP/3 via Alt-Svc after the UDP socket binds. A missing requested backend or a failed UDP bind fails listener startup. HTTP/3 uses QUIC v1, TLS 1.3 and the TLS implementation bundled by quiche. The QUIC adapter uses GIO datagrams on both platforms. Retry challenges use the OS random number generator, [BCryptGenRandom](https://learn.microsoft.com/en-us/windows/win32/api/bcrypt/nf-bcrypt-bcryptgenrandom) on Windows and getrandom on Linux.

## Worker supervision

Run `sqgi examples/04-workers/workers.nut 8080` with SQGI on PATH. Linux also needs util-linux `prlimit` and `setpriv` and a non-root account. Windows needs the [SqWin binding](#windows-and-linux) for the pool. [The example](examples/04-workers/workers.nut) uses two independent SQGI processes sharing one loopback TCP socket held by [a Squirrel supervisor](src/workers.nut). The parent binds a concrete IP and passes a duplicate listener to each child. Each worker registers its own routes and calls `S.worker(app)`. For TLS, pass the usual HTTPS options as a second argument. HTTP/2 is supported. Keep HTTP/3 on a standalone UDP listener.

| Supervisor option | Default | Meaning |
|---|---:|---|
| `workers` | 2 | Fixed pool size, 1–64. A replacement starts only after its predecessor exits. |
| `memoryMiB` | 1,024 | Divided evenly with at least 512 MiB per slot. Linux limits virtual address space. Windows limits committed memory. |
| `cpuSeconds` | 600 | Per-lifetime allowance divided evenly across slots. Windows counts user-mode CPU time. |
| `openFiles` | 1,024 | Linux only. Includes sockets, pipes and files. Explicitly setting this on Windows raises an error. |
| `watchdogMs` | 5,000 | Maximum gap between worker heartbeats, checked by the parent. |
| `graceMs` | 12,000 | Grace period to finish in-flight work before forced exit. |
| `recycleMs` | 3,600,000 | Worker age for rolling retirement, one slot at a time. |
| `backoffMs` | 250 | Initial restart delay, doubled on repeated failures up to 30 seconds. |
| `quarantineAfter` | 5 | Consecutive failures before pausing an individual slot. |
| `quarantineMs` | 60,000 | Minimum pause before retrying, with a lower bound of one second. |
| `workerEnv` | `{}` | Explicit application settings for each child, including replacements. |
| `linuxSandbox` | omitted | Optional `"read-only"` or `"preloaded"` syscall policy. Windows rejects either value. |

**Low-level worker configuration** — Workers receive a fresh environment. Pass explicit application configuration via `workerEnv`. The supervisor copies these settings at construction. Names must start with `APP_` and contain only uppercase ASCII letters, digits and underscores. Values must be strings without NUL. Limits are 64 settings, 128 bytes per name and 4 KiB per value. Keep the total within the host's process environment size limit.

```nut
local pool=S.Supervisor(__FILE__,{
    workers=2,
    workerEnv={APP_TEMPLATE_DIR="/srv/my-app/templates"}
})
```

The child can read `GLib.getenv("APP_TEMPLATE_DIR")`. Other application variables, proxy settings and shell credentials are omitted. Workers retain selected TLS and module settings, absolute entries in the GI and library search paths, and platform startup variables. Use trusted, administrator-controlled runtime paths. Linux workers get a fixed `PATH` of `/usr/bin:/bin`. Windows retains absolute PATH entries and the system and temporary directories. This reduces accidental exposure. A worker can still access everything allowed to its OS account, including settings you explicitly provide.

On Linux, [setpriv](https://man7.org/linux/man-pages/man1/setpriv.1.html) sets no-new-privileges and clears inheritable and ambient capabilities before SQGI launches. The child still has the service account’s ordinary permissions. On Windows the worker [job](https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-jobobject_basic_limit_information) has an active process limit of one. Run the service under a dedicated account with read access to the content it serves. Keep the code, DLLs and typelibs outside writable upload directories.

On Linux, the parent passes a duplicate socket at descriptor 3. The supervisor checks inherited soft limits with [prlimit](https://man7.org/linux/man-pages/man1/prlimit.1.html) before listening and once per batch of worker starts. The helper inherits the current limits and prints explicit resource and soft-limit columns in the C locale. This works without reading procfs. Missing or invalid reports prevent a launch. It sets each worker’s soft and hard limits for descriptors, virtual memory and CPU time to the smaller of the configured allowance and the inherited soft limit. Replacement workers pick up tighter limits without changing existing workers. The supervisor keeps its own limits.

On Linux, `openFiles` is per process. For example, `S.Supervisor(__FILE__, {workers=2,openFiles=512})` allows up to 512 descriptors in each child if the host permits it. Descriptors 0 through 3 are already assigned at launch. Budget extra space above `connections` for the runtime, GLib, TLS and application files. Values below 5 are rejected and very small limits can prevent startup.

On Windows, the supervisor sends a child-specific [Winsock duplication record](https://learn.microsoft.com/en-us/windows/win32/api/winsock2/nf-winsock2-wsaduplicatesocketw) through the existing stdin pipe. The [small binding](native/windows.cpp) places the worker in a [Job Object](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects) when it enters `S.worker`, before it accepts any traffic. Initialization code before that call runs outside this new job. If the host prevents job assignment, the worker exits without serving. Windows workers try up to 16 nonblocking accepts every 10 ms because duplicated sockets share Winsock event registration. This adds polling overhead and can add a timer interval to connection setup.

When a worker cannot accept a connection, it removes its socket watch and retries after 50 ms. Consecutive delays double up to one second. A successful accept resets the delay. Each failure records a local TCP 503 event, with no HTTP response because the connection has yet to be accepted. A sibling accepting the queued connection first is normal and triggers no delay or event. The other workers continue independently.

Workers reserve stdin and stdout for startup, shutdown and heartbeats. Call `pool.stop()` on the supervisor’s GLib loop for graceful shutdown on either platform. Linux also handles SIGTERM and SIGINT. The parent can replace a stalled VM even when its GLib timers stop. Linux disables worker core dumps. The [Linux resource limits](https://man7.org/linux/man-pages/man2/setrlimit.2.html) apply separately to each worker. They provide no aggregate cap for the supervisor and its descendants. CPU allowance resets on replacement. Use a service manager or cgroup for an ongoing CPU quota or a whole-service memory ceiling. Application state, logs and admission budgets are per worker. Size each with the pool count in mind.

### Separate applications

The [worker resource guide](PRODUCTION.md#worker-resources-and-recovery) covers application-wide `budget` caps, startup secrets, preconnected local services, integrity checks and the `quarantined` count in `apps.status(name)`.

Use `S.Applications()` for one or more managed services. Each application requires a script pin by default. Each service gets its own listener, SQGI processes, routes, settings, TLS configuration and file handles. A worker never handles requests for a sibling service. The [two-app example](examples/04-workers/applications.nut) runs a bulletin on port 8080 and a status endpoint on 8081.

On Linux, install the worker prerequisites above and the libseccomp development package. Run as an unprivileged user.

```sh
make guard
./tools/run-sqgi examples/04-workers/applications.nut
```

On Windows, set up [SqWin](#windows-and-linux) and launch the supervisor [inside an AppContainer](PRODUCTION.md#windows-production). For a desktop test without that deployment boundary, select portable mode with `sqgi examples/04-workers/applications.nut 8080 8081 portable`. Replace the two ports with `0 0` to use available ports on either OS.

```squirrel
local S=import("squeeze.nut")
local apps=S.Applications()
local port=apps.add("news",{
    script="examples/04-workers/apps/news.nut",
    sha256="75895f55c6615ea8283251a502d9b7f275356fb374a7bb0adc0309cdd7af3ac1",
    port=8080,
    files={bulletin={path="examples/04-workers/apps/bulletin.txt",maxBytes=4096}},
    pool={workers=1}
})
apps.add("status",{
    script="examples/04-workers/apps/status.nut",
    sha256="7dd1536d96f85b2e5c6a7bf87816df255e58171d4d9e17224e9a33d131de2a47",port=8081,
    settings={label="Operations"},pool={workers=1}
})
apps.run()
```

Each module returns a synchronous function like [news.nut](examples/04-workers/apps/news.nut). It registers routes and returns nothing or the supplied server. Route handlers may be asynchronous. The supervisor manages listening and shutdown.

```squirrel
return function(app,settings,files) {
    app.allow_loopback()
    app.get("/",{public=true,bodyBytes=0},async function(req,res) {
        res.text(await files.bulletin.read())
    })
}
```

- `add` returns the bound port. Defaults are `127.0.0.1` and port `0`. Use a concrete IP. Outside loopback, supply `tls={certificate="site.pem",private_key="site.key",minTls="1.3"}`. Add `http2=true` inside `tls` for HTTP/2. Pools support TCP only. Configure public hostnames with `app.allow_hosts` in each module.
- Supply server `limits` and supervisor `pool` options per application. The group fixes environment and sandbox policy. It rejects `workerEnv` and `linuxSandbox` overrides. There are at most 64 worker slots across all pools.
- `settings` contains up to 64 UTF-8 strings of at most 4,096 bytes each. `files` contains up to 64 [preopened files](#file-access-and-process-containment). Names and keys are HTTP tokens up to 64 bytes. The serialized startup record, including absolute paths, is limited to 64 KiB. The supervisor snapshots it at `add` and sends it to each new worker through its own pipe. Replacements reopen files and reload modules from disk.
- Call `apps.status("news")` on the supervisor loop for `ready`, configured `workers` and `restarts`. A failing worker retries with backoff while healthy peers serve. `apps.ready()` requires all pools to be ready. Worker stderr is suppressed because runtime exception dumps may contain settings. Reserve stdin and stdout for supervision. Call `apps.stop()` to drain all pools.

**Trust boundary.** The supervisor retains every configuration. Only use trusted scripts and administrator-controlled paths. Each child loads its own files, TLS material and module before lockdown. On Linux the mandatory `preloaded` filter takes effect before the registration function runs. A missing filter prevents service. On Windows, [Job Objects](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects) limit resources. Production also requires the supervisor and its workers to run inside an AppContainer. File and network access depend on the grants made by the deployment owner. Use separate supervisors under distinct OS accounts with separate file permissions for mutually untrusted applications.

A handler can still disclose anything its own worker holds. Enforce authorization on each route and give each application only the credentials it needs. Browsers [share cookies across ports on the same host](https://www.rfc-editor.org/rfc/rfc6265#section-8.5). Use separate hostnames and host-only cookies for separate browser sessions.

### File access and process containment

If a worker only needs a known set of local files, open them during setup and use the Linux `preloaded` policy. The worker can read the files when a request arrives without opening other paths. The [worker example](examples/04-workers/workers.nut) and [systemd example](examples/04-workers/squeeze.service) use this pattern for `/message`.

```nut
local app=S.StandaloneServer().allow_loopback()
local message=app.open_file("/srv/site/message.txt",4096)
app.get("/message",{public=true,bodyBytes=0},async function(req,res) {
    local content=await message.read()
    res.text(content)
})
// In a supervised worker, call S.worker(app) after registering routes.
// Configure linuxSandbox="preloaded" on its Linux supervisor.
```

For a binary attachment, register `app.open_download(path,maxBytes)` before listening and pass the returned handler to a GET route with `bodyBytes=0` and `downloadBytes=maxBytes`. Managed workers receive the same handler through a [streaming file entry](PRODUCTION.md#bounded-downloads). Use immutable files and recycle workers on replacement.

Register `app.open_file(path,maxBytes)` before listening. Use a trusted, ordinary local file in an administrator-controlled directory. The maximum must be a positive integer within `responseBytes`. A missing, oversized, nonregular or detected symbolic-link target fails registration. Never derive this path from an HTTP request. The checks cannot secure a directory that untrusted users can change during startup.

Each registration holds one read handle per worker. A call to `read()` starts at the beginning, shares a pending asynchronous read with concurrent callers and returns a binary-safe string. Growth beyond the cap or a read failure returns HTTP 503 through the normal handler error path. There is no retry by pathname. Shutdown releases the handles. For immutable bytes use `S.asset` instead.

In-place changes can be visible on the next read, including partial edits. On Linux, [replacing the path](https://man7.org/linux/man-pages/man2/open.2.html) leaves an existing worker attached to its original file. Restart or recycle workers after deploying a replacement. **Each new worker opens the configured path again.** On Windows an open file can also affect replacement. The reader works on both platforms. Only the Linux `preloaded` filter prevents unrelated opens process-wide.

Build the optional [libseccomp binding](native/guard.cpp) on Linux arm64 or x86-64 with a C++17 compiler, pkg-config, GLib development headers, GObject Introspection tools and libseccomp development headers. On Ubuntu the latter package is `libseccomp-dev`.

```sh
make guard
./tools/run-sqgi examples/04-workers/workers.nut 8080 preloaded
```

| Policy | File access after initialization | New processes and network sockets |
|---|---|---|
| Omit `linuxSandbox` | Ordinary service account permissions | Subject to OS policy and the Windows worker job |
| `linuxSandbox="read-only"` | Ordinary read-only opens, directory reads and metadata. File creation, write opens, truncation and removal are denied. | Denied |
| `linuxSandbox="preloaded"` | No new file opens. Use preopened handles or data already in memory. | Denied |

Both Linux policies permit GLib threads and use of existing handles, including accepting clients on the existing listener. They deny starting new executables and opening outbound connections. Use the ordinary profile for applications that need new database connections, writable SQLite files, uploads or external APIs. The filter cannot distinguish directories by pathname. **Read-only grants reads everywhere the account can read**, including private files. Limit visibility separately with account permissions and service isolation. An application can still disclose data in requests, responses, memory, open files or existing connections. The policy does not enforce per-user authorization or distinguish public data from private data in a response.

The worker installs the [seccomp filter](https://man7.org/linux/man-pages/man2/seccomp.2.html) across its threads after loading the app, listener and TLS configuration and before sending its first heartbeat. A requested but unavailable filter prevents that worker from serving. Workers start in interpreter mode. For a single-process server, start with `SQGI_JIT=0`, construct all listeners first and call `S.lockdown("read-only")` immediately before `app.run()`. This applies irreversibly to the entire process. Do not call it in a supervisor. Stop startup on any error. SQGI still uses libffi callback trampolines, so the allowlist permits private anonymous executable memory for those callbacks. This is process containment, with no guarantee against code execution inside the VM.

The optional [systemd example](examples/04-workers/squeeze.service) assumes an administrator-owned install under `/opt/squeeze` and a system-wide SQGI. It adds a dynamic unprivileged account, home directory isolation, a read-only system filesystem and a private temporary directory. Adapt paths to the host before using it. The unit serves the loopback example and is not installed automatically.

## Test

[Security regression coverage](SECURITY-REGRESSIONS.md) relates ten historical CVEs to Squeeze’s tests and documents which properties still depend on applications, deployed intermediaries and native libraries.

The core suite needs SQGI, Python 3, OpenSSL and a GIO TLS backend. It starts fresh loopback servers on ephemeral ports with temporary certificates. No external service or private key is required. The runner detects Linux `prlimit` and locally built Windows worker modules. Pass `--workers` to require [listener recovery](tests/unit/workers.nut) and [pool lifecycle](tests/pool.nut) checks. Linux also runs [kernel limit and signal tests](tests/workers.py).

```sh
python tests/run.py
python tests/run.py --workers
```

Run `make check-guard` to test both policies in disposable processes. Use `python tests/run.py --sandbox read-only --http3` or `--sandbox preloaded` to include sandboxed loopback servers and worker lifecycle checks after building the required modules. Omit `--http3` for HTTP/1, HTTPS and WebSockets alone.

The Linux wrapper `./tests/run.sh` runs the same Python entry point. With the relevant dependencies installed, use `python tests/run.py --http2` or `--http3` on either platform. The ELF and sanitizer scripts are Linux-specific.

Run `python3 tests/browser.py` for a separate Chromium smoke test. It uses a temporary profile and two loopback origins to check a CSP-controlled page, a CORS preflight and an origin-checked POST. Set `CHROMIUM` to an executable path if needed.

To exercise the native field validator and independent HTTP/2 and HTTP/3 clients, build the desired backend first. Use `--http2` after an HTTP/2-only build.

```sh
python3 -m venv .venv
. .venv/bin/activate
python3 -m pip install -r tests/requirements.txt
make check-deps QUICHE=/absolute/path/to/quiche
./tests/run.sh --http3
```

`make check-deps` reports GIO and nghttp2 versions, runs `pip check` and verifies the pinned Python clients. Supplying `QUICHE` also checks the packaged Cargo.lock digest and the version reported by the trusted local library. The source build verifies both the crate and its lockfile against [the pins](tools/quiche.env). Review and update both digests with each quiche upgrade, then rerun the protocol suites. These checks establish version consistency only.

The HTTP/3 tests use the pinned aioquic client to verify hybrid key exchange and classical fallback. To check the TCP path separately after building the bridge, run the following with pyOpenSSL supporting `Connection.get_group_name()` (tested with 26.5.1).

```sh
GI_TYPELIB_PATH="$PWD/build" LD_LIBRARY_PATH="$PWD/build" python3 tests/tls_groups.py
```

The check reports the TLS 1.3 group negotiated by an OpenSSL client with its default group preferences for HTTP/1.1 and HTTP/2 on loopback. Set `SQUEEZE_REQUIRE_HYBRID=1` to fail this test unless both select X25519MLKEM768. This check describes one client and backend pairing. It does not change listener policy.

Set `SQUEEZE_LONG=1` to test all four-request combinations of eight HTTP/1.1 operations, both coalesced and split across reads. This also runs 16 successive batches of eight streams on each HTTP/2 and HTTP/3 connection. The default run uses three-request combinations and three batches.

```sh
SQUEEZE_LONG=1 ./tests/run.sh --http3
./tests/native.sh --sanitize
QUICHE=/absolute/path/to/quiche ./tests/sanitize-modern.sh
```

The native test runner checks the ELF module for a non-executable stack, RELRO and immediate binding using `readelf`. The default Linux build also enables stack and format checks, fortified libc calls and libstdc++ assertions.

- `tests/native.sh --sanitize` builds standalone field and HTTP/2 session tests with AddressSanitizer and UndefinedBehaviorSanitizer.
- `tests/sanitize-modern.sh` uses GCC and a temporary instrumented copy of the C++ bridge in the SQGI loopback tests. Supply `QUICHE` to cover the HTTP/3 adapter, or omit it for HTTP/2 alone. The script refreshes the normal build for the chosen protocol set. Leak checking is disabled for the interpreter process. The SQGI runtime and third-party libraries, including quiche, are outside the compiler instrumentation.

The runner executes the original [Squirrel cases](tests/unit.nut) and the following deterministic suites. Run one directly with, for example, `sqgi tests/unit/stream.nut`. Counts include individual inputs to parameterized checks. Most come from exhaustive Unicode coverage.

| Suite | Coverage |
|---|---|
| [Application configuration](tests/unit/applications.nut) and [live pools](tests/applications.nut) | Startup record bounds, private settings, separate listeners and files, independent restart and shutdown |
| [Authorization](tests/unit/access.nut) and [schemas](tests/unit/schema.nut) | Permission and ownership checks, revoked access, WebSocket close behavior, nested JSON contracts and response field selection |
| [Protocol](tests/unit/protocol.nut) | Lengths, header rules, host syntax, percent encoding, limits and response status codes |
| [Content](tests/unit/content.nut) | Binary ranges, conditional requests, gzip quality weights, dates and representation-specific ETags |
| [Text](tests/unit/text.nut) | Every Unicode code point, every one- and two-byte string, invalid continuations and frame lengths |
| [Downloads](tests/unit/downloads.nut) | Binary contracts, range and HEAD semantics, concurrent file offsets and cleanup after interrupted writes |
| [Streams](tests/unit/stream.nut) | Every single split and truncation of representative requests, pipelining, short writes and streaming responses |
| [Routing](tests/unit/routing.nut) | Route order, slash handling, HEAD fallback, method combinations, async hooks and handler cleanup |
| [WebSockets](tests/unit/websocket.nut) | Origin and subprotocol policy, fragmented messages, interleaved control frames and close handling |
| [Admission](tests/unit/admission.nut) | TLS versions, listener policy, concurrent work, peer isolation and slot recovery |
| [Policy](tests/unit/policy.nut) | TLS and WebSocket settings, host allowlists, early rejection before body reads or 100 Continue |
| [Browser policy](tests/unit/security.nut) | Framing and CSP, HSTS, origin matching, preflights, Vary, cookie attributes, prefixes and rejection before body reads |
| [Response privacy](tests/unit/privacy.nut) | Cache eligibility, Vary keys, asset revalidation, cookie enforcement, cross-origin isolation and error handling |
| [Defensive policies](tests/unit/defenses.nut) | JSON boundaries, early route checks, task quotas, byte accounting and event privacy |
| [Rate limits](tests/unit/ratelimit.nut) | Token refill boundaries, expiry, address identity, atomic admission, counters, Retry-After and early rejection |
| [Body budgets](tests/unit/budgets.nut) | Shared capacity at every remaining byte count, chunk boundaries, premature EOF, cancellation and interrupted output |
| [Interleavings](tests/unit/interleavings.nut) | 576 start, finish and cancellation schedules across peers with simultaneous upload, handler and producer work |
| [Isolation](tests/unit/isolation.nut) | Per-IP and server-wide reservations, slow writers, immutable response framing, callback deadlines and idle shutdown |
| [Lifecycle](tests/unit/lifecycle.nut) | Interrupted writes at every response byte, late read completions, cancelled handlers and shutdown |
| [Pipelines](tests/unit/pipeline.nut) | Byte-for-byte transcripts including HEAD, 100 Continue, fixed and chunked bodies, early responses and request limits |
| [Multiplexed handlers](tests/unit/mux.nut) | All completion orders and success/failure combinations for four pending handlers, capacity recovery, deadlines and producer lifetime |

[Loopback tests](tests/integration.py) cover HTTP/1.x, TLS, WS/WSS, deadlines, concurrency, shutdown and boundary sizes. [Native checks](tests/codec.cpp) cover the field boundary and all permutations of the four required pseudo-fields. [Multiplexing tests](tests/modern.py) verify ALPN, fallback, QUIC, concurrent GET and HEAD streams, status codes, malformed paths and binary responses.

The [native session tests](tests/session.cpp) connect an in-memory nghttp2 client to Squeeze's C API. They vary transport chunk sizes and stream windows, reply out of order, cancel before and after ticket delivery, and verify that completed streams release their request data. Pairs of independent sessions share a pool to test handoff, reset, response admission and cleanup.

## Measure performance

Run `python3 tools/benchmark.py --micro` with SQGI on your path. The fixture starts a single server on an ephemeral loopback port. A Python client reuses an HTTP/1.1 connection and checks the status and body of each response. It measures a small GET, a schema-checked JSON POST, the last of 256 literal resources, a path with a parameter and a 1 MiB binary stream in 32 KiB chunks.

To compare against a previous revision, pass the directory containing its `squeeze.nut` and `src/`. For example, from a POSIX shell you can use the revision before the routing and header optimizations.

```sh
mkdir -p build/bench-before
git archive cc478ac src squeeze.nut | tar -x -C build/bench-before
python3 tools/benchmark.py --baseline build/bench-before --micro --rounds 7 --count 500
```

The runner alternates the order of the two versions and reports median throughput after warmup. Each round uses `--count` requests per small endpoint and one download per 25 requests, with a minimum of five downloads. The optional microbenchmarks time parsing, serialization and route lookup separately. The runner defaults to `SQGI_JIT=0` and raises rate and keep-alive limits only inside the fixture. Results include client overhead and exclude TLS, concurrent clients and worker pools.

## Scope and limits

| Feature | Current behavior |
|---|---|
| HTTP/1.0 and 1.1 | Origin-form requests and OPTIONS *, fixed lengths, persistent 1.1 connections, ordered pipelining, 100-continue and chunked bodies. HTTP/1.0 closes after each response. |
| HTTP/2 | Direct TLS ALPN via nghttp2. No cleartext h2c. |
| HTTP/3 | Direct QUIC via quiche. No connection migration, 0-RTT or WebTransport. |
| WebSockets | HTTP/1.1 Upgrade over TCP or TLS. Text, binary, fragmented messages, ping/pong and close. No compression or extended CONNECT over HTTP/2 or HTTP/3. |
| Streaming | Known-length and open-ended producers stream with backpressure across HTTP versions. All request bodies are buffered. |
| HTTP syntax | Conservative subset. Rejects non-ASCII fields, ambiguous framing, most duplicate fields, trailers, chunk extensions, encoded path separators and dot segments. No forward proxy or CONNECT tunnels. |
| TLS | One certificate per listener. No automatic renewal, SNI certificate selection, hot reload or client-certificate policy. |
| Applications | One SQGI VM and GLib loop per process. Optional Linux and Windows TCP worker supervisor. No built-in session store or multipart parser. |

See [operating limits](LIMITS.md) before choosing deployment settings.

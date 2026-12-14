# Reverse proxy by subdomain

Use one HTTPS listener to put several local HTTP services behind the same IP address. Each service owns its entire URL space, including `/`. Squeeze selects the service by the hostname on **each request**, including HTTP/2 requests that share a connection.

| Browser URL | Local destination |
|---|---|
| `https://logs.example.com/events?limit=10` | `http://127.0.0.1:8081/events?limit=10` |
| `https://cloud.example.com/events?limit=10` | `http://127.0.0.1:8082/events?limit=10` |

To install a system service, use [the Squirrel configuration guide](service.md). It supports per-site SNI certificates, transactional reloads and supervised workers. The walkthrough below embeds the proxy directly.

## Try it without changing DNS

Install [SQGI and Squeeze](../start/install.md) and a GIO TLS backend. The proxy uses GIO TCP sockets directly. This walkthrough also uses Node.js, OpenSSL and curl.

From the checkout, start [two sample Node.js services](../../examples/03-apps/proxy/backends.mjs) in one terminal. If your own HTTP services are already listening on ports 8081 and 8082, skip this command.

~~~sh
node examples/03-apps/proxy/backends.mjs
~~~

In another terminal, make a disposable certificate covering both names and run the proxy on loopback port 8443.

~~~sh
mkdir -p build/proxy
openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
  -subj /CN=logs.example.com \
  -addext 'subjectAltName=DNS:logs.example.com,DNS:cloud.example.com' \
  -keyout build/proxy/key.pem -out build/proxy/cert.pem
sqgi examples/03-apps/proxy/server.nut build/proxy/cert.pem build/proxy/key.pem
~~~

Use curl's per-request DNS override in a third terminal. Both connections go to the same listener. Curl checks the certificate against the hostname in each URL.

~~~sh
curl --noproxy '*' --cacert build/proxy/cert.pem --resolve logs.example.com:8443:127.0.0.1 \
  'https://logs.example.com:8443/events?limit=10'
curl --noproxy '*' --cacert build/proxy/cert.pem --resolve cloud.example.com:8443:127.0.0.1 \
  'https://cloud.example.com:8443/events?limit=10'
~~~

Expect the first JSON response to identify `logs` on 8081 and the second to identify `cloud` on 8082. The path and query are the same. Stop both processes with Ctrl+C.

[examples/03-apps/proxy/server.nut](../../examples/03-apps/proxy/server.nut)

## Configure your own front end

Point both DNS names at the machine running Squeeze. For a private deployment use the address reachable by your VPN clients. Arrange a trusted certificate covering both names. One certificate with both names or a matching wildcard certificate works. This direct listener uses a single certificate. For multiple certificates or rotation without restart, use the [Ubuntu service](operations.md#add-a-site-or-rotate-keys).

Keep the backends on loopback. Replace the example names, bind address and file paths below. The service account needs permission to bind the chosen port.

~~~squirrel
local S = import("squeeze.nut")
local proxy = S.ReverseProxy()
proxy.proxy_host("logs.example.com", "http://127.0.0.1:8081", { public = true })
proxy.proxy_host("cloud.example.com", "http://127.0.0.1:8082", { public = true })

proxy.listen_https(443, {
    certificate = "/etc/squeeze/fullchain.pem",
    private_key = "/etc/squeeze/key.pem"
}, "192.0.2.10")
proxy.run()
~~~

**Access is explicit.** With `public = true`, anyone who can reach that hostname can send requests to the backend. The backend can still require its own login. To check access at the proxy, register a [provider](../guides/access.md) with `proxy.authenticate(provider)` and set `authenticated = true` on the mapping. You can also require `permissions` or an `authorize` check. The proxy forwards the original Cookie and Authorization fields to the selected service. Use separate host-only cookies for different apps.

## Proxy API

- `S.ReverseProxy(limits = {}, rates = {}, security = {})` creates a standalone front end. It uses the [server limits](../../LIMITS.md), [rate limits](../reference/rates.md) and [browser policy](../reference/browser.md). It runs in its own process outside managed worker containment. Run it under a dedicated service account.
- `proxy.proxy_host(name, url, options)` registers an exact hostname without a port. The upstream URL must use HTTP, an explicit port and `127.0.0.1`, `localhost` (mapped to IPv4 loopback) or `[::1]`. Omit the trailing slash. By default each request opens an asynchronous GIO TCP connection and closes it after the response. Pass a list of origins for round robin and set `pool` to retain idle connections. See [per-site controls](service.md#share-policy-between-sites). Client connections can carry multiple requests. Duplicate names are rejected case-insensitively. No wildcard routes or default backend are used.
- `options` must include one access declaration. Use `bodyBytes` and `handlerMs` to tighten the server limits per service. `proxy.rate_limit(method, path, policy)` shares the path rule across hosts.
- `proxy.listen_https(port, options, host = "127.0.0.1")` accepts the [TLS listener options](tls.md#listener-options). Register hosts before starting the single listener. On 443 both the bare name and the explicit `:443` form are valid. Other ports require the port in the authority. Unknown authorities return 421.
- `proxy.run()` starts the event loop. `proxy.stop()` initiates graceful shutdown.

## Check compatibility before switching traffic

- **HTTP** — GET, HEAD, POST, PUT, PATCH, DELETE and OPTIONS are supported. Clients can use [HTTP/2](tls.md#http2-and-http3) with the optional SqMux binding. Backends use plain HTTP on loopback. Enable HTTP/1.1 WebSocket upgrades with `webSockets = true`. CONNECT tunnels and upstream TLS are unsupported.
- **Bodies** — Requests are buffered up to `bodyBytes` (1 MiB by default). The proxy streams fixed-length, chunked and close-delimited responses with backpressure. It consumes upstream chunk extensions and trailers locally. The `chunks` limit applies to chunked responses. Check `writeMs` for large downloads and long-lived responses. The default is 30 seconds. The proxy requests identity encoding unless gzip forwarding is enabled.
- **Headers** — Public sites preserve Host by default. A site named `localhost` defaults to `preserveHost = false` so that an app started by `squeeze run` sees its own listener address. Set this option explicitly for a backend that checks its local host and port. It also maps a matching browser Origin to the local HTTP origin. The original public authority remains available in X-Forwarded-Host. The proxy builds X-Forwarded-Host, X-Forwarded-Port, X-Forwarded-Proto and X-Forwarded-For itself. It drops incoming forwarding fields, connection-specific fields and request fields with underscores. It rewrites absolute Location and Content-Location URLs pointing to the configured local origin. It does not follow redirects or rewrite response bodies.
- **Browser behaviour** — Squeeze's same-origin check applies to writes by default. API clients must supply a matching Origin. The proxy keeps backend browser headers and supplies missing Squeeze defaults. Each Set-Cookie gets Secure. Domain cookies are rejected. Repeated response headers other than Set-Cookie are unsupported.
- **Failures** — An unavailable backend returns 502. The proxy reserves the last tenth of `handlerMs` to return 504 if the upstream response headers have not arrived. A failure after streaming starts can interrupt the transfer. With multiple origins, failover happens only before writing the request.

Test real login flows, redirects, uploads and downloads on a separate listener before moving an existing service. Run `python3 tests/proxy.py` for the isolated integration checks or `python3 tests/run.py --proxy --http2` with the [HTTP/2 test dependencies](../contributing/testing.md#protocol-tests).

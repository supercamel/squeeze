# Run Squeeze on Ubuntu

Put several local services behind a single HTTPS port. The Ubuntu package includes a private SQGI runtime, the static checker, the configuration evaluator, HTTP/2, managed workers and a systemd unit. It needs no compiler on the target host. The backends can be written in any language.

For an app created with `squeeze new`, follow [deploy on Ubuntu](../start/project.md#deploy-on-ubuntu). The steps below connect existing HTTP servers.

## Try it on loopback

First [install from the signed APT repository](apt.md) on Ubuntu 24.04 for amd64 or arm64. Alternatively, install a [locally built package](#build-the-package). A fresh installation leaves the service disabled.

Start an HTTP app on `127.0.0.1:8081`. For a quick test in an empty directory, run the following commands and leave that terminal open.

~~~sh
echo 'return function(app) { app.get("/", {public=true}, @(req) "Hello from Squeeze!") }' > site.nut
squeeze run site.nut --port 8081
~~~

In another terminal, accept the wizard defaults and check the response.

~~~sh
sudo squeeze init
sudo squeeze enable
sudo squeeze sites
curl --noproxy '*' --cacert /etc/squeeze/fullchain.pem https://localhost:8443/
~~~

Press Enter at each prompt for a private trial. You get one `localhost` site, a loopback listener on 8443 and a self-signed certificate valid for seven days. The wizard shows the script before saving it to `/etc/squeeze/server.nut`. It never overwrites existing files. Run `sudo squeeze disable` to stop the service and turn off startup and renewal. Edit the script to change an existing installation.

Choose **vpn** to listen on all IPv4 interfaces and allow only a source network such as `10.8.0.0/24` at each site. Use a certificate file or [DNS validation](operations.md#automatic-certificates-with-dns-validation). Choose **public** for a domain you control. Public sites are reachable by anyone who can connect. The backend handles login.

## Install and try two sites

Use a disposable Ubuntu 24.04 machine for this walkthrough. Both names are examples. The test uses local DNS overrides and a disposable certificate. Leave an existing web server on its current ports until you have [tested the migration](operations.md#move-from-apache).

This is a separate walkthrough for a fresh machine. Use the noninteractive option to create the two-site example. The command also defaults to this mode when standard input is not a terminal.

~~~sh
sudo apt install ./squeeze_0.6.0_$(dpkg --print-architecture).deb
squeeze version
sudo squeeze init --non-interactive
squeeze sites --pending
~~~

`init` creates `/etc/squeeze/server.nut` exactly once.

[examples/service/server.nut](../../examples/service/server.nut)

The example listens on all IPv4 interfaces. Both mappings are **public to anyone who can reach the listener**. Each backend remains responsible for its login. For a local trial edit `bind` to `"127.0.0.1"` before starting. For a VPN, use the server's VPN address and the [access policy](#share-policy-between-sites) below.

Use your existing HTTP backends on loopback ports 8081 and 8082. If those ports are free, the package includes an optional Node.js example. With Node.js installed, run this in a separate terminal.

~~~sh
node /usr/share/doc/squeeze/backends.mjs
~~~

On a fresh trial machine create a test certificate. These commands write new files. Keep existing certificates and keys separate.

~~~sh
cd /etc/squeeze
sudo openssl req -x509 -newkey rsa:2048 -nodes -days 2 \
  -subj /CN=logs.example.com \
  -addext 'subjectAltName=DNS:logs.example.com,DNS:cloud.example.com' \
  -keyout privkey.pem -out fullchain.pem
sudo chgrp squeeze privkey.pem
sudo chmod 0640 privkey.pem
sudo -u squeeze squeeze check
sudo -u squeeze squeeze doctor
sudo squeeze enable
squeeze status
~~~

Check both routes with TLS hostname verification enabled.

~~~sh
curl --noproxy '*' --cacert fullchain.pem --resolve logs.example.com:443:127.0.0.1 https://logs.example.com/
curl --noproxy '*' --cacert fullchain.pem --resolve cloud.example.com:443:127.0.0.1 https://cloud.example.com/
~~~

The Node example returns JSON identifying `logs` on 8081 and `cloud` on 8082. See [operations](operations.md) for the next site, certificate rotation, upgrades and rollback.

## Write a service script

The shortest version uses the listener defaults of `0.0.0.0:443`, HTTP/2, TLS 1.2 or newer, and `fullchain.pem` and `privkey.pem` alongside the script.

~~~squirrel
return function(server) {
    server.proxy("logs.example.com", "http://localhost:8081")
    server.proxy("cloud.example.com", "http://localhost:8082")
}
~~~

`server.https(port, options)` can override the defaults. Set `minTls = "1.3"` or `http2 = false` there. Add `server.redirectHttp(80)` for permanent HTTPS redirects of GET and HEAD. Unknown authorities are rejected. Other methods need HTTPS directly. Only enable the redirect when port 80 is available.

### Automatic HTTPS for public names

Replace the example names and contact with your own. Point both names at the host and make TCP ports 80 and 443 available before enabling. Running `sudo squeeze enable` with this script authorises Certbot to accept the CA subscriber agreement and request certificates.

~~~squirrel
return function(server) {
    server.acme("admin@example.com")
    server.proxy("logs.example.com", "http://localhost:8081")
    server.proxy("cloud.example.com", "http://localhost:8082")
}
~~~

One `server.acme(email)` declaration enables HTTP-01 for each site without its own named certificate or DNS registration. Squeeze uses port 80 for validation and HTTPS redirects. The first request for a certificate uses Certbot's standalone listener. While Squeeze owns port 80, it serves the temporary validation files itself, including for newly staged names. The [service commands](operations.md#inspect-the-running-service) arrange issuance and enable a twice-daily renewal timer. Running `check`, `doctor` or `config --dump` alone never requests certificates.

### Select an application profile

The third argument to `server.proxy` accepts a preset and individual overrides. Start without a profile for a conventional app, then opt into the behavior it needs.

~~~squirrel
server.proxy("logs.example.com", "http://localhost:8081", { profile = "realtime", pool = 4 })
~~~

| Profile | Behavior | Check with your app |
|---|---|---|
| Omitted | 1 MiB body limit, host-only Secure cookies, same-origin protection | Login, form submission and logout |
| `web` | Allow negotiated gzip and keep up to two idle upstream connections | Verify cookies and redirects use the public hostname |
| `realtime` | WebSockets, two idle connections and TCP health checks every ten seconds | Use HTTP/1.1 and a matching Origin for upgrades |
| `api` | Strip cookies in both directions and keep two idle connections | Cookie-free requests with a Bearer header can omit Origin. The backend must authenticate the token. Browser requests still undergo origin checks |
| `uploads` | Raise the body limit to 8 MiB with a 30-second handler deadline | Check the backend limit and test representative uploads |

The API profile requires `cookies = false`. Other explicit options override the preset. Inspect the expanded options with `squeeze config --dump`. The service caps individual bodies and concurrent request bytes per IP at 8 MiB, with 16 MiB shared across the listener.

### Share policy between sites

~~~squirrel
return function(server) {
    local vpn = {
        allow = ["10.8.0.0/24"],
        rates = { requestsPerIp = { rate = 20, burst = 40 } },
        bodyBytes = 262144,
        handlerMs = 5000,
        pool = 2
    }
    foreach (name, port in { logs = 8081, cloud = 8082 })
        server.proxy(name + ".example.com", "http://localhost:" + port, vpn)
    server.include("sites/blog.nut")
}
~~~

Includes use the same `return function(server)` convention and resolve from the directory containing the main script. Include each file once. A separate process evaluates the script with a restricted root table, no general imports, file APIs or environment access. It accepts regular `.nut` files beneath that directory, rejects symlinks and parent components, and limits the run to 64 sources, 512 KiB of input, 512 registrations, 256 KiB of output, two CPU seconds, four wall seconds and 512 MiB of address space. The service validates the resulting records before opening listeners. Keep all configuration, content and application deployment paths under trusted ownership.

| Proxy option | Effect |
|---|---|
| `allow` | List of permitted source CIDRs. Uses the TCP peer address. Omit to allow all peers |
| `rates` | Additional [request limits](../reference/rates.md) for this site. Supports `requests`, `requestsPerIp`, `maxPeers` and `idleMs` |
| `bodyBytes`, `handlerMs` | Set the upload and handler limits within the service caps of 8 MiB and 30 seconds |
| `security` | [Browser policy](../reference/browser.md) including CSP, HSTS, CORS and trusted CSRF origins. The proxy fills missing browser headers |
| `cookies = false` | Strip both request cookies and upstream Set-Cookie fields. Default forwarding enforces host-only Secure cookies |
| `compression = true` | Permit upstream gzip when offered by the client. Static sites precompress assets at load time |
| `webSockets = true` | Forward HTTP/1.1 WebSocket upgrades with a matching Origin, bounded frames and no extensions |
| `healthMs` | Probe each origin over TCP every 1,000–3,600,000 ms. Up to eight probes run concurrently. Inspect results in `/run/squeeze/metrics.json` |
| `pool` | Retain up to 0–8 idle connections per backend for five seconds, up to 128 across the process. Default 0. Reuse requires a complete length-delimited reply |

During bursts, the proxy can pass a connection directly to the oldest waiting request for that backend. This starts after a full idle pool has forced the proxy to discard a reusable connection. If the pool runs empty, up to `pool` requests can wait on a two-millisecond timer before dialing. A timeout ends this behavior until the next overflow. Requests with `handlerMs` below 20 skip the wait. The original deadline still covers the whole exchange.

Pass an array of up to eight loopback HTTP origins for round-robin routing. The proxy tries the next origin on a failed connection and skips failed peers for two seconds. It never retries after sending the request. `doctor` checks TCP reachability of each origin separately.

~~~squirrel
server.proxy("logs.example.com", ["http://localhost:8081", "http://localhost:8083"], { pool = 2 })
~~~

### Add static files and Squirrel applications

The following registrations can live in `sites/blog.nut`. Provide a matching certificate for each additional name.

~~~squirrel
return function(server) {
    server.static_site("www.example.com", "/srv/www", { compression = true })
    server.application("app.example.com", "/srv/app/site.squeeze")
}
~~~

Use a dedicated public directory. Squeeze snapshots up to 32 MiB and 2,048 entries across static sites, with up to eight subdirectory levels and 4 MiB per file. It serves HTML, CSS, JavaScript, text, JSON, common image formats, WOFF2 and PDF. Hidden entries are skipped, symlinks are rejected and directory requests use `index.html`. Reload to update content.

Build a reviewed compact [registration module](../reference/cli.md#build-and-serve) with `squeeze build /srv/app/site.nut`. The service starts one supervised worker per manifest, checks the digest in both processes and waits for readiness. Its local HTTP hop uses a private ephemeral loopback port. Apply public access and browser policy at the front end. The worker receives a loopback Host and a rewritten same-origin header. Use a trusted single-tenant host for this arrangement.

## Build the package

Build on Ubuntu 24.04 for the target architecture with [SQGI](https://github.com/supercamel/sqgi) 0.3.17 installed from source, including `sqgicheck`, headers, `libsqgi.so.1` and the pkg-config file. From the Squeeze checkout run

~~~sh
sudo apt install build-essential pkg-config libglib2.0-dev libgirepository1.0-dev \
  gobject-introspection libnghttp2-dev libseccomp-dev libssl-dev
tools/build-ubuntu.sh
~~~

Copy the resulting `build/squeeze_0.6.0_*.deb` to the target machine. For development use `make service` and `./tools/squeeze start --config path/to/server.nut`. Use a loopback address and a high port to test as an ordinary user.

# HTTPS and protocols

Start with HTTPS on loopback. Then enable only the protocols you can build, test and support. A TCP listener uses GIO. A QUIC listener uses quiche and its own TLS implementation.

## Try HTTPS locally

Run these commands from the checkout on Linux with OpenSSL installed. Use these disposable credentials only for this example.

~~~sh
mkdir -p build/local
openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
  -subj /CN=localhost -addext 'subjectAltName=IP:127.0.0.1,DNS:localhost' \
  -keyout build/local/key.pem -out build/local/cert.pem
./tools/run-sqgi examples/02-http/server.nut 8443 build/local/cert.pem build/local/key.pem
~~~

In a second terminal trust this certificate for one request.

~~~sh
curl --cacert build/local/cert.pem https://127.0.0.1:8443/
~~~

Expect `Hello from Squeeze!`. Stop the example before reusing the port. On Windows use `sqgi` with an installed GIO TLS backend in place of the shell launcher.

## Listener options

Call `listen_https` after registering routes and [choosing hosts](../reference/servers.md#host-policy). The third argument is a numeric bind address and defaults to `127.0.0.1`.

~~~squirrel
local port = app.listen_https(8443, {
    certificate="build/local/cert.pem",
    private_key="build/local/key.pem",
    minTls="1.3",
    http2=true
})
app.run()
~~~

| Option | Meaning |
|---|---|
| `certificate` | Required PEM certificate chain path |
| `private_key` | Required matching PEM key path. Restrict access to the service account |
| `minTls` | `"1.2"` by default. `"1.3"` requires TLS 1.3 over TCP |
| `http2` | Default `false`. Enable HTTP/2 over TLS via ALPN |
| `http3` | Default `false`. Add a standalone QUIC listener on the same numeric UDP port |

A [managed application](workers.md#application-options) accepts the same options in `tls` except `http3`. Use one certificate per listener. Arrange renewal separately and restart to load a replacement. There is no built-in SNI certificate selection, hot reload or client certificate policy.

## HTTP/2 and HTTP/3

| Protocol | Transport | Implementation | Scope |
|---|---|---|---|
| HTTP/1.0 and 1.1 | TCP, optionally TLS | Squirrel and GIO | Includes HTTP/1.1 [WebSocket Upgrade](../guides/websockets.md) |
| HTTP/2 | TLS over TCP | SqMux and nghttp2 | ALPN with HTTP/1.1 fallback. No h2c |
| HTTP/3 | QUIC v1 over UDP | SqMux and quiche | TLS 1.3, standalone only |

With the [native build prerequisites](../start/install.md#native-builds) installed, run the HTTP/2 example.

~~~sh
make
./tools/run-sqgi examples/02-http/server.nut 8443 build/local/cert.pem build/local/key.pem h2
~~~

Use a curl build with HTTP/2 support. Check the first line of the response for `HTTP/2 200`. A successful request alone could indicate fallback.

~~~sh
curl -i --http2 --cacert build/local/cert.pem https://127.0.0.1:8443/
~~~

For HTTP/3, stop that server and rebuild with the pinned quiche dependency. The helper requires Rust, Cargo, libclang headers, CMake, Perl, curl and sha256sum. It verifies the source and lockfile against the project pins.

~~~sh
./tools/build-quiche.sh
./tools/run-sqgi examples/02-http/server.nut 8443 build/local/cert.pem build/local/key.pem h3
~~~

This example enables both HTTP/2 and HTTP/3 in `h3` mode. A missing requested binding or a failed UDP bind prevents startup. An `Alt-Svc` header advertises availability. With an HTTP/3-capable curl, request the UDP endpoint directly.

~~~sh
curl -i --http3-only --cacert build/local/cert.pem https://127.0.0.1:8443/
~~~

If the client lacks either protocol, use the [protocol test clients](../contributing/testing.md#protocol-tests). Check [operating limits](../../LIMITS.md) for stream, codec and connection budgets.

## Hybrid key exchange

The Linux launcher `tools/run-sqgi` sets process-wide GIO options through `tools/with-tls`. Running `sqgi` directly uses the host environment. Embedded GTK apps share that environment with other GIO users.

| `SQUEEZE_TLS` | Launcher behavior |
|---|---|
| `auto` | Prefer the local OpenSSL module when `build/gio` exists. Otherwise use system GIO |
| `system` | Leave backend selection to the host |
| `hybrid` | Require the project module and check the selected backend before HTTPS starts |

After building SqMux, follow the [Linux build prerequisites](https://github.com/supercamel/squeeze/blob/main/REFERENCE.md#hybrid-key-exchange-on-linux) and run the TCP negotiation checks.

~~~sh
python3 -m venv .venv
.venv/bin/python -m pip install -r tests/hybrid-requirements.txt
make hybrid
make check-hybrid
~~~

The tests check the negotiated group with a specific client. Set `SQUEEZE_REQUIRE_HYBRID=1` when running `tests/tls_groups.py` directly to require X25519MLKEM768 in that test. QUIC has its own preference list with X25519MLKEM768 first and classical fallback. Test it separately with `--http3`.

!!! warning "Check each deployment"
    A TLS version or backend name alone cannot establish which group a connection used. Classical clients remain supported. The local module embeds its own OpenSSL build. Track upstream fixes, rebuild, test and restart when updating it.

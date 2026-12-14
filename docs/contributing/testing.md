# Tests and benchmarks

Run from the repository root with SQGI on PATH. The basic suite uses Python 3, OpenSSL and a GIO TLS backend. It creates temporary credentials and local listeners. Use a regular user account for worker tests.

## Start small

~~~sh
sqgi tests/unit.nut
python3 tests/examples.py
python3 tests/cli.py
python3 tests/run.py
~~~

The first three commands are focused checks. The last runs the unit suites, integration, examples and CLI checks, and selects available worker tests. Read the output for skipped optional components. On Windows use `python` if that is the available interpreter.

| Area | Additional check | Requirements |
|---|---|---|
| [Ubuntu service](../deploy/service.md) | `make service` then `python3 tests/run.py --service --http2 --workers` | Linux, SQGI development files, OpenSSL, SqGuard, SqMux and the HTTP/2 clients |
| [Reverse proxy](../deploy/proxy.md) | `python3 tests/run.py --proxy` | GIO TCP sockets and TLS. Add `--http2` to exercise concurrent subdomains over one connection |
| Browser policy | `python3 tests/browser.py` | Chromium, optionally located via `CHROMIUM` |
| GTK4 embedding | `python3 tests/gtk4.py` | Desktop GTK4 and a [graphical display](../guides/gtk.md) |
| Worker pool | `python3 tests/run.py --workers` | Linux util-linux or Windows SqWin |
| Linux process filter | `python3 tests/run.py --sandbox preloaded` | SqGuard and libseccomp. Also accepts `read-only` |
| Managed CLI | `python3 tests/cli.py --managed` | Linux managed worker prerequisites |
| Native checks | `./tests/native.sh --sanitize` | Linux compiler, sanitizer runtime and native dependencies |

Use the [regression index](../../SECURITY-REGRESSIONS.md) to find a test for a specific invariant. Add a small deterministic case to the relevant unit suite, then exercise the public behavior through the appropriate client.

## Disposable Ubuntu VM

On a clean Ubuntu 24.04 QEMU guest, install the package, use `sudo squeeze init --non-interactive` and configure the [disposable test certificate](../deploy/service.md#install-and-try-two-sites). Leave the generated script unchanged. Enable the service and keep ports 8081 and 8082 free. Run `sudo python3 tests/ubuntu-service.py --disposable-vm` in that guest before and after reboot. This test temporarily replaces the example script and rotates test certificates. It reports the boot ID, checks both names on 443, adds a third during an active request, verifies a rejected reload and tests backend diagnostics. Keep it off production machines.

## Protocol tests

Build [SqMux](../deploy/tls.md#http2-and-http3) for the desired protocols first. Use a virtual environment for the pinned independent clients.

~~~sh
python3 -m venv .venv
. .venv/bin/activate
python3 -m pip install -r tests/requirements.txt
make check-deps
python3 tests/run.py --http2
~~~

For a quiche build, replace `--http2` with `--http3` to cover both protocols. Supplying `QUICHE=/absolute/path/to/quiche` to `make check-deps` also checks the pinned dependency. See [hybrid key exchange](../deploy/tls.md#hybrid-key-exchange) for the separate TCP group check.

Set `SQUEEZE_LONG=1` to increase the HTTP/1.1 sequence length from three to four operations and exercise 16 batches of multiplexed streams per connection.

~~~sh
SQUEEZE_LONG=1 python3 tests/run.py --http3
~~~

## Compare performance

~~~sh
python3 tools/benchmark.py --micro
~~~

The loopback benchmark checks response status and body on a reused HTTP/1.1 connection. It measures a small GET, schema-checked POST, literal and parameterized routes and a 1 MiB download. Microbenchmarks also time parsing, serialization and route lookup.

To compare two source trees, point `--baseline` at a separate checkout of the version to compare. Keep the machine, interpreter and environment the same for both.

~~~sh
python3 tools/benchmark.py --baseline ../squeeze-baseline --micro --rounds 7 --count 500
~~~

The runner alternates versions and reports medians after warmup. It defaults to `SQGI_JIT=0` and raises some limits in the fixture. Results include Python client time. Measure TLS, concurrent clients, process pools and application workloads separately.

## Installed packages

Run `python tests/installed.py PREFIX` against an installation containing both SQGI and Squeeze. Use the directory containing `bin` and `share` as `PREFIX`. The test copies the packaged examples to a temporary folder, exercises the launcher, verifies the build digest and checks that the embedded timer keeps running while serving requests.

On Windows add `--package` to build a distribution from the current Ooblerg catalog and run it with the installed interpreter removed from PATH. The **Installed Windows package** workflow runs this check against the published catalog on demand.

### Certificate automation and APT

Run `tests/apt.sh build/squeeze_$(cat VERSION)_$(dpkg --print-architecture).deb` to test the [local archive](../deploy/apt.md) without configuring a system source.

In the same disposable guest with an unmodified example and no ACME state, run `sudo bash tests/ubuntu-acme.sh --disposable-vm`. The test temporarily replaces the certificate job through a systemd override. A local issuer creates test certificates and fetches staged HTTP-01 proofs over loopback. The script checks redirects and rotation and restores the original example. It never needs public DNS or a CA account.

### HTTPS endurance test

On Linux, after building the service, run

~~~sh
python3 tools/service-soak.py --seconds 1800 --clients 4 --rate 40 --reload 30 >soak.jsonl
~~~

The harness creates two temporary loopback origins, a TLS listener and a test certificate. It checks every response against its intended hostname, reuses connections and alternates successful and deliberately invalid reloads. JSON lines record resident memory and file descriptors every five seconds, followed by throughput, latency percentiles, failures and exit status. The run fails on mismatched replies, an unexpected reload result, an unclean stop or less than 90% of the chosen rate. Use `--burst` to start clients together and exercise admission limits. More than four simultaneous handshakes or response producers from one IP can trigger refusals, which the test counts as errors. Use `--cli /usr/bin/squeeze` to test an installed package. Compare runs under similar load. Measure deployment capacity separately with representative traffic.

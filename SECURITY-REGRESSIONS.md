# Lessons from HTTP server and framework incidents

These ten CVEs were selected for reported impact and relevance to Squeeze’s design. The order reflects engineering priorities for this project. The advisories describe other implementations. Each row names a property we can check locally and a limit on what the evidence establishes.

## Availability and request boundaries

| Incident | Local evidence | Remaining responsibility |
|---|---|---|
| [HTTP/2 Rapid Reset, CVE-2023-44487](https://cloud.google.com/blog/products/identity-security/google-cloud-mitigated-largest-ddos-attack-peaking-above-398-million-rps) affected providers at exceptional scale. Google reported a peak of 398 million requests per second. | [Loopback tests](tests/modern.py) check cancellation of a handler, cleanup of a partially received upload and continued service on sibling streams. [Scheduling tests](tests/unit/interleavings.nut) track byte and task ownership during cancellation. | Concurrent stream limits bound simultaneous work. They cannot establish a bound on CPU spent processing successive cancellations. These tests make no volumetric DDoS claim. |
| [nghttp2, CVE-2024-28182](https://github.com/nghttp2/nghttp2/security/advisories/GHSA-x6x3-gv8h-m57q) concerned CPU use while processing HTTP/2 headers. | [Native tests](tests/session.cpp) exercise the bridge’s field and buffering limits. | The decoder performs work before delivering fields to the bridge. Keep the actual nghttp2 package updated, including any copies shipped inside a package. [Ubuntu tracks its fixes separately](https://ubuntu.com/security/CVE-2024-28182). |
| [Node.js, CVE-2022-32213](https://nodejs.org/en/blog/vulnerability/july-2022-security-releases) concerned HTTP message framing and request smuggling. | [Protocol tests](tests/unit/protocol.nut) check field and length handling. [Pipeline tests](tests/unit/pipeline.nut) compare complete responses for split and coalesced messages. | Squeeze supports a conservative HTTP/1 subset. Agreement with any separately deployed proxy requires testing that combination. |
| [Apache HTTP Server, CVE-2021-41773 and CVE-2021-42013](https://httpd.apache.org/security/vulnerabilities_24.html#CVE-2021-42013) illustrate how a path normalization fix can be incomplete. | [Target parsing](tests/unit/protocol.nut) and [routing](tests/unit/routing.nut) check segment and encoding rules. The fixed asset helper takes content supplied by the application. | Application code that resolves paths on disk must enforce its own filesystem boundaries. URL checks cannot establish filesystem containment. |

## Application and transport boundaries

| Incident | Local evidence | Remaining responsibility |
|---|---|---|
| [Next.js, CVE-2025-29927](https://nextjs.org/blog/cve-2025-29927) concerned middleware authorization. | [Routing tests](tests/unit/routing.nut) compare all 27 combinations of three hooks allowing, denying or throwing across 16 route and method choices. A rejected request must stop the chain before the protected handler runs. [Fixtures](tests/fixture.nut) include a real blocked route for all three HTTP versions. | Applications still decide who may access each resource. The framework cannot infer missing checks or validate a tenant’s access rules. |
| [Apache Struts, CVE-2017-5638](https://cwiki.apache.org/confluence/display/WW/S2-045) concerned code execution during multipart processing. | Squeeze has no built-in multipart parser. [Policy tests](tests/unit/defenses.nut) check explicit media-type and body limits. [Error tests](tests/unit/privacy.nut) check response isolation. | An application adding a parser inherits its own validation and maintenance obligations. |
| [Spring Framework, CVE-2022-22965](https://spring.io/security/cve-2022-22965/) concerned code execution through data binding. | [JSON tests](tests/unit/defenses.nut) check bounded parsing into data values. The route API does not automatically populate application objects from requests. | An application must explicitly select writable fields and validate meaning, types and ownership. |
| [Log4j, CVE-2021-44228](https://logging.apache.org/log4j/2.x/security.html#CVE-2021-44228) concerned execution through logging lookups. | [Squeeze audit events](src/audit.nut) serialize a fixed set of fields. [Tests](tests/unit/defenses.nut) check redaction and queue limits. | Downstream logging tools and application error hooks have their own behavior. Avoid passing sensitive request content to them. |
| [OpenSSL Heartbleed, CVE-2014-0160](https://openssl-library.org/news/secadv/20140407.txt) concerned a memory over-read in a TLS implementation. | [TLS tests](tests/tls_groups.py) verify the fixture certificate, ALPN and key exchange. [Integration tests](tests/integration.py) check handshake cancellation and recovery. | Hybrid key exchange provides no guarantee of memory safety. The bridge sanitizer builds do not instrument the TLS libraries. Rebuild embedded OpenSSL and quiche when updating those dependencies. |

## Repeatable checks

Run from a trusted checkout with the [native bridge, hybrid module and test requirements](REFERENCE.md#test) installed. All network fixtures bind to loopback. Use `--http2` for an HTTP/2-only build.

```sh
. .venv/bin/activate
make check-hybrid
SQUEEZE_TLS=hybrid SQUEEZE_LONG=1 ./tools/with-tls tests/run.sh --http3
SQUEEZE_TLS=system ./tools/with-tls python3 tests/integration.py Recovery TransportDeadlines
```

The mixed-work suite exercises 576 schedules. It varies the start and finish orders for three operations, all eight cancellation choices, and both fixed and chunked request bodies. It checks resource counters before and after each operation and verifies that another peer can use the remaining capacity. A separate TCP regression waits for the handshake deadline, checks that the incomplete connection closes and verifies both an established connection and a new one can still serve HTTP.

[Transport tests](tests/unit/lifecycle.nut) leave both directions pending and check that cancellation settles each task and closes the socket exactly once. [Loopback tests](tests/integration.py) enforce deadlines for partial headers, fixed and chunked uploads and idle WebSockets on TCP and TLS. [HTTP/2 tests](tests/modern.py) separately check expiration of an entire connection with an outstanding upload. [Launcher tests](tests/hybrid.sh) verify hybrid negotiation with conflicting inherited GIO settings and check that explicit system mode preserves those settings.

[Pool tests](tests/pool.nut) verify service on a shared listener before and after replacing a worker on Linux and Windows. [Linux worker tests](tests/workers.py) read the kernel limits of running SQGI processes, including a replacement after a supervisor limit changes. [Listener recovery tests](tests/unit/workers.nut) simulate temporary descriptor exhaustion on a loopback listener while keeping the real descriptor table available. They check retry delays, recovery, the normal shared-socket race and cancellation during shutdown.

Treat passing checks as evidence for these specific behaviors on the tested build. They cannot prove the absence of related defects, establish a production traffic ceiling or certify a deployment.

## Worker containment

[Pool tests](tests/pool.nut) check that the parent retains private settings, that workers receive only explicitly selected application settings and that replacements use the same environment. [Worker integration tests](tests/workers.py) change a fixture file after launch and verify the response under each policy.

[Linux permission tests](tests/guard.cpp) run each seccomp profile in its own process. They cover existing and newly created threads, read-only file opens, ordinary file mutation, creation of new sockets and processes, and continued access through a preopened handle. See [the policy limits](REFERENCE.md#file-access-and-process-containment). The tests do not establish that a service account has appropriate file permissions, or that Windows enforces the same restrictions.

[Preopened file tests](tests/unit/files.nut) check startup limits, concurrent reads, shutdown and closed handles. The Linux [worker suite](tests/workers.py) runs request-time reads of empty, binary, shrinking and growing files. It checks that replacing a path leaves the existing handle on the original object. With `--sandbox preloaded`, the fixture serves a registered file while a separate open of a second fixture file is denied before and after worker replacement. These controls cannot keep data already held by a worker out of an application-generated response.

### Application boundaries

[Configuration tests](tests/unit/applications.nut) cover rejected policies, invalid TLS and file options, oversized records and short startup reads. [Two live pools](tests/applications.nut) use the same module with distinct settings, routes, files and process state. Tests check port authority, replacement from the original configuration, sibling availability and shutdown. [Linux integration tests](tests/workers.py) also serve HTTP and TLS 1.3 alongside a failed registration and check that its private diagnostic stays out of the supervisor's stderr.

Run `python tests/run.py --sandbox preloaded` on Linux or `python tests/run.py --workers` with SqWin on Windows. These tests cover data supplied by the framework. File permissions, account separation and route authorization remain deployment and application responsibilities.

The [Windows workflow](.github/workflows/windows.yml) also checks that production refuses a desktop supervisor before binding. Its [temporary AppContainer](tests/windows-container.cpp) exercises startup through a real worker heartbeat. This checks readiness and platform membership, without granting general access to the checkout.

[File download tests](tests/unit/downloads.nut) check independent offsets, early close and reservation recovery. [Native session tests](tests/session.cpp) check one-chunk flow control, end-of-stream handling and cancellation with the last chunk still queued. [Transport clients](tests/modern.py) compare open-ended, fixed-length and declared downloads over HTTP/2 and HTTP/3, including recovery after incomplete production.

### Authorization and production configuration

[Access tests](tests/unit/access.nut) verify explicit opt-in, resource ownership, implicit HEAD, denial before 100 Continue, revocation during uploads and after WebSocket upgrades, and cleanup. [Multiplexed tests](tests/unit/mux.nut) check that denial occurs before the body moves from the codec into Squirrel on both adapters. [JSON contract tests](tests/unit/schema.nut) exercise nested response projection, unknown input fields, structural limits and permission-specific fields.

The [strict worker integration test](tests/workers.py) checks one-time secret retrieval, removal of unused references, a preconnected loopback stream, a generic response for undeclared JSON and replacement quarantine after a pinned dependency changes. [Budget tests](tests/unit/applications.nut) verify the sum of worker shares for every pool size from one to 64. See [the profile guide](PRODUCTION.md) for scope and application responsibilities.

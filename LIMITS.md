# Operating limits

Pass overrides in the managed application’s `limits` table or to `S.StandaloneServer({...})`. Unknown options and nonpositive or noninteger values fail at construction. [The defaults](src/http.nut) are per server instance.

| Setting | Default | Scope |
|---|---:|---|
| connections | 128 | Active TCP connections across listeners, separately QUIC peers per UDP endpoint |
| handshakes | 32 | Concurrent TLS and QUIC handshakes after address validation |
| handshakesPerIp | 4 | Concurrent handshakes per IP |
| bodyReaders | 32 | Concurrent request body reads across protocols |
| bodyReadersPerIp | 8 | Concurrent request body reads per IP |
| handlers | 64 | Concurrent route and hook tasks across protocols |
| handlersPerIp | 16 | Concurrent route and hook tasks per IP |
| producers | 16 | Concurrent response producers across protocols |
| producersPerIp | 4 | Concurrent response producers per IP |
| webSockets | 32 | Open WebSocket sessions |
| webSocketsPerIp | 8 | Open WebSocket sessions per IP |
| streams | 8 | HTTP/2 streams per connection. HTTP/3 has this limit per peer and across requests buffered by the endpoint |
| requests | 100 | Requests per HTTP/1.1 connection |
| headers | 64 | Request fields and response fields |
| headerBytes | 16,384 | HTTP/1 head including request line and delimiters. Also applied to decoded multiplexed fields and serialized response headers |
| targetBytes | 4,096 | Request target |
| bodyBytes | 1,048,576 | Request body per request |
| requestBytes | 16,777,216 | Squirrel request body reservations across exchanges |
| requestBytesPerIp | 4,194,304 | Squirrel request body reservations per IP |
| outputBytes | 33,554,432 | Squirrel response payload reservations across exchanges |
| outputBytesPerIp | 8,388,608 | Squirrel response payload reservations per IP |
| codecBytes | 33,554,432 | Shared native HTTP/2 and HTTP/3 body queues in both directions |
| chunks | 1,024 | Request chunks and nonempty generic producer writes on HTTP/2 and HTTP/3. Declared downloads use their route byte cap |
| responseBytes | 4,194,304 | Buffered response or individual producer write across HTTP versions |
| messageBytes | 65,536 | WebSocket message after reassembly |
| fragments | 128 | WebSocket data frames per message |
| handshakeMs | 10,000 | GIO TLS handshake or QUIC handshake after address validation |
| headerMs | 10,000 | HTTP/1 head, including the wait for the next request |
| bodyMs | 30,000 | HTTP/1 body and individual multiplexed requests from the native header callback through input completion |
| handlerMs | 30,000 | HTTP route dispatch |
| writeMs | 30,000 | HTTP/1 response including producer time, connection shutdown, and separate multiplexed producer and queued output deadlines |
| idleMs | 60,000 | WebSocket receive deadline and a hard lifetime for HTTP/2 and QUIC connections |
| shutdownMs | 10,000 | Grace period for active TCP connections |
| eventQueue | 256 | Maximum queued security events |
| eventsPerSecond | 20 | Security events per second and initial burst |

## What the limits cover

The HTTP/1 reader scans bounded chunks and treats CRLF as the only line ending. A framing error ends the connection. The serializer supplies lengths and checks all application headers before committing a response. Once output has started, errors terminate the stream. The WebSocket reader checks framing, lengths, UTF-8, masking, close codes and fragmentation before delivering complete messages.

[Body budgets](REFERENCE.md#body-budgets) count live payload reservations. They complement [rate limits](REFERENCE.md#rate-limits), which count traffic over time. A request must fit both the server and peer budgets. Limit each worker separately. Allow enough capacity for the largest accepted request, buffered reply or individual streaming write.

The first constructor table controls concurrent work. The second table controls arrival rates, including separate token buckets named `handshakes` and `handshakesPerIp`. The limits apply per server, so each worker has its own allowance. Consult `app.work_stats()` for concurrent use and denials. These application limits cannot prevent saturation of the network link.

Timers run on the GLib main loop. Squeeze checks monotonic time when control returns from application callbacks and before advancing HTTP/1 phases. When a TCP connection expires, Squeeze cancels the pending GIO handshake, read, write or close operations before closing the socket. HTTP/2 and WebSocket reads and writes can overlap, so Squeeze tracks both directions independently. A single HTTP/2 stream timeout is scoped to the stream. The connection deadline covers all its streams. A suspended Squirrel handler can continue after cancellation, and remains charged against the handler budget until it settles. Application tasks must bound their own work, release resources and check cancellation. A synchronous infinite loop blocks the VM and its timers. Streaming producers and upgraded WebSocket sessions run outside the route task budget.

The HTTP/2 and QUIC adapters enforce separate stream, field and body limits. They use an absolute connection lifetime. The bridge checks individual upload and queued output deadlines every 50 ms on HTTP/2 and 10 ms on HTTP/3. The connection deadline covers transport work outside those phases. The QUIC adapter caps pending address validation challenges, processes UDP packets in batches, and drives timers from GLib every 10 ms. The adapter may close a connection on invalid stream input. Shutdown closes HTTP/1 sockets waiting for a request head immediately, gives active TCP work a grace period and stops QUIC without draining streams.

## Deployment considerations

- [Worker containment](REFERENCE.md#file-access-and-process-containment) is separate from request budgets. Linux workers refuse root and start with no-new-privileges. The Windows job permits one active process. Managed production also requires a [Windows AppContainer](PRODUCTION.md#windows-production). Workers on both platforms receive a limited environment. Use `workerEnv` for explicit application settings.
- The optional Linux read-only policy preserves request-time file reads under the account’s permissions. Neither Linux syscall policy limits access to a specific directory. An existing file descriptor keeps its original access rights. For a fixed set of files use `app.open_file(path,maxBytes)` with the Linux `preloaded` profile. Each registered file costs one descriptor per worker and can temporarily buffer up to its cap plus a one-byte over-limit check and assembly copies. The response budget applies once the handler sets the body. For [declared downloads](PRODUCTION.md#bounded-downloads), `app.open_download` reads at most 32 KiB per active producer at a time. Budget separately for one application write and one native queued chunk under flow control.

- On Linux, the [supervisor](REFERENCE.md#worker-supervision) defaults to `openFiles=1024` per worker. Its descriptor, memory and CPU budgets respect lower inherited soft limits at each spawn. Windows applies per-worker job limits for committed memory and user-mode CPU time before accepting traffic. An explicit `openFiles` setting is rejected there. Direct `S.Server` instances outside the supervisor use the host process limits. Allow headroom for startup, application files and pipes in addition to TCP connections.

- [Application groups](REFERENCE.md#separate-applications) allow 64 workers total. Each application has a separate pool budget, a 64 KiB startup record, up to 64 settings and 64 registered files. Count one file handle per registration per worker. Allow for the supervisor's listeners, pipes and copies of every startup record.
- [Production worker budgets](PRODUCTION.md#worker-resources-and-recovery) divide aggregate ceilings into equal shares rounded down. Plan for up to four extra sockets per worker and up to 16 startup secrets of 4,096 bytes each. Budget shares apply to the configured resources only. Rate limits remain per worker. Quarantine can temporarily reduce capacity.
- Size the limits together. HTTP/2 can buffer up to `connections × streams` simultaneous bodies plus responses, copies made at the GI boundary, compressed headers, socket buffers and application state. Per-message bounds do not guarantee a process-wide memory ceiling. Use OS process limits and measure representative workloads.
- Keep SQGI, GLib, glib-networking, nghttp2 and quiche current. Rebuild the optional bridge when its dependencies change. Review updates to the pinned source digest and lockfile before deploying.
- Choose explicit public bind addresses, certificate permissions, host allowlists, authentication, authorization, request-rate policy and WebSocket origins. Squeeze does not treat forwarding headers as trusted identity.
- Run the service unprivileged. Validate with the same platform, certificates, client mix and resource constraints expected at deployment. The test suite exercises defined behavior and does not certify the server for public exposure.

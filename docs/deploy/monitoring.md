# Monitoring and shutdown

Collect counters from the server instance that owns the work. A supervisor sees process health. It does not automatically aggregate per-worker request counts.

## Readiness

`apps.add` returns after binding. `apps.ready()` requires at least one application, a running set of ready pools and no pending stop. Read `apps.status(name)` on the supervisor loop.

| Field | Interpretation |
|---|---|
| `ready` | Workers in this pool are ready to serve |
| `workers` | Configured slots, including unavailable slots |
| `restarts` | Restart count for this pool |
| `quarantined` | Number of slots temporarily paused after repeated failures |

A rising restart count deserves investigation even when requests still succeed. Check registration, [deployment resources](workers.md#application-options) and the time spent in synchronous handlers. Blocking the main loop also delays heartbeats.

## Server snapshots

| Call | Fields |
|---|---|
| `app.work_stats()` | `handshakes`, `bodyReaders` and `producers` each expose `active`, `peers`, `serverRejected` and `peerRejected` |
| `app.buffer_stats()` | Current `requestBytes`, `outputBytes`, `codecBytes`, `uploadPeers` and `downloadPeers` |
| `app.rate_stats()` | Admission totals, bytes and peer table occupancy |
| `app.security_stats()` | `queued` events, cumulative `dropped` events and counts `byStatus` |
| `app.security_events()` | Drain the current queue as an array of JSON strings |

For each of `connections`, `handshakes`, `requests` and `messages`, the rate snapshot includes `Accepted` and `Rejected` totals, for example `requestsRejected`. It also has `uploadBytes`, `downloadBytes`, `uploadRejected`, `downloadRejected`, `trackedPeers`, `activePeers`, `tableFull` and `expired`. See [rate limits](../reference/rates.md) for the underlying rules.

## Consume security events

The [standalone example](../../examples/README.md) drains the queue once a second. This snippet assumes `app` is a standalone server with stdout available.

~~~squirrel
sqgi.timeout_add(1000, function() {
    foreach (event in app.security_events()) print(event + "\n")
    return !app.stopping
})
~~~

Each entry contains `protocol`, `status`, `requestId` and `timeUs` (wall-clock microseconds). It omits peer addresses, URLs, headers, bodies and exception text. The queue is bounded by `eventQueue` and `eventsPerSecond`. Draining it clears only pending events. Counts continue to advance when events are dropped. This is a sampled record of rejections, so use separate instrumentation for request throughput and latency.

Worker stdin and stdout carry supervisor messages. In a managed service choose a separate, explicitly provisioned destination. Keep collection bounded and avoid blocking the event loop.

## Shutdown

Call `app.stop()` on the GLib loop. It stops listeners and closes connections still negotiating or waiting for a request head. Active TCP requests and WebSockets get up to `shutdownMs` (10 seconds by default). Remaining connections are aborted at the deadline. QUIC stops immediately. Keep dispatching GLib events during graceful shutdown.

Use `apps.stop()` for managed applications or `pool.stop()` for a low-level supervisor. On Linux the supervisor also handles SIGTERM and SIGINT. Allow more than `shutdownMs` in the supervisor's `graceMs` and more than that in the outer service manager. Restart with new server objects.

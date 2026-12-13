# Rate limits

Use the first constructor table to limit simultaneous work and the second to control arrivals over time. Every server has its own state. Workers do not share token buckets.

~~~squirrel
local app = S.loopback({connections=64}, {
    connectionsPerIp=8,
    requests={rate=600, burst=900},
    requestsPerIp={rate=40, burst=80},
    maxPeers=4096
})
app.rate_limit("POST", "/jobs/:id", {rate=10, burst=3, periodMs=60000})
~~~

A full route bucket permits three immediate submissions per address in this example. It then replenishes one token every six seconds. Each rule matching the request must allow it. Path parameter values and query strings share that rule's bucket. GET rules also cover HEAD.

## Default buckets

Each cell gives the refill rate per second followed by the burst capacity. The `PerIp` option name is case-sensitive.

| Server key | Server rate / burst | Address key | Address rate / burst |
|---|---|---|---|
| `starts` | 500 / 1,000 | `startsPerIp` | 40 / 80 |
| `handshakes` | 100 / 200 | `handshakesPerIp` | 20 / 40 |
| `requests` | 1,000 / 2,000 | `requestsPerIp` | 100 / 200 |
| `messages` | 2,000 / 4,000 | `messagesPerIp` | 100 / 200 |
| `upload` | 128 / 256 MiB | `uploadPerIp` | 16 / 32 MiB |
| `download` | 128 / 256 MiB | `downloadPerIp` | 16 / 32 MiB |

Use bytes when configuring upload and download. Each policy requires integer `rate` and `burst`. The supported range is 1–1,000,000 events or 1–1,073,741,824 bytes. `periodMs` defaults to 1,000 and accepts 1–3,600,000.

## Address tracking

`connectionsPerIp` defaults to 24, `maxPeers` to 8,192 and the rate table's `idleMs` to 120,000. This idle period governs peer record expiry and is distinct from the [transport deadline](../../LIMITS.md). Records live at least long enough to refill their buckets. Each lookup or stats read expires at most 16 stale records.

The limiter uses the transport address and groups IPv4-mapped IPv6 addresses with IPv4. Clients behind a shared gateway can share an allowance. A full table preserves existing records and refuses untracked peers. HTTP requests without a slot receive 503.

## Body budgets

A request must fit both the rate policy and the live byte allowances. For example, a 1 MiB upload with a 4 MiB per-address request budget can occupy one of four such reservations. Global limits and body reader slots can reduce that number further.

- `requestBytes` and `requestBytesPerIp` cover held Squirrel request payloads. A suspended application task can retain its charge across a disconnect.
- `outputBytes` and `outputBytesPerIp` cover buffered replies and individual streaming writes. `codecBytes` also bounds the shared native queues for multiplexed transports.
- Traffic buckets charge admitted payload bytes. A fixed upload reserves its declared size. Chunks and streaming writes are charged individually. Disconnects do not refund admitted bytes.

## When a limit is reached

A denied start can end before an HTTP exchange exists. HTTP request rate denial generally yields 429 with Retry-After. Exceeding a fixed byte bucket's full capacity cannot be fixed by waiting. That case yields 413 for uploads or 503 for downloads before commitment. WebSocket policy denials can close with 1008. See [runtime counters](../deploy/monitoring.md) to distinguish pressure from a route error.

# Files and streaming

Choose a response method based on how much data must stay in memory and what the listener is allowed to serve.

| Need | API | Profile |
|---|---|---|
| A short text file | `app.open_file(path, maxBytes)` | Strict or development |
| A bounded attachment with ranges | `app.open_download(path, maxBytes)` | Strict or development |
| A fixed stylesheet or page | `S.asset(data, mime, compress)` | Development for arbitrary media |
| Events or generated media | `res.stream(producer, mime, length)` | Development for generic streams |

## Serve a text file

Open the file during registration. The file path must be trusted. The application receives a handle whose asynchronous `read()` returns the entire contents. The limit must fit `responseBytes`. Concurrent reads can share one pending read.

~~~squirrel
local message = app.open_file("/srv/site/message.txt", 4096)
app.get("/message", {public=true}, async function(req, res) {
    local text = await message.read()
    if (!req.cancelled) res.text(text)
})
~~~

For a managed application, configure `files` in the supervisor instead. The worker opens each file before registration. See [worker resources](../deploy/workers.md#application-options).

## Download an attachment

[examples/02-http/download.nut](../../examples/02-http/download.nut)

~~~sh
./tools/squeeze run examples/02-http/download.nut
~~~

In another terminal request a four-byte range.

~~~sh
curl -i -r 0-3 http://127.0.0.1:8080/menu.csv
~~~

Expect 206, a `Content-Range` field and `name`. An unsatisfiable range returns 416. The download handler uses a fixed-length producer, sets `application/octet-stream` and lets Squeeze add `Content-Disposition: attachment`. HEAD sends metadata only. A request with `If-Range` gets the complete download because this handler supplies no validator.

Keep the file immutable for the lifetime of the handle. The server records its size at startup. Replace the file and recycle the worker to publish a new version. The descriptor stays open until shutdown.

## Cache a fixed asset

In a development server, register a known path once. The last argument to `S.asset` opts into gzip at startup.

~~~squirrel
local GLib = import("GLib")
local css = GLib.file_get_contents("/srv/site/poll.css")
app.get("/poll.css", {public=true, bodyBytes=0},
        S.asset(css, "text/css", true))
~~~

The handler supports representation-specific ETags, `If-None-Match`, `If-Range` and a single byte range. It uses `no-cache` unless the response already specifies a cache policy. The browser policy can restrict caching further. The [poll example](../../examples/README.md#juice-bar-poll) registers all its browser assets from fixed filenames.

## Stream a response

[examples/02-http/development.nut](../../examples/02-http/development.nut)

Run `sqgi examples/02-http/development.nut 8081` and use `curl -N http://127.0.0.1:8081/events`. The client receives two events separated by a short delay.

- Await each `write(data)` before issuing the next one. This allows a slow client to apply backpressure. Keep each write within `responseBytes` and the available output budgets.
- Pass an exact byte count as the third argument to `stream` when known. Writing too much or finishing early fails the stream. HEAD skips the producer.
- With no declared length, HTTP/1.1 uses chunked framing. HTTP/2 and HTTP/3 use their own stream framing and queue limits. The `chunks` limit bounds generic producer writes on multiplexed transports.
- A failure after headers have been sent terminates the response. Arrange cleanup in both normal and error paths. Use [producer and write limits](../../LIMITS.md) sized for the total transfer.

Request bodies are buffered. A response producer does not enable incremental upload delivery.

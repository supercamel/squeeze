# Requests and responses

A handler with two parameters receives the parsed request and a mutable response. Return after preparing one response. The transport sends it after the handler completes.

[examples/02-http/menu.nut](../../examples/02-http/menu.nut)

## Request fields

| Field | Value in a route handler |
|---|---|
| `req.method` | Method as sent. A GET handler can receive HEAD |
| `req.version` | `HTTP/1.0`, `HTTP/1.1`, `HTTP/2` or `HTTP/3` |
| `req.target` | Original request target including the query |
| `req.path` | Path without query. The special OPTIONS target can be `*` |
| `req.query` | Raw query without the leading question mark, or an empty string |
| `req.params` | Table of captured path segments, assigned before the route handler |
| `req.headers` | Table keyed by lowercase header names. Check membership before indexing optional fields |
| `req.body` | Buffered byte string after transfer framing is removed |
| `req.json()` | Parsed value. A route input policy supplies its already validated object |
| `req.secure` | Whether the transport is encrypted |
| `req.peerIp` | Transport peer used for admission. Forwarding headers have no effect |
| `req.principal` | Authenticated identity and grants, present on protected requests |
| `req.requestId` | Server-generated identifier for correlating an exchange with events |
| `req.cancelled` | Cancellation flag. Check it after long awaits and before committing work |

Paths, parameters and query strings retain percent encoding. Decide how to decode application data once, after matching. Avoid joining URL segments to filesystem paths. Use [fixed file registrations](../guides/files.md).

## Response methods

These methods return the response and can be chained. For example, `res.status(201).header("Location", "/items/1").json(item)` requires a matching output schema in strict mode.

| Method | Effect |
|---|---|
| `res.status(n)` | Set a final status from 200 through 599. Default 200 |
| `res.header(name, value)` | Append a header. Both arguments must be strings valid for HTTP |
| `res.text(text)` | Send UTF-8 plain text |
| `res.json(value, selection=null)` | Project and encode JSON. With a declared output schema omit `selection` |
| `res.bytes(data, mime="application/octet-stream")` | Set a binary body. General binary responses require development mode |
| `res.stream(producer, mime, length=null)` | Invoke an asynchronous [producer](../guides/files.md#stream-a-response) with a writer. Default media type is application/octet-stream |
| `res.cookie(name, value, options={})` | Issue a [host-only cookie](browser.md#cookies) |
| `res.clear_cookie(name, options={})` | Expire a cookie. Use the same path as when issuing it |

Use one body method per response. A strict route without an output contract can send plain text or an empty response. A JSON route must use the value that passed projection for any nonempty body. A declared download has its own attachment rules. The serializer rejects bodies for 204, 205 and 304.

## Framing and errors

Squeeze supplies Date when absent and owns Content-Length, Transfer-Encoding, Connection, Upgrade, Trailer, Keep-Alive, Proxy-Connection and TE. Duplicate response names are rejected case-insensitively except for Set-Cookie, which normally comes from the cookie helpers. Server-added fields count toward the wire budget.

Use an explicit status for an expected outcome such as an unknown record. An application exception normally yields a generic 500 before commitment. `S.fail(status)` throws an HTTP error for the transport to handle. After a response starts, a second status cannot be sent. See [failure handling](../deploy/troubleshooting.md).

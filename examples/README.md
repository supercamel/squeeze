# Learn Squeeze by building small apps

Start with [Hello world](01-basics/hello.nut) for a single route, [the task API](03-apps/tasks.nut) for a JSON service, [the juice bar poll](03-apps/poll/server.nut) for a browser app, [Switchback](#switchback-members-only-blog) for a login page and protected posts, or [the GTK4 counter](#gtk4-desktop-counter) to embed HTTP in a desktop app.

For a larger project, try the [Patchbay issue tracker](../apps/patchbay/README.md). It combines the browser interface, JSON API and async SQLite worker in a standalone application.

On Windows, [install `squeeze` with Ooblerg](../docs/start/windows.md). To try the installed module, copy [the embedded app](03-apps/embedded/main.nut) and [its manifest](03-apps/embedded/sqgipkg.json) to an empty folder and follow the [embedding guide](../docs/start/embed.md).

Run these commands from the repository root. Start one server at a time and stop it with Ctrl+C. The examples bind to loopback. With SQGI on your PATH, the shortest way to get started is

```sh
./tools/squeeze run examples/01-basics/hello.nut
```

Open [127.0.0.1:8080](http://127.0.0.1:8080/) to see `Hello, world!`. On Windows replace `./tools/squeeze` with `.\tools\squeeze.cmd`. You can also use `sqgi src/cli.nut run examples/01-basics/hello.nut` on either platform.

## 1. Basics

Each module returns a function that registers routes. The launcher supplies the server, binds the port and runs the event loop. Substitute any of these filenames in the command above.

| Module | Try it | What to look for |
|---|---|---|
| [hello.nut](01-basics/hello.nut) | `GET /` | A string becomes a plain text response. |
| [greetings.nut](01-basics/greetings.nut) | `GET /hello/Sam` | One URL segment becomes `req.params.name`. |
| [quick.nut](01-basics/quick.nut) | `GET /api/hello/Sam` and `POST /api/sum` | A group shares access rules, and schemas define JSON input and output. |
| [async.nut](01-basics/async.nut) | Open `/slow` and `/fast` together | The fast handler can answer while the other waits. |

For the sum example, run the server in one terminal and send a request from another. The following shell commands use curl. On Windows use `curl.exe` in PowerShell.

```sh
./tools/squeeze run examples/01-basics/quick.nut
```

```sh
curl -H 'Origin: http://127.0.0.1:8080' -H 'Content-Type: application/json' \
  -d '{"a":19,"b":23}' http://127.0.0.1:8080/api/sum
```

Expect `{"sum":42}`. Squeeze checks the Origin on requests that change state. If you change the host or port, use the same value in the URL and the Origin header.

## 2. HTTP features

| Example | Start it | Try it |
|---|---|---|
| [Menu](02-http/menu.nut) | `./tools/squeeze run examples/02-http/menu.nut` | Compare `curl -i http://127.0.0.1:8080/drinks/lime` with `/drinks/missing`. Check the cache header and the two public fields. |
| [Download](02-http/download.nut) | `./tools/squeeze run examples/02-http/download.nut` | `curl -i -r 0-3 http://127.0.0.1:8080/menu.csv` returns 206 and the four bytes `name`. |
| [WebSocket](02-http/websocket.nut) | `./tools/squeeze run examples/02-http/websocket.nut` | Connect to `/echo` from the same origin. The server sends `Ready` and echoes text and binary messages. |
| [Raw bodies and events](02-http/development.nut) | `sqgi examples/02-http/development.nut 8081` | `curl -N http://127.0.0.1:8081/events` prints two events. This example uses the development profile. |
| [Standalone server](02-http/server.nut) | `sqgi examples/02-http/server.nut 8080` | Try `/users/42`, then add a certificate and key for [HTTPS, HTTP/2 and HTTP/3](../REFERENCE.md#direct-http2-and-http3). |

For the WebSocket example, open [the server root](http://127.0.0.1:8080/) in a browser. In that tab's developer console, run

```js
const socket = new WebSocket("ws://127.0.0.1:8080/echo")
socket.onmessage = event => console.log(event.data)
socket.onopen = () => socket.send("hello")
```

Expect `Ready` followed by `hello`. Run `socket.close()` when finished.

## 3. Complete apps

These apps keep state in one process. Restarting clears the data. Multiple workers would need a shared store to see the same updates.

### GTK4 desktop counter

Run [gtk4.nut](03-apps/gtk4.nut) with SQGI, GTK 4 and the Gtk 4.0 typelib on a graphical desktop.

```sh
sqgi examples/03-apps/gtk4.nut
```

Click **Add one**, then open the address shown in the window to read the count as JSON. Copy the address into the command below, replacing the sample port. The POST updates the number in the window. Click **Reset** and repeat the GET to see zero.

```sh
base=http://127.0.0.1:43210
curl "$base/"
curl -X POST -H "Origin: $base" "$base/increment"
```

The key to embedding is **one main loop**. In GTK's `activate` callback, register routes on `S.loopback()` and call `server.listen(0)`. The OS picks a free port. GTK's `app.run(0, null)` processes GIO events as well as widget signals, so leave out `server.run()`. Both callbacks can call the same `setCount` function. Keep them short and use asynchronous I/O for slow work to avoid freezing the window. The `shutdown` callback calls `server.stop()`.

The counter is intentionally public to local processes. The POST requires a matching Origin, but local programs can supply that header. Keep sensitive data and privileged actions behind authentication.

Run `python3 tests/gtk4.py` on a graphical desktop to exercise both buttons, the HTTP routes and shutdown.

### Task API

[Read the source](03-apps/tasks.nut) to see how route groups, validation, status codes and response schemas fit together. The list holds up to 100 tasks. A full list returns 409 until a task is deleted.

```sh
./tools/squeeze run examples/03-apps/tasks.nut
```

In another terminal, create a task, mark it done, list the tasks and remove it. The first task gets ID `1`. For later requests use the path from the creation response's `Location` header.

```sh
base=http://127.0.0.1:8080
curl -i -H "Origin: $base" -H 'Content-Type: application/json' \
  -d '{"title":"Try Squeeze"}' "$base/tasks"
curl -X PATCH -H "Origin: $base" -H 'Content-Type: application/json' \
  -d '{"done":true}' "$base/tasks/1"
curl "$base/tasks"
curl -i -X DELETE -H "Origin: $base" "$base/tasks/1"
```

### Juice bar poll

```sh
sqgi examples/03-apps/poll/server.nut 8080
```

Open [the poll](http://127.0.0.1:8080/) in two tabs. Vote in one and click **Refresh results** in the other. The [server](03-apps/poll/server.nut) reads three fixed files at startup and serves them with conditional caching. The [browser code](03-apps/poll/poll.js) reads `/results` and posts a choice to `/votes`. The [page](03-apps/poll/index.html) and [stylesheet](03-apps/poll/poll.css) use no external resources.

This example uses the development profile to serve HTML. It retains the default browser policy and checks vote input against a schema. The poll allows repeat votes, rate-limits submissions and closes after 10,000 votes.

### Reverse proxy by subdomain

Follow the [local HTTPS walkthrough](../docs/deploy/proxy.md) to run [two Node.js services](03-apps/proxy/backends.mjs) behind [one Squeeze listener](03-apps/proxy/server.nut). Request the same path on `logs.example.com` and `cloud.example.com` to reach ports 8081 and 8082 respectively. The example uses a temporary certificate and curl overrides, so it needs no DNS changes.

### Switchback members-only blog

```sh
sqgi examples/03-apps/blog/server.nut 8080
```

Open [Switchback](http://127.0.0.1:8080/) and select **Fill in details** to enter the demo username `reader` and password `trailhead`. Select **Sign in**, open a journal entry and refresh the page. After you **Sign out**, visiting [the journal](http://127.0.0.1:8080/journal) directly returns HTTP 403.

The [server](03-apps/blog/server.nut) serves the [login page](03-apps/blog/index.html) publicly. It uses `app.authenticate` and `authenticated = true` to protect both the [journal](03-apps/blog/journal.html) and the sign-out route. The browser sends an HttpOnly cookie. The server keeps one session in memory for 15 minutes. Signing in again, signing out or restarting the server ends the previous session.

Use this demo on loopback with the sample account only. The password is public and the cookie travels over plain HTTP. Windows uses the built-in Windows PowerShell at startup to generate a random key. See [Protect a route](../docs/guides/access.md) for the identity provider contract.

## 4. Workers and deployment

Read the [worker prerequisites](../REFERENCE.md#worker-supervision) before running these. On Linux use an unprivileged account and build the guard for the managed examples. Managed Windows deployments require an AppContainer.

| Example | Linux command | What changes |
|---|---|---|
| [Shared listener](04-workers/workers.nut) | `./tools/run-sqgi examples/04-workers/workers.nut 8080 preloaded` | Two workers share a port and serve a preopened file at `/message`. See the [systemd unit](04-workers/squeeze.service). |
| [Managed application](04-workers/production.nut) | `./tools/run-sqgi examples/04-workers/production.nut` | The supervisor pins [the application](04-workers/apps/strict.nut) and supplies a bounded download. Try [the production walkthrough](../PRODUCTION.md#run-the-example) on port 8082. |
| [Two applications](04-workers/applications.nut) | `./tools/run-sqgi examples/04-workers/applications.nut` | Separate pools serve a bulletin on port 8080 and JSON status on port 8081. |

## Android

The [Android project](android/README.md) runs Squeeze alongside GTK on the same main loop. It uses the packaged module and has its own build instructions.

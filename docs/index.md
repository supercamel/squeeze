# Squeeze

Build an HTTP API, serve a browser app or add a local endpoint to a GTK window in **SQGI Squirrel**. Squeeze runs on the GLib event loop. GIO handles sockets and TLS.
{: .intro }

## Start a server

**Windows x64** — [Install SQGI, prebuilt Squeeze and the MinGW toolchain with Ooblerg](start/windows.md). The Windows quickstart runs entirely from the installed packages.

From a checkout with [SQGI installed](start/install.md), run the smallest example.

~~~sh
./tools/squeeze run examples/01-basics/hello.nut
~~~

Open [127.0.0.1:8080](http://127.0.0.1:8080/). This is the entire application.

[examples/01-basics/hello.nut](../examples/01-basics/hello.nut)

On Windows with a source checkout use `.\tools\squeeze.cmd`. The launcher supplies the server and binds to loopback. [Build your first JSON API](start/tutorial.md) to add input validation, a response schema and a POST request.

## Find your starting point

| I want to… | Start here |
|---|---|
| See working code | [Examples by difficulty](../examples/README.md) and [task API walkthrough](guides/tasks.md) |
| Add HTTP to an existing event loop | [GTK4 desktop and Android](guides/gtk.md) |
| Send updates to a browser | [WebSockets](guides/websockets.md) or [streaming responses](guides/files.md#stream-a-response) |
| Understand an API call | [API index](reference/api.md), [Servers](reference/servers.md), [routes](reference/routes.md), [requests and responses](reference/messages.md) |
| Restrict who can read a record | [Authorization](guides/access.md) and [field projection](reference/json.md) |
| Operate a service | [Production profile](../PRODUCTION.md), [worker pools](deploy/workers.md) and [operating limits](../LIMITS.md) |
| Explain a rejected request | [Troubleshooting](deploy/troubleshooting.md) and [monitoring](deploy/monitoring.md) |

## Choose a runtime

| Entry point | HTTP policy | Process model |
|---|---|---|
| `squeeze run` or `S.loopback()` | Strict | One local process |
| `S.StandaloneServer()` | Strict | Application controls listeners and process isolation |
| `S.DevelopmentServer()` | Flexible, including HTML, raw bytes and custom streams | One process by default |
| `squeeze serve` or `S.Applications()` | Strict | Managed TCP workers, pinned modules and platform containment by default |

HTTP/1.0, HTTP/1.1 and WebSockets use SQGI and GIO. [HTTP/2 and HTTP/3](deploy/tls.md) require optional native bindings. The same application routes handle all enabled HTTP versions.

!!! note "Project status"
    Squeeze is early in development. Its automated tests cover specific behaviors. It has limited production history and no independent security audit. Read the [deployment considerations](../LIMITS.md#deployment-considerations) before exposing a listener.

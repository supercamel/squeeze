# Squeeze

Build an HTTP API, serve a browser app or add a local endpoint to a GTK window in **SQGI Squirrel**. Squeeze runs on the GLib event loop. GIO handles sockets and TLS.
{: .intro }

## Choose how to run HTTP

[Install with APT on Ubuntu](deploy/apt.md) or [download the CLI for Linux and Windows](start/portable.md). Start with a [small project](start/project.md).

~~~sh
squeeze new my-blog
cd my-blog
squeeze dev
~~~

Open the printed URL. Edit `public/welcome.txt`, save and refresh the browser.

| Goal | Entry point | Who runs the loop? |
|---|---|---|
| [Route several HTTPS sites](deploy/service.md) | `/etc/squeeze/server.nut` | systemd manages Squeeze |
| [Run a web service](start/tutorial.md) | `squeeze run site.nut` | Squeeze starts the server and calls your routes |
| [Embed HTTP in an app](start/embed.md) | `import("squeeze.nut")` and `server.listen(0)` | Your GLib or GTK app keeps running |

For a first service, save this as `site.nut`.

[examples/01-basics/hello.nut](../examples/01-basics/hello.nut)

Run `squeeze run site.nut` and open [127.0.0.1:8080](http://127.0.0.1:8080/). From a checkout use `./tools/squeeze` or `.\tools\squeeze.cmd`.

## Find your starting point

| I want to… | Start here |
|---|---|
| Explore a complete browser app | [Patchbay issue tracker](../apps/patchbay/README.md) with async SQLite and conditional updates |
| Work with a coding agent | [SQGI skill and setup](https://sqgi.readthedocs.io/en/latest/agents/) and [Squeeze topic index](https://squeeze.readthedocs.io/en/latest/llms.txt) |
| See working code | [Examples by difficulty](../examples/README.md) and [task API walkthrough](guides/tasks.md) |
| Store app data in a SQL database | [sqsql documentation](https://sqsql.readthedocs.io/) and [source on GitHub](https://github.com/supercamel/sqsql) |
| Add HTTP to an existing event loop | [GTK4 desktop and Android](guides/gtk.md) |
| Send updates to a browser | [WebSockets](guides/websockets.md) or [streaming responses](guides/files.md#stream-a-response) |
| Understand an API call | [API index](reference/api.md), [Servers](reference/servers.md), [routes](reference/routes.md), [requests and responses](reference/messages.md) |
| Restrict who can read a record | [Authorization](guides/access.md) and [field projection](reference/json.md) |
| Put several services behind one HTTPS listener | [Reverse proxy by subdomain](deploy/proxy.md) |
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

## Security and testing

Squeeze was built with help from frontier AI models. Its security-first design makes access decisions explicit. In the [production profile](../PRODUCTION.md#what-startup-enforces), every route must declare whether it is public or requires authentication. Even the greeting above declares `public = true`.

Defensive testing is ongoing. The [test suite](contributing/testing.md) checks that denied requests never reach protected handlers, interrupted uploads release resources and other clients can continue to use the server. The [security regression guide](../SECURITY-REGRESSIONS.md) connects these checks to real incidents in other projects and explains what each test covers.

Review the [deployment considerations](../LIMITS.md#deployment-considerations) before making a service public.

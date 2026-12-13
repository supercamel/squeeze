# Command line

Using prebuilt Windows packages? Start with [Ooblerg](../start/windows.md) to run the installed module and check launcher availability.

From a checkout call `./tools/squeeze` on Linux or `.\tools\squeeze.cmd` on Windows. With an installed launcher on PATH use `squeeze`. The portable entry point is `sqgi src/cli.nut`.

~~~text
squeeze --help
squeeze run app.nut [--port N]
squeeze build app.nut
squeeze serve app.squeeze [--port N] [--workers N]
~~~

Both launch modes bind to `127.0.0.1`. The default port is 8080. Use `--port 0` for a free port. Read the actual URL from stdout. Each option takes a decimal integer and can occur only once.

## Run a module

~~~sh
./tools/squeeze run examples/01-basics/quick.nut --port 0
~~~

`run` imports a registration module and supplies a strict standalone server. It runs in one process with no worker containment. The application returns a synchronous registration function. Register the routes and let the launcher manage the listener and main loop.

| Module export | When to use it |
|---|---|
| `function(app)` | Compact application. Squeeze calls `allow_loopback()` before invoking it |
| `function(app, settings, files)` | Full registration interface. The CLI supplies empty settings and file tables. Set the host policy explicitly for managed registration |

A registration function may return the app or nothing. Handlers may be asynchronous. Run self-starting scripts such as the [GTK4 counter](../guides/gtk.md) directly with `sqgi`.

## Build and serve

Review a single-file module, then build and serve it. The example assumes [managed worker prerequisites](../deploy/workers.md).

~~~sh
./tools/squeeze build site.nut
./tools/squeeze serve site.squeeze --workers 2 --port 8080
~~~

`build` hashes the source bytes without executing the application. It writes or replaces the adjacent `site.squeeze` file with a JSON object containing `version=1` and a lowercase SHA-256 digest. Syntax and startup checks happen when the application loads.

`serve` derives `site.nut` from the manifest filename. Keep the two files together. The supervisor checks the digest before binding. Each worker verifies it again before loading the module. A change to line endings also changes the digest. Review changes and rebuild deliberately.

!!! warning "Protect both files"
    The manifest is a checksum for one script. It carries no signature and cannot detect someone replacing both files. Keep deployment paths trusted. Use the full [application specification](../deploy/workers.md#application-options) to pin additional dependencies.

The default is two workers. The option parser accepts 1–64, but each aggregate resource budget must supply at least one unit per worker. The default producer budget limits this CLI to 16. The CLI sets the pool memory allowance to the greater of 1,024 MiB and 512 MiB times the worker count. Inherited operating system limits may be lower.

The CLI prints the URL once every worker reports ready. If a worker is quarantined after repeated failures, the launcher stops the pool and reports an error. For multiple services, public addresses, TLS or custom budgets, configure `S.Applications()` directly.

## Common failures

| Symptom | Check |
|---|---|
| Usage text | File suffix, repeated options, unsupported flags and port range 0–65535 |
| Cannot read application manifest | The sidecar must be a readable regular file no larger than 4 KiB |
| Application integrity mismatch | Verify the deployed module and the release digest before replacing either file |
| No readiness announcement | Check worker prerequisites, host policy and registration errors. Try [troubleshooting](../deploy/troubleshooting.md) |

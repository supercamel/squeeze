# Command line

Follow the [project walkthrough](../start/project.md) or install the [portable CLI](../start/portable.md).

From a checkout call `./tools/squeeze` on Linux or `.\tools\squeeze.cmd` on Windows. With an installed launcher on PATH use `squeeze`. The portable entry point is `sqgi src/cli.nut`.

~~~text
squeeze --help
squeeze new NAME
squeeze dev [app.nut] [--port N]
squeeze test
squeeze build
squeeze package [app.nut --name NAME] [--target linux|windows] [--output DIR] [--version X.Y.Z]
squeeze run app.nut [--port N]
squeeze build app.nut [--dependency relative/path ...]
squeeze serve app.squeeze [--port N] [--workers N]
~~~

Both launch modes bind to `127.0.0.1`. The default port is 8080. Use `--port 0` for a free port. Read the actual URL from stdout. Each option takes a decimal integer and can occur only once.

On Linux, use [squeeze package](../start/portable.md#package-your-own-app) to distribute a project or one file. The portable editions support `new`, `dev`, `test`, `run`, `build`, `demo` and `version`. Use the Ubuntu package for supervised workers and service commands.

## Ubuntu service commands

~~~text
squeeze deploy --domain HOST [--email ADDRESS --agree-tos] [--dry-run]
squeeze init [--interactive|--non-interactive] [--config server.nut]
squeeze check|doctor|start [--config server.nut]
squeeze sites [--pending] [--config server.nut]
squeeze config --dump|--diff [--config server.nut]
squeeze config --live
squeeze enable|disable|reload|restart|status|version
squeeze logs [-n LINES] [-f]
~~~

The default script is `/etc/squeeze/server.nut`. Use `start` to run in the foreground and `sudo squeeze enable` for the installed systemd service. A custom script path selects the pending configuration. The live view always represents the managed service.

For the Ubuntu service, see [installation and configuration](../deploy/service.md) and the [service commands](../deploy/operations.md#inspect-the-running-service).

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

`build` checks the source with `sqgicheck` without executing the application. It checks each declared Squirrel source independently because the library registers its exports dynamically. Older toolchains without the checker print a warning and perform a syntax check. A failed check leaves the last good manifest intact.

For a single script the sidecar contains `version=1` and a lowercase SHA-256 digest. Add `--dependency lib/helpers.nut` once per extra file to create a version 2 manifest. Use paths relative to the application directory, with forward slashes. List up to 32 files within the 4 KiB sidecar limit. The build verifies that the source and dependencies still match their original digests after analysis.

`serve` derives `site.nut` from the manifest filename. Keep the two files together. The supervisor checks the digest before binding. Each worker verifies it again before loading the module. A change to line endings also changes the digest. Review changes and rebuild deliberately.

!!! warning "Protect both files"
    The manifest carries no signature. Keep deployment paths trusted and declare every dependency you want checked. Dynamic imports are not discovered automatically.

The default is two workers. The option parser accepts 1–64, but each aggregate resource budget must supply at least one unit per worker. The default producer budget limits this CLI to 16. The CLI sets the pool memory allowance to the greater of 1,024 MiB and 512 MiB times the worker count. Inherited operating system limits may be lower.

The CLI prints the URL once every worker reports ready. If a worker is quarantined after repeated failures, the launcher stops the pool and reports an error. For multiple services, public addresses, TLS or custom budgets, configure `S.Applications()` directly.

## Common failures

| Symptom | Check |
|---|---|
| Usage text | File suffix, repeated options, unsupported flags and port range 0–65535 |
| Cannot read application manifest | The sidecar must be a readable regular file no larger than 4 KiB |
| Application integrity mismatch | Verify the deployed module and the release digest before replacing either file |
| No readiness announcement | Check worker prerequisites, host policy and registration errors. Try [troubleshooting](../deploy/troubleshooting.md) |

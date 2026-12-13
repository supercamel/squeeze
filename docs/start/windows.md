# Windows with Ooblerg

Install [Ooblerg for Windows x64](https://ooblerg.xyz/downloads/OoblergSetup.exe). In **Ooblerg Package Manager**, refresh the catalog, select **`squeeze`** and accept its dependencies. This installs the launcher, the Squirrel library, prebuilt bindings and SQGI. Open a new PowerShell window.

| Who controls the main loop? | What to do |
|---|---|
| Squeeze runs the web service | [Register routes and run the file](#run-a-web-service) |
| Your application already runs a GLib or GTK loop | [Attach a listener to the app](#embed-http-in-an-app) |

Both examples work in an ordinary writable folder with a text editor. No Git checkout or compiler is required.

## Run a web service

Save this as `site.nut` in your working folder.

[examples/01-basics/hello.nut](../../examples/01-basics/hello.nut)

~~~powershell
squeeze run site.nut
~~~

Visit [127.0.0.1:8080](http://127.0.0.1:8080/) for `Hello, world!`. Stop with Ctrl+C. If the port is busy, append `--port 0` and open the printed URL.

Continue with [your first JSON API](tutorial.md). The launcher runs a foreground process on loopback. For a public server, review the [production profile](../../PRODUCTION.md), [managed workers](../deploy/workers.md) and [HTTPS setup](../deploy/tls.md) before exposing a port.

## Embed HTTP in an app

In an existing SQGI app, load `local S = import("squeeze.nut")`, register routes on `S.loopback()` and call `listen(0)`. The app keeps control of its event loop.

Try the [complete status example](embed.md) or [integrate with GTK4](../guides/gtk.md). For GTK, also select `gtk4` in Ooblerg.

## Try the installed examples

To edit a local copy of both examples, run this once in a fresh directory.

~~~powershell
$bin = Split-Path (Get-Command squeeze.cmd).Source
Copy-Item "$bin\..\share\doc\squeeze\examples" .\demo -Recurse
sqgi .\demo\embedded\main.nut
~~~

Open the printed URL, refresh after a second and watch the counter change. Use Ctrl+C to stop it. The service example is `squeeze run .\demo\site.nut`.

## If a command is missing

Check `Get-Command squeeze.cmd, sqgi.exe`. Both should come from the same Ooblerg `mingw64\bin` directory. If that folder is missing from PATH, add it for this session.

~~~powershell
$root = Read-Host 'Directory containing the Ooblerg mingw64 folder'
$env:Path = (Join-Path $root 'mingw64\bin') + ';' + $env:Path
sqgi --version
squeeze --help
~~~

Upgrading from an older catalog? Update both `squeeze` (0.2.0 or later) and `sqgi` (0.3.17 or later) together. The old 0.1.0 archive lacks the launcher. If you want to rebuild a DLL, see the [native toolchain guide](../contributing/native.md).

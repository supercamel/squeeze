# Windows quickstart with Ooblerg

Install SQGI, the prebuilt Squeeze library and a matching MinGW-w64 toolchain from [Ooblerg](https://ooblerg.xyz/#getting-started). This walkthrough runs a local server on Windows x64 using PowerShell and a text editor. You can do it without Git or a source build.

## 1. Install the packages

Download the [Windows installer](https://ooblerg.xyz/downloads/OoblergSetup.exe) from Ooblerg. Open **Ooblerg Package Manager**, refresh the repository and select the following packages in the same Windows x86_64 installation. Accept the dependencies it offers.

| Select in Ooblerg | What it provides |
|---|---|
| `sqgi` and `squeeze` | Squirrel interpreter, Squeeze module, prebuilt SqWin and SqMux bindings and their typelibs. Select both packages explicitly |
| `mingw-w64-runtime`, `gcc` and `binutils` | MinGW-w64 headers and runtime, GCC, G++, assembler and linker |
| `make`, `pkgconf`, `busybox-w32` and `gobject-introspection` | GNU Make, pkg-config, shell utilities and GI scanner and compiler |
| `glib-networking` | GIO TLS backend for HTTPS |
| `gtk4` | Optional for the [desktop counter](../guides/gtk.md) |

Ooblerg may already select several rows as dependencies. The [Windows package index](https://ooblerg.xyz/v1/index.json) lists the package names and dependencies. The compiler tools are for native development. The example uses the installed Squirrel module directly.

## 2. Verify PowerShell can find the tools

Open a **new PowerShell window** so it picks up changes to PATH. Check that the programs come from the same Ooblerg `mingw64\bin` directory.

~~~powershell
Get-Command sqgi.exe, gcc.exe, g++.exe, make.exe, pkg-config.exe, g-ir-compiler.exe |
    Select-Object Name, Source
sqgi.exe --version
gcc.exe -dumpmachine
g++.exe --version
make.exe --version
pkg-config.exe --modversion gio-2.0
~~~

The GCC target should be `x86_64-w64-mingw32`. If commands are missing or resolve to another installation, locate the directory containing Ooblerg's `mingw64` folder. Use this command in the current shell, then repeat the checks.

~~~powershell
$root = Read-Host 'Directory containing the Ooblerg mingw64 folder'
$env:Path = (Join-Path $root 'mingw64\bin') + ';' + $env:Path
~~~

## 3. Locate the installed module

Run this block in the same PowerShell window that will start the app. It derives the installation prefix from `sqgi.exe`. Both environment variables are local to this session and its child processes.

~~~powershell
$bin = Split-Path -Parent (Get-Command sqgi.exe).Source
$prefix = Split-Path -Parent $bin
$env:SQUEEZE_MODULE = Join-Path $prefix 'share\sqgi\squeeze\squeeze.nut'
$gi = Join-Path $prefix 'lib\girepository-1.0'
$env:GI_TYPELIB_PATH = if ($env:GI_TYPELIB_PATH) { "$gi;$env:GI_TYPELIB_PATH" } else { $gi }
Get-Item $env:SQUEEZE_MODULE, "$gi\SqWin-1.0.typelib", "$gi\SqMux-1.0.typelib"
~~~

You should see all three files. If any is missing, check that `squeeze` was installed in the same prefix as `sqgi`. Use Ooblerg to repair the installation. `SQUEEZE_MODULE` is a convenience variable used by the script below.

## 4. Start the server

Save this as `site.nut` in a writable folder. Use UTF-8 and check that your editor has not appended `.txt`.

~~~squirrel
local GLib = import("GLib")
local S = import(GLib.getenv("SQUEEZE_MODULE"))
local app = S.StandaloneServer().allow_loopback()

app.get("/", {public=true, bodyBytes=0}, function(req, res) {
    res.text("Hello from Squeeze!\n")
})

local port = app.listen(8080)
print("Listening on http://127.0.0.1:" + port + "/\n")
stdout.flush()
app.run()
~~~

From the folder containing the script run

~~~powershell
sqgi.exe .\site.nut
~~~

Visit [http://127.0.0.1:8080/](http://127.0.0.1:8080/) or send a request from a second PowerShell window.

~~~powershell
(Invoke-WebRequest -UseBasicParsing -Uri 'http://127.0.0.1:8080/').Content
~~~

Expect `Hello from Squeeze!`. Stop the server with Ctrl+C. If 8080 is busy, change `app.listen(8080)` to `app.listen(0)` and use the printed address.

## Move on to the examples

This program owns its listener. Add more `app.get` or `app.post` calls before `app.listen`. Use a two-argument handler and set the response explicitly for compatibility with Ooblerg's Squeeze 0.1.0.

The 0.1.0 Windows archive ships the library without the newer registration launcher. For [your first API](tutorial.md) and the [examples by difficulty](../../examples/README.md), get the [source checkout](https://github.com/supercamel/squeeze) and run these commands from its root with the same Ooblerg interpreter.

~~~powershell
.\tools\squeeze.cmd --help
.\tools\squeeze.cmd run examples\01-basics\quick.nut
~~~

The checkout launcher uses the checkout's Squirrel sources. The installed module remains available to `site.nut`. Follow [Windows native build instructions](https://github.com/supercamel/squeeze/blob/main/README.md#windows-and-linux) only if you plan to rebuild the bindings.

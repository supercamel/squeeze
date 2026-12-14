# Installation

For a first app, [install the developer CLI](portable.md) or [use APT](../deploy/apt.md) and follow the [project walkthrough](project.md). The source instructions below are for contributors and embedding.

**Ubuntu 24.04** — [Install the HTTPS service](../deploy/service.md) to route multiple subdomains with a Squirrel script. Use the package file or a [signed APT repository](../deploy/apt.md).

**Windows x64** — [Install the prebuilt package](windows.md) to run a service or embed HTTP. The checkout below is optional.

For Linux and for the checkout examples on either platform, start with an SQGI executable with GLib and GIO. The Squirrel module works without a native Squeeze build for HTTP/1 and WebSockets.

## Check the runtime

Install [SQGI](https://github.com/supercamel/sqgi) and make `sqgi` available on PATH. Use the same architecture for SQGI, the GIO libraries and any native bindings. In a shell run

~~~sh
sqgi --version
git clone https://github.com/supercamel/squeeze.git
cd squeeze
sqgi src/cli.nut --help
~~~

The last command should list `run`, `build` and `serve`. Keep `squeeze.nut` and `src/` together. SQGI recognizes a Squirrel file by its `.nut` suffix. A bare `import("squeeze")` asks for a native GI namespace.

## Run the first example

Choose one command below. All three start the same service on the same port.

| Environment | Command |
|---|---|
| Linux, from the checkout | `./tools/squeeze run examples/01-basics/hello.nut` |
| Windows PowerShell | `.\tools\squeeze.cmd run examples\01-basics\hello.nut` |
| Direct SQGI invocation | `sqgi src/cli.nut run examples/01-basics/hello.nut` |

Request [http://127.0.0.1:8080/](http://127.0.0.1:8080/). Expect `Hello, world!` and a newline. Stop the server with Ctrl+C. If that port is busy, append `--port 0` and use the address the launcher prints.

## Use a package

The Ooblerg package is named `squeeze`. Its module lives under `share/sqgi/squeeze/squeeze.nut` relative to the installed prefix. Check that the package contains the APIs your app uses. The examples here track the source tree. For an extracted Linux installation, replace the example prefix below with the absolute path to its `usr` directory.

~~~sh
prefix=/opt/squeeze/usr
export PATH="$prefix/bin:$PATH"
export GI_TYPELIB_PATH="$prefix/lib/girepository-1.0${GI_TYPELIB_PATH:+:$GI_TYPELIB_PATH}"
export LD_LIBRARY_PATH="$prefix/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
sqgi -e 'local S=import("'"$prefix"'/share/sqgi/squeeze/squeeze.nut"); print(S.Server().strict+"\n")'
~~~

For Windows see [Ooblerg setup](windows.md).

## Add only the components you use

| Capability | Additional components |
|---|---|
| [Desktop GTK4](../guides/gtk.md) | GTK 4, Gtk 4.0 typelib and a graphical display |
| [TLS](../deploy/tls.md) | A GIO TLS backend, certificate chain and private key |
| HTTP/2 | SqMux with nghttp2 |
| HTTP/3 | A standalone server and SqMux built with quiche |
| [Linux managed workers](../deploy/workers.md) | Unprivileged account, util-linux, SqGuard and libseccomp |
| Windows workers | SqWin and a matching Windows runtime. Managed production also requires an AppContainer |
| [Android](../guides/gtk.md#android) | SQGI Android runtime with the extras-squeeze module |

### Native builds

Follow [native build tools](../contributing/native.md) for compiler setup on Windows and Linux.

Continue with [your first API](tutorial.md).

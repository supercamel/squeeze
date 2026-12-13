# Native build tools

Running a [Windows service or app](../start/windows.md) with the prebuilt package needs only the runtime dependencies. Use this guide to develop the bindings or build native launchers.

## Windows x64

Use [Ooblerg Package Manager](https://ooblerg.xyz/) for the toolchain. Keep these packages in the same Windows x86_64 installation as `squeeze` and `sqgi`.

| Task | Packages |
|---|---|
| Compile a native launcher | `mingw-w64-runtime`, `gcc` (including G++) and `binutils` (including windres) |
| Rebuild SqWin and SqMux | Also install `make`, `pkgconf`, `busybox-w32`, `gobject-introspection`, `glib` and `nghttp2` |

Open a new PowerShell window and verify the target is `x86_64-w64-mingw32`.

~~~powershell
Get-Command gcc.exe, g++.exe, windres.exe, make.exe, pkg-config.exe, g-ir-compiler.exe |
    Select-Object Name, Source
gcc.exe -dumpmachine
pkg-config.exe --modversion gio-2.0
~~~

## Linux

Install a C++17 compiler, Make, pkg-config, GLib/GIO development files and GObject Introspection tools. Add libnghttp2 development files for `make` and libseccomp development files for `make guard`. The checkout's `tools/run-sqgi` makes local libraries and typelibs available.

See the [platform build instructions](https://github.com/supercamel/squeeze/blob/main/REFERENCE.md#windows-and-linux) for native and cross-build commands. Keep generated typelibs and corresponding libraries from the same build.

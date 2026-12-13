# Embed HTTP in your app

Use this path when your app already has a GLib main loop. For a service where Squeeze runs the loop, follow [your first API](tutorial.md).

## Attach a listener

Install [Squeeze with Ooblerg](windows.md) and save this as `main.nut` in an empty directory. It uses the installed module lookup in SQGI 0.3.17 or later. Keep the `.nut` suffix. A local `squeeze.nut` takes precedence over the installed module.

[examples/03-apps/embedded/main.nut](../../examples/03-apps/embedded/main.nut)

Run `sqgi main.nut`. Open the printed `/status` address twice, a few seconds apart. The response contains a `ticks` counter updated by the app's timer.

- `listen(0)` picks a free loopback port and returns immediately. Other local programs may be able to connect. Keep sensitive state private.
- In a [GTK4 app](../guides/gtk.md), create the listener once in `activate`, let GTK drive the loop and call `server.stop()` in `shutdown`. Skip the example's `MainLoop` and timer.
- Keep callbacks short. Blocking a request handler also blocks UI events.

## Ship a Windows app

Use a version 3 [sqgipkg.json](../../examples/03-apps/embedded/sqgipkg.json) next to `main.nut`. The important field is `modules`. Declare the installed module by name, without its extension.

~~~json
{
  "schema_version": 3,
  "name": "StatusDemo",
  "id": "org.example.StatusDemo",
  "entry": "main.nut",
  "modules": ["squeeze"],
  "targets": { "windows": { "format": "dir", "console": true } }
}
~~~

From that directory, build the distribution. Use a current Ooblerg catalog so the packaged interpreter supports module lookup too.

~~~powershell
sqgipkg3 build -p windows --refresh -o dist
.\dist\StatusDemo\StatusDemo.bat
~~~

Distribute the entire `dist\StatusDemo` folder. The launcher uses its own SQGI runtime and the compiled Squeeze scripts in `share\sqgi\app\squeeze`. Recipients can run the app without installing Squeeze. Rebuild to include module updates.

This example uses HTTP/1 on loopback. `modules` bundles Squirrel files. Add the matching runtime dependencies separately for GTK, TLS, worker containment or HTTP/2. For Android use the [Android package instructions](../guides/gtk.md#android). For a native `.exe` launcher install the [MinGW tools](../contributing/native.md) before building.

# GTK4 and Android

A GTK application already processes GLib events. Attach the HTTP listener during activation and let GTK dispatch both widget signals and network callbacks. Calling `server.run()` inside the activation callback would start another main loop.

## Try the desktop counter

Install SQGI, GTK 4 and the Gtk 4.0 typelib. Run the script on a graphical desktop.

~~~sh
sqgi examples/03-apps/gtk4.nut
~~~

Click **Add one**. The window displays the URL with its automatically allocated port. Copy that URL into the command below in place of the sample address.

~~~sh
base=http://127.0.0.1:43210
curl "$base/"
curl -X POST -H "Origin: $base" "$base/increment"
~~~

After one click the GET returns `{"count":1}`. The POST returns `{"count":2}` and changes the label to 2. Click **Reset** to set the count to zero. Closing the window stops the listener.

## Embed the listener

1. Keep a reference to the server for the lifetime of your GTK application. When GTK activates an existing window, present it instead of creating a second listener.
2. Register the routes. The GTK buttons and the HTTP handler call the same setter on the GTK thread. Use asynchronous I/O for slow operations so the window stays responsive.
3. Call `server.listen(0)`. The returned port is the one to show the user.
4. Connect the application's `shutdown` signal to `server.stop()`. Only the GTK application calls `run`.

[examples/03-apps/gtk4.nut](../../examples/03-apps/gtk4.nut)

!!! warning "Loopback is shared"
    Other programs on the same device can send requests, including a matching Origin header. The example deliberately exposes a disposable counter. Require [authentication and authorization](access.md) for private data or privileged actions.

Run `python3 tests/gtk4.py` to exercise both buttons and verify that the listener closes before the process exits.

## Android

The [Android example](https://github.com/supercamel/squeeze/tree/main/examples/android) uses GTK's main loop too. The Start button creates the server and the Stop button releases it. Only the read-only root and health routes are exposed. The module is loaded from the installed SQGI runtime.

From the project root, after configuring the Android SDK, JDK 21 and `sqgipkg3`, run the packaging helper.

~~~sh
./tools/android.sh build
~~~

The example requests `extras-squeeze` with `noble-android-r11`. The Android module includes the Squirrel sources for standalone HTTP. Desktop worker bindings, HTTP/2 and QUIC are separate. See the [Android build guide](https://github.com/supercamel/squeeze/blob/main/examples/android/README.md) for the ABI and runtime checks.

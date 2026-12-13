# Squeeze on Android

This SQGI application uses a GTK 4 window to start and stop an HTTP/1.1 server on a randomly assigned IPv4 loopback port. The window shows the health URL. The server shares the GTK main loop and stops on application shutdown. Android can suspend or terminate the application in the background. There is no background service.

## Build the Android source package

When working from the Squeeze repository, run `tools/android.sh package`. Extract the resulting archive under `build/android/` into an empty directory. The extracted directory contains `sqgipkg.json` and the complete `src/` tree. The repository also supports `tools/android.sh check` and `tools/android.sh build` directly.

With the [SQGI Android build tools](https://github.com/supercamel/sqgi/blob/master/docs/packaging/android.md) configured, run these commands from the extracted directory.

```sh
sqgipkg check --platform android --arch arm64-v8a
sqgipkg check --platform android --arch x86_64
sqgipkg build --platform android
```

The project targets Android API 31 and newer with Ooblerg's noble-android-r10 SDK. It requests the INTERNET permission for sockets. Use a current SQGI installation with GTK 4 support. A debug APK build requires the Android SDK and JDK 21.

## Embed the library

Copy `src/squeeze/` from the extracted project into a script directory in your SQGI app. Preserve the nested `src/` files, declare the INTERNET permission and include the enclosing directory in `script_dirs`. Use `import("squeeze/squeeze.nut")` from a sibling script. See `src/server.nut` for the routes and `src/main.nut` for ownership of the main loop.

The example exposes only two public read-only paths, `/` and `/health`. Other apps on the device can connect. Loopback alone does not authenticate clients. Keep private data and actions off these routes.

The source package uses the standalone Squirrel and GIO implementation. It excludes native HTTP/2 and QUIC modules, desktop worker supervision, SqGuard, and the private Linux hybrid TLS module. A desktop smoke test checks the packaged sources. Device behaviour requires a separate APK test.

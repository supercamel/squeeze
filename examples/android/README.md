# Squeeze on Android

This GTK 4 example consumes the published Ooblerg package `extras-squeeze`. It runs an HTTP/1.1 server in the application process. A button starts and stops the server on an ephemeral IPv4 loopback port. The window shows the health URL.

## Add Squeeze to an app

Use a current SQGI installation with [Android tools](https://github.com/supercamel/sqgi/blob/master/docs/packaging/android.md). Select `noble-android-r11` explicitly. Earlier catalogs omit Squeeze. Merge these fields into your manifest and preserve any other packages or permissions your app needs.

```json
{
  "platforms": {
    "android": {
      "sdk": "noble-android-r11",
      "architectures": ["arm64-v8a", "x86_64"],
      "min_sdk": 31,
      "packages": ["extras-squeeze"],
      "permissions": ["android.permission.INTERNET"]
    }
  }
}
```

Load the module from the installed runtime. SQGI compiles the package's Squirrel modules into APK assets. Neither a separate SQGI executable nor a second copy of the library belongs in the app's script directory.

```squirrel
local runtime = import("GLib").getenv("SQGI_ANDROID_RUNTIME")
local S = import(runtime + "/share/sqgi/squeeze/squeeze.nut")
local server = S.StandaloneServer().allow_loopback()
server.get("/", {public=true, bodyBytes=0}, function(req,res) {
    res.text("Hello from Squeeze!\n")
})
local port = server.listen(0, "127.0.0.1")
```

Keep the server alive in the GTK application and call `server.stop()` at shutdown. GTK drives the GLib main loop. Android can suspend or terminate the app in the background. There is no background service. Other apps on the device can connect to loopback. Keep private data and actions off the public demo routes.

## Build and test

Run these commands from this directory. From the repository root, `tools/android.sh build` also builds a separate copy under `build/android/consumer`.

```sh
sqgipkg check --platform android --arch arm64-v8a
sqgipkg check --platform android --arch x86_64
sqgipkg build --platform android --write-lock
```

The example requires the Android SDK and JDK 21. It uses the standalone Squirrel and GIO implementation. The Android package excludes desktop worker supervision, SqGuard, SqMux and the private Linux hybrid TLS module.

The [ARM64 catalog](https://ooblerg.xyz/android/noble-android-r11/aarch64-linux-android/v3/index.json) and [x86-64 catalog](https://ooblerg.xyz/android/noble-android-r11/x86_64-linux-android/v3/index.json) each include `extras-squeeze`. The package contains architecture-independent Squirrel code with separate ABI and SDK compatibility records. The archive hash is identical on both targets.

Run `python3 tests/android.py` from the Squeeze repository root to exercise compiled modules using the same relative source names as APK assembly. The [maintainer instructions](../../tools/android/README.md) describe Android runtime verification.

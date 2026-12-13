# Android module release

The first Squeeze release used Ooblerg's existing `noble-android-r10` base to build a new module. Ooblerg requalified it against the identical runtime in `noble-android-r11` before publishing the unified catalogs. The example consumes r11. Published generations stay immutable.

Use Linux x86-64 with SQGI, Meson, Android SDK 35, NDK 28.2.13676358, JDK 21 and the Ooblerg Android publisher checkout. Run from the repository root with a fresh destination. The producer copies the Git revision in `metadata.json` and installs runtime scripts through Meson. No desktop ELF libraries are included.

```sh
python3 tools/android/producer.py build/android/producer
(cd build/android/producer && sqgipkg build --platform android)
python3 tools/android/export.py build/android/producer ../ooblerg build/android/repository
```

The exporter verifies the inventories for both targets and writes the module catalogs under `build/android/repository/android/modules/noble-android-r10/squeeze-r1`. A private SDK copy restores the r10 wrapper license's recorded mode only when both its contents and declared mode are known. No original SDK files change.

For subsequent releases, update the pinned Git revision, version, SDK generation and module release name together. Use the Ooblerg catalog publisher to validate all module dependencies and build both v2 and v3 indexes in private staging before publishing a new generation. Verify HTTPS hashes, then build the independent example with the new SDK ID. Avoid replacing an index pinned by existing locks.

## Android runtime smoke test

After building both producer and consumer, use SqgiAndroid's prepared QEMU Android images. This runs the actual APK bytecode and native libraries under Android Bionic with the producer's matching SQGI command-line interpreter. It checks both public routes for both architectures. It does not launch the GTK window or exercise the Android activity lifecycle.

```sh
tools/android.sh build
python3 tests/android_runtime.py build/android/producer build/android/consumer ../SqgiAndroid
```

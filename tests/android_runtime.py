"""Verify both Squeeze APKs with the matching Android Bionic userspace under QEMU."""
import argparse
import http.client
import json
from pathlib import Path
import subprocess
import tempfile
import zipfile

from fixture_io import read_status


def exercise(proc):
    status = read_status(proc, timeout=35).decode().strip()
    prefix = "http://127.0.0.1:"
    if not status.startswith(prefix):
        raise RuntimeError(f"Android server did not start: {status!r}")
    client = http.client.HTTPConnection("127.0.0.1", int(status[len(prefix):]), timeout=8)
    try:
        client.request("GET", "/health")
        result = client.getresponse()
        assert result.status == 200
        assert json.load(result) == {"service": "Squeeze", "available": True}
        client.request("GET", "/")
        result = client.getresponse()
        assert result.status == 200
        assert result.read() == b"Squeeze is running on this device.\n"
    finally:
        client.close()


def verify(args, abi, cpu):
    image = "arm64" if abi == "arm64-v8a" else cpu
    runtime = (args.sqgi_android / f".cache/tools/android-{image}-runtime").resolve()
    sysroot = runtime / "sysroot"
    sdk = (args.producer / ".sqgipkg/android" / abi / "native-sdk/usr").resolve()
    apk = args.consumer / f"dist-android-{abi}" / f"org.sqgi.squeeze-{abi}-debug.apk"
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        with zipfile.ZipFile(apk) as archive:
            for item in archive.namelist():
                if item.startswith((f"lib/{abi}/", "assets/application/source/", f"assets/runtime/{abi}/")):
                    archive.extract(item, work)
        assets = work / "assets/runtime" / abi
        app = work / "assets/application/source"
        assert not (app / "squeeze").exists()
        scripts = list((assets / "share/sqgi/squeeze").rglob("*.nut"))
        assert len(scripts) == 18 and all(path.read_bytes()[:2] == b"\xfa\xfa" for path in scripts)
        # The APK supplies shared libraries. The SDK provides only the CLI.
        libs = [work / "lib" / abi, sysroot / "system/lib64",
                sysroot / "apex/com.android.runtime/lib64/bionic",
                sysroot / "apex/com.android.art/lib64", sysroot / "apex/com.android.i18n/lib64"]
        script = work / "run.nut"
        script.write_text('local start=import("server.nut");local a=start();'
                          'print(a.url+"\\n");stdout.flush();a.server.run()')
        env = {
            "LD_LIBRARY_PATH": ":".join(map(str, libs)),
            "GI_TYPELIB_PATH": assets / "typelib",
            "XDG_DATA_DIRS": assets / "share",
            "SQGI_ANDROID_RUNTIME": assets,
            "SQGI_APP_SHARE": app,
            "TMPDIR": work,
        }
        cmd = [runtime / f"host/usr/bin/qemu-{cpu}", "-L", sysroot]
        for key, value in env.items():
            cmd.extend(["-E", f"{key}={value}"])
        cmd.extend([sdk / "bin/sqgi", script])
        proc = subprocess.Popen(cmd, cwd=app, stdout=subprocess.PIPE)
        try:
            exercise(proc)
        finally:
            proc.terminate()
            proc.wait(timeout=6)
    print(abi, "PASS Android APK bytecode, libraries and HTTP routes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("producer", type=Path)
    parser.add_argument("consumer", type=Path)
    parser.add_argument("sqgi_android", type=Path)
    args = parser.parse_args()
    verify(args, "arm64-v8a", "aarch64")
    verify(args, "x86_64", "x86_64")

"""Exercise a staged installation from a fresh user directory on Linux or Windows."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
from urllib.request import ProxyHandler, build_opener


def serve(command, cwd, env, *, embedded):
    # A regular file lets us time out startup even when a launcher is silent.
    with tempfile.TemporaryFile() as log:
        process = subprocess.Popen(command, env=env, cwd=cwd, stdout=log, stderr=log)
        try:
            deadline = time.monotonic() + 40
            while time.monotonic() < deadline and process.poll() is None:
                time.sleep(0.1)
                log.seek(0)
                match = re.search(rb"Listening on (http://127\.0\.0\.1:\d+(?:/status)?)\r?\n", log.read())
                if match:
                    break
            else:
                log.seek(0)
                raise RuntimeError(f"{command} failed to start: {log.read()!r}")
            url = match[1].decode("ascii")
            client = build_opener(ProxyHandler({}))

            def get():
                with client.open(url, timeout=5) as response:
                    assert response.status == 200
                    return response.read()

            if embedded:
                assert url.endswith("/status")
                before = json.loads(get())["ticks"]
                assert isinstance(before, int)
                time.sleep(1.5)
                assert json.loads(get())["ticks"] > before
            else:
                assert get() == b"Hello, world!\n"
            print("PASS", *command, flush=True)
        finally:
            if process.poll() is None:
                if os.name == "nt":
                    subprocess.run(["taskkill", "/F", "/T", "/PID", str(process.pid)], check=True)
                else:
                    process.terminate()
            process.wait(timeout=10)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("prefix", type=Path, help="installation prefix containing bin and share")
    parser.add_argument("--package", action="store_true", help="also build and run the Windows bundle")
    args = parser.parse_args()
    prefix = args.prefix.resolve()
    env = os.environ.copy()
    for key in ("SQGI_APP_SHARE", "GI_TYPELIB_PATH", "SQUEEZE_MODULE", "SQGI_APPDIR"):
        env.pop(key, None)
    env["PATH"] = str(prefix / "bin") + os.pathsep + env["PATH"]
    cli = prefix / "bin" / ("squeeze.cmd" if os.name == "nt" else "squeeze")
    runtime = prefix / "bin" / ("sqgi.exe" if os.name == "nt" else "sqgi")
    with tempfile.TemporaryDirectory(prefix="Squeeze demo ") as tmp:
        home = Path(tmp)
        shutil.copytree(prefix / "share/doc/squeeze/examples", home / "demo")
        subprocess.run([cli, "--help"], cwd=home, env=env, check=True, timeout=30)
        serve([cli, "run", "demo/site.nut", "--port", "0"], home, env, embedded=False)
        subprocess.run([cli, "build", "demo/site.nut"], cwd=home, env=env, check=True, timeout=30)
        manifest = json.loads((home / "demo/site.squeeze").read_text())
        digest = hashlib.sha256((home / "demo/site.nut").read_bytes()).hexdigest()
        assert manifest == {"version": 1, "sha256": digest}
        app = home / "demo/embedded"
        serve([runtime, "demo/embedded/main.nut"], home, env, embedded=True)
        if args.package:
            packager = prefix / "bin/sqgipkg3.exe"
            subprocess.run([packager, "build", "-p", "windows", "--refresh", "-o", "dist"],
                           cwd=app, env=env, check=True, timeout=900)
            bundle = app / "dist/StatusDemo"
            module = bundle / "share/sqgi/app/squeeze/squeeze.nut"
            assert module.read_bytes()[:2] == b"\xfa\xfa"
            # Launch outside the project without any installed SQGI on PATH.
            env["PATH"] = str(Path(os.environ["SystemRoot"]) / "System32")
            serve([bundle / "StatusDemo.bat"], home, env, embedded=True)


if __name__ == "__main__":
    main()

"""Exercise the same application directly and with a pinned worker pool."""
from contextlib import closing
import hashlib
import http.client
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

from fixture_io import read_status

ROOT = Path(__file__).resolve().parents[1]
CLI = ["sqgi", ROOT / "src/cli.nut"] if os.name == "nt" else [ROOT / "tools/squeeze"]


def invoke(*args, ok=True):
    result = subprocess.run([*CLI, *args], capture_output=True, timeout=12)
    assert (result.returncode == 0) == ok, (args, result.stdout, result.stderr)
    return result.stdout + result.stderr


def exercise(*args, cli=CLI, cwd=None, env=None):
    with subprocess.Popen([*cli, *args, "--port", "0"], stdout=subprocess.PIPE, cwd=cwd, env=env) as proc:
        try:
            message = read_status(proc, timeout=15).decode()
            assert message.startswith("Listening on "), message
            url = urlsplit(message.split()[-1])
            assert url.hostname == "127.0.0.1" and url.port
            with closing(http.client.HTTPConnection(url.hostname, url.port, timeout=5)) as client:
                def check(method, path, status, data=None, headers=None):
                    client.request(method, path, data, headers or {})
                    with client.getresponse() as response:
                        body = response.read()
                        assert response.status == status, (path, response.status, body[:64])
                        return body
                assert check("GET", "/", 200) == b"Hello from Squeeze!\n"
                assert check("HEAD", "/", 200) == b""
                assert json.loads(check("GET", "/api/hello/Sam", 200)) == {"hello": "Sam"}
                headers = {"Content-Type": "application/json", "Origin": url.geturl()}
                assert json.loads(check("POST", "/api/sum", 200, '{"a":11,"b":31}', headers)) == {"sum": 42}
                check("POST", "/api/sum", 400, '{"a":1,"b":2,"extra":3}', headers)
                check("GET", "/", 413, b"x")
                check("POST", "/api/sum", 403, '{"a":1,"b":2}', {"Content-Type": "application/json"})
        finally:
            if proc.poll() is None:
                proc.terminate()
            try:
                proc.wait(timeout=18)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
                raise
            if os.name != "nt":
                assert proc.returncode == 0, proc.returncode


def exercise_relocated(manifest):
    # The supervisor, returned initializer, and child must each find their
    # own files without a checkout or another interpreter on PATH.
    runner = shutil.which("sqgi")
    folder = manifest.parent
    build = folder / "build"
    src = build / "squeeze/src"
    src.mkdir(parents=True)
    scripts = [ROOT / "squeeze.nut", *(ROOT / "src").glob("*.nut")]
    compiler = folder / "compile.nut"
    compiler.write_text('''
local GLib = import("GLib")
foreach (name in vargv) writeclosuretofile(name, compilestring(GLib.file_get_contents(name), name))
''')
    names = []
    for script in scripts:
        target = build / "squeeze" / script.relative_to(ROOT)
        shutil.copyfile(script, target)
        names.append(target.relative_to(build).as_posix())
    subprocess.run([runner, compiler, *names], cwd=build, check=True, timeout=30)
    app = build.rename(folder / "relocated share")
    decoy = folder / "sqgi"
    decoy.write_text("#!/bin/sh\nexit 42\n")
    decoy.chmod(0o755)
    env = dict(os.environ, PATH=str(folder) + os.pathsep + os.environ["PATH"])
    exercise("serve", manifest, "--workers", "1", cli=[runner, app / "squeeze/src/cli.nut"],
             cwd=folder, env=env)


def main():
    with tempfile.TemporaryDirectory(prefix="squeeze app ") as tmp:
        module = Path(tmp) / "demo site.nut"
        manifest = module.with_suffix(".squeeze")
        shutil.copyfile(ROOT / "examples/01-basics/quick.nut", module)
        invoke("--help")
        assert invoke("--version") == invoke("version")
        for args in [("run", module, "--port", "-1"), ("run", module, "--port", "65536"),
                     ("run", module, "--port", "0", "--port", "0"), ("run", module, "--workers", "2"),
                     ("build", manifest), ("serve", module), ("serve", manifest, "--workers", "0"),
                     ("serve", manifest, "--workers", "65")]:
            invoke(*args, ok=False)
        exercise("run", module)
        # Building hashes bytes without executing application code.
        module.write_text('throw "must never run during build"\n', encoding="utf-8")
        invoke("build", module)
        shutil.copyfile(ROOT / "examples/01-basics/quick.nut", module)
        invoke("build", module)
        # Dynamically registered exports are valid even when the checker
        # cannot infer the full contents of the imported module.
        if shutil.which("sqgicheck") and os.name != "nt":
            module.write_text('local S=import("' + (ROOT / "squeeze.nut").as_posix() +
                              '")\nlocal proxy=S.ReverseProxy()\nthrow "never execute"')
            invoke("build", module)
            shutil.copyfile(ROOT / "examples/01-basics/quick.nut", module)
            invoke("build", module)
        good = manifest.read_bytes()
        module.write_text("return function(", encoding="utf-8")
        invoke("build", module, ok=False)
        assert manifest.read_bytes() == good
        if shutil.which("sqgicheck"):
            module.write_text('local Gio=import("Gio")\nGio.File.new_for_path("x").get_paht()',
                              encoding="utf-8")
            assert b"SQGI" in invoke("build", module, ok=False)
            assert manifest.read_bytes() == good
        shutil.copyfile(ROOT / "examples/01-basics/quick.nut", module)
        dep = module.parent / "helper.nut"
        dep.write_text('throw "must never import during build"', encoding="utf-8")
        invoke("build", module, "--dependency", "../helper.nut", ok=False)
        invoke("build", module, "--dependency", dep.name)
        pins = json.loads(manifest.read_bytes())
        assert pins["version"] == 2
        assert pins["dependencies"] == {dep.name: hashlib.sha256(dep.read_bytes()).hexdigest()}
        dep.write_text("return function(", encoding="utf-8")
        invoke("build", module, "--dependency", dep.name, ok=False)
        assert json.loads(manifest.read_bytes()) == pins
        if "--managed" in sys.argv:
            assert b"integrity mismatch" in invoke("serve", manifest, ok=False)
        invoke("build", module)
        pin = json.loads(manifest.read_bytes())
        assert pin == {"version": 1, "sha256": hashlib.sha256(module.read_bytes()).hexdigest()}
        for data in [b"{}", b"[" + b" " * 4096 + b"]", b'{"version":1,"version":1}',
                     json.dumps(dict(pin, version=2)).encode(), json.dumps(dict(pin, script="other.nut")).encode()]:
            manifest.write_bytes(data)
            assert b"manifest" in invoke("serve", manifest, ok=False)
        invoke("build", module)
        if "--managed" in sys.argv:
            exercise("serve", manifest, "--workers", "4")
            if sys.platform.startswith("linux"):
                exercise_relocated(manifest)
            module.write_bytes(module.read_bytes() + b"\n")
            assert b"integrity mismatch" in invoke("serve", manifest, ok=False)
    print("PASS CLI, policy enforcement and manifest checks" +
          (" including managed workers" if "--managed" in sys.argv else ""))


if __name__ == "__main__":
    main()

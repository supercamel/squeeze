"""Test the Android runtime layout and logical bytecode paths on the host."""
import http.client
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from urllib.parse import urlparse

from fixture_io import read_status

ROOT = Path(__file__).resolve().parents[1]


def run():
    with tempfile.TemporaryDirectory() as tmp:
        dest = Path(tmp)
        app = dest / "app"
        assets = dest / "runtime"
        shutil.copytree(ROOT / "examples/android", app)
        config = json.loads((app / "sqgipkg.json").read_text())
        assert config["platforms"]["android"]["packages"] == ["extras-squeeze"]
        assert not (app / "src/squeeze").exists()
        for abi in ("arm64-v8a", "x86_64"):
            subprocess.run(["sqgipkg", "check", "--platform", "android", "--arch", abi],
                           cwd=app, check=True, timeout=45)
        module = assets / "share/sqgi/squeeze"
        (module / "src").mkdir(parents=True)
        for source in [ROOT / "squeeze.nut", *(ROOT / "src").glob("*.nut")]:
            target = module / source.relative_to(ROOT)
            shutil.copyfile(source, target)
        # sqgipkg replaces .nut files in place, using paths relative to runtime.
        compile_script = """local GLib=import("GLib")
foreach (name in vargv) {
    local code=compilestring(GLib.file_get_contents(name),name)
    writeclosuretofile(name,code)
}"""
        scripts = sorted(str(f.relative_to(assets)) for f in module.rglob("*.nut"))
        (dest / "compile.nut").write_text(compile_script)
        subprocess.run(["sqgi", dest / "compile.nut", *scripts], cwd=assets, check=True)
        for name in scripts:
            assert (assets / name).read_bytes()[:2] == b"\xfa\xfa"
        script = ('local start=import("server.nut");local app=start();'
                  'print(app.url+"\\n");stdout.flush();app.server.run()')
        env = dict(os.environ, SQGI_ANDROID_RUNTIME=str(assets), SQGI_APP_SHARE=str(app / "src"))
        proc = subprocess.Popen(["sqgi", "-e", script], cwd=app / "src", env=env, stdout=subprocess.PIPE)
        try:
            addr = urlparse(read_status(proc).decode())
            assert addr.hostname == "127.0.0.1" and addr.port
            client = http.client.HTTPConnection(addr.hostname, addr.port, timeout=5)
            try:
                client.request("GET", "/health")
                response = client.getresponse()
                assert response.status == 200
                assert json.load(response) == {"available": True, "service": "Squeeze"}
                client.request("GET", "/")
                response = client.getresponse()
                assert response.status == 200
                assert response.read() == b"Squeeze is running on this device.\n"
            finally:
                client.close()
        finally:
            proc.terminate()
            proc.wait(timeout=5)
    print("PASS both Android ABI checks and host loopback with compiled assets")


if __name__ == "__main__":
    run()

"""Run the generated project as a real CLI user and edit it while serving."""
import json
import os
import subprocess
import tempfile
import signal
from pathlib import Path
from urllib.request import urlopen
from fixture_io import read_status

CLI = os.environ.get("SQUEEZE_TEST_CLI", str(Path(__file__).resolve().parents[1] / "tools/squeeze"))


def cli(*args, ok=True):
    result = subprocess.run([CLI, *args], capture_output=True, text=True, timeout=30)
    assert (result.returncode == 0) == ok, result
    assert "CALLSTACK" not in result.stderr and "LOCALS" not in result.stderr, result
    return result.stdout + result.stderr


with tempfile.TemporaryDirectory() as tmp:
    os.chdir(tmp)
    assert "Cannot open" in cli("run", "missing.nut", ok=False)
    cli("new", "../bad", ok=False)
    cli("new", "my-blog")
    cli("new", "my-blog", ok=False)
    os.chdir("my-blog")
    guide = Path("AGENTS.md").read_text(encoding="utf-8")
    for step in ("site.nut", "test.nut", "squeeze test", "squeeze build", "llms.txt"):
        assert step in guide, step
    cli("test")
    cli("build")
    manifest = Path("site.squeeze")
    pinned = manifest.read_bytes()
    assert list(json.loads(pinned)["dependencies"]) == ["public/welcome.txt"]
    # The source launcher prints an auto-selection notice before the URL
    # on machines without the optional hybrid TLS build.
    env = os.environ.copy()
    env.setdefault("SQUEEZE_TLS", "system")
    proc = subprocess.Popen([CLI, "dev", "--port", "0"], stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, start_new_session=True, env=env)
    try:
        url = read_status(proc).decode().split()[-1]
        def get(path="/"):
            with urlopen(url + path, timeout=5) as response:
                return response.read()
        assert b"my-blog" in get()
        assert json.loads(get("/api/hello/Sam")) == {"hello": "Sam"}
        assert b"Watching" in read_status(proc)
        assert read_status(proc) == b"GET /"
        assert read_status(proc) == b"GET /api/hello/Sam"
        Path("public/welcome.txt").write_text("Changed")
        assert b"Reloaded" in read_status(proc)
        assert get() == b"Changed"
        assert read_status(proc) == b"GET /"
        script = Path("site.nut")
        good = script.read_text()
        script.write_text("return function(")
        assert b"Squeeze dev" in read_status(proc)
        assert b"Keeping" in read_status(proc)
        assert get() == b"Changed"
        assert read_status(proc) == b"GET /"
        cli("build", ok=False)
        assert manifest.read_bytes() == pinned
        script.write_text(good.replace("@(req) page", '@(req) "Recovered"'))
        assert b"Reloaded" in read_status(proc)
        assert get() == b"Recovered"
    finally:
        if proc.poll() is None:
            os.killpg(proc.pid, signal.SIGTERM)
        proc.communicate(timeout=10)
print("PASS create, test, build, dev, reload, recovery and diagnostics")

"""Exercise the real reference app with a temporary database and loopback only."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import json
import os
from pathlib import Path
import subprocess
import tempfile
from urllib.error import HTTPError
from urllib.request import build_opener, ProxyHandler, Request

from fixture_io import read_status

ENTRY = Path(__file__).resolve().parents[1] / "apps/patchbay/main.nut"
KEY = "example-board-fixture"
DRAFT = dict(title="  O'Brien ? 🐿  ", details="First line\nSecond line",
             kind="Bug", priority="High", status="backlog")


@contextmanager
def board(directory, demo=False):
    env = dict(os.environ, PATCHBAY_DATA_DIR=directory, PATCHBAY_KEY=KEY)
    cmd = ["sqgi", str(ENTRY)]
    if demo:
        cmd.append("--demo")
        del env["PATCHBAY_KEY"]
    server = subprocess.Popen(cmd, cwd=directory, env=env, stdout=subprocess.PIPE)
    try:
        origin = read_status(server, timeout=10).decode().split()[-1]
        assert origin.startswith("http://127.0.0.1:"), origin

        def call(method="GET", suffix="", data=None, *, status=200, tag=None,
                 auth=True, send_origin=True, asset=None):
            url = origin + (asset or "/api/issues" + suffix)
            headers = {}
            if send_origin:
                headers["Origin"] = origin
            if auth and not demo:
                headers["Authorization"] = "Bearer " + KEY
            if tag:
                headers["If-Match"] = tag
            if data is not None:
                headers["Content-Type"] = "application/json"
                data = json.dumps(data, ensure_ascii=False).encode()
            request = Request(url, method=method, headers=headers, data=data)
            try:
                response = build_opener(ProxyHandler({})).open(request, timeout=6)
            except HTTPError as error:
                response = error
            with response:
                body = response.read()
                if status is None:
                    return response.status
                assert response.status == status, (method, suffix, response.status, body[:128])
                if asset:
                    assert response.headers["Content-Security-Policy"]
                    return body
                if status in (200, 201):
                    assert response.headers["Cache-Control"] == "no-store"
                    row = json.loads(body)
                    if isinstance(row, dict):
                        assert response.headers["ETag"] == '"%d"' % row["revision"]
                    return row

        yield call
    finally:
        server.terminate()
        try:
            server.wait(timeout=8)
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait()
            raise
        if os.name == "posix":
            assert server.returncode == 0, server.returncode


with tempfile.TemporaryDirectory() as tmp:
    with board(tmp, demo=True) as call:
        assert len(call()) == 9
        assert b"Patchbay" in call(asset="/")
        assert b".column" in call(asset="/board.css")
        assert b"/api/issues" in call(asset="/board.js")
        call("POST", data=DRAFT, status=201)
    assert not (Path(tmp) / "issues.db").exists()

    with board(tmp) as call:
        call(auth=False, status=403)
        call("POST", data=DRAFT, send_origin=False, status=403)
        for changes in ({"title": "  "}, {"status": "other"}, {"priority": "Urgent"},
                        {"kind": "other"}, {"details": "a" * 2001}, {"title": "é" * 81},
                        {"title": "nul\0byte"}, {"id": 5}, {"revision": 1}):
            call("POST", data={**DRAFT, **changes}, status=400)
        assert call() == []
        item = call("POST", data=DRAFT, status=201)
        assert item == dict(DRAFT, title=DRAFT["title"].strip(), id=1, revision=1)
        assert call(suffix="/1") == item
        call(suffix="/1x", status=404)
        call("DELETE", "/1", status=400)

        def edit(title):
            return call("PUT", "/1", dict(DRAFT, title=title), tag='"1"', status=None)

        with ThreadPoolExecutor(max_workers=2) as pool:
            assert sorted(pool.map(edit, ["Alpha", "Beta"])) == [200, 412]
        call("DELETE", "/1", tag='"1"', status=412)
        saved = call(suffix="/1")
        assert saved["revision"] == 2 and saved["title"] in ("Alpha", "Beta")

    with board(tmp) as call:
        assert call() == [saved]
        call("DELETE", "/1", tag='"2"', status=204)
        call(suffix="/1", status=404)
        assert call() == []
        for _ in range(100):
            call("POST", data=DRAFT, status=201)
        call("POST", data=DRAFT, status=409)
        assert len(call()) == 100
print("PASS Patchbay demo, private access, CRUD, concurrent edits, restart and capacity")

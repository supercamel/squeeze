"""Exercise the runnable examples from outside the checkout on loopback."""
from contextlib import closing, contextmanager
import http.client
import json
from pathlib import Path
import socket
import subprocess
import tempfile
from urllib.parse import urlsplit

from fixture_io import read_status
from integration import frame, head, read_frame

ROOT = Path(__file__).resolve().parents[1]
EXAMPLES = ROOT / "examples"


@contextmanager
def example(name, direct=False):
    script = EXAMPLES / name
    args = [script, "0"] if direct else [ROOT / "src/cli.nut", "run", script, "--port", "0"]
    with tempfile.TemporaryDirectory() as cwd, subprocess.Popen(
        ["sqgi", *args], cwd=cwd, stdout=subprocess.PIPE
    ) as proc:
        try:
            url = urlsplit(read_status(proc).decode().split()[-1])
            assert url.hostname == "127.0.0.1" and url.port
            yield url
            print("PASS", name)
        finally:
            if proc.poll() is None:
                proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
                raise


def fetch(url, path, method="GET", data=None, status=200, headers=None):
    fields = {"Origin": url.geturl(), **(headers or {})}
    if isinstance(data, dict):
        fields["Content-Type"] = "application/json"
        data = json.dumps(data)
    with closing(http.client.HTTPConnection(url.hostname, url.port, timeout=5)) as conn:
        conn.request(method, path, body=data, headers=fields)
        with conn.getresponse() as reply:
            body = reply.read()
            assert reply.status == status, (path, reply.status, body[:80])
            if body and reply.headers.get_content_type() == "application/json":
                body = json.loads(body)
            return body, reply.headers


def basics():
    with example("01-basics/hello.nut") as url:
        assert fetch(url, "/")[0] == b"Hello, world!\n"
    with example("01-basics/greetings.nut") as url:
        assert fetch(url, "/hello/Sam")[0] == b"Hello, Sam!\n"
    with example("01-basics/async.nut") as url:
        with closing(http.client.HTTPConnection(url.hostname, url.port, timeout=5)) as slow:
            slow.request("GET", "/slow")
            assert fetch(url, "/fast")[0] == b"Right away.\n"
            with slow.getresponse() as response:
                assert response.read() == b"Finished waiting.\n"


def features():
    with example("02-http/menu.nut") as url:
        item, headers = fetch(url, "/drinks/lime")
        assert item == {"name": "Lime soda", "cents": 450}
        assert headers["Cache-Control"] == "public, max-age=60"
        fetch(url, "/drinks/missing", status=404)
    with example("02-http/download.nut") as url:
        data, headers = fetch(url, "/menu.csv", headers={"Range": "bytes=0-3"}, status=206)
        assert data == b"name" and headers["Content-Disposition"] == "attachment"
    with example("02-http/websocket.nut") as url:
        with socket.create_connection((url.hostname, url.port), timeout=5) as sock:
            sock.sendall((f"GET /echo HTTP/1.1\r\nHost: {url.netloc}\r\nOrigin: {url.geturl()}\r\n"
                          "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n"
                          "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n").encode())
            assert head(sock).startswith(b"HTTP/1.1 101 ")
            assert read_frame(sock) == (1, b"Ready")
            for message in [(1, b"hello"), (2, b"\0\xff")]:
                sock.sendall(frame(*message))
                assert read_frame(sock) == message
            sock.sendall(frame(8, b""))
    with example("02-http/development.nut", direct=True) as url:
        assert fetch(url, "/echo", "POST", b"\0raw")[0] == b"\0raw"
        assert fetch(url, "/events")[0] == b"data: ready\n\ndata: done\n\n"
    with example("02-http/server.nut", direct=True) as url:
        assert fetch(url, "/users/123")[0] == {"id": "123"}
        assert fetch(url, "/label", "POST", {"name": "Sam"})[0] == {"name": "Sam"}


def apps():
    with example("03-apps/tasks.nut") as url:
        assert fetch(url, "/tasks")[0] == []
        fetch(url, "/tasks", "POST", {"title": ""}, 400)
        task, headers = fetch(url, "/tasks", "POST", {"title": "Write docs"}, 201)
        assert task == {"id": "1", "title": "Write docs", "done": False}
        path = headers["Location"]
        assert path == "/tasks/1" and fetch(url, path)[0] == task
        second = fetch(url, "/tasks", "POST", {"title": "Test examples"}, 201)[0]
        task["done"] = True
        assert fetch(url, path, "PATCH", {"done": True})[0] == task
        assert fetch(url, "/tasks")[0] == [task, second]
        fetch(url, path, "DELETE", status=204)
        fetch(url, path, status=404)
        assert fetch(url, "/tasks")[0] == [second]
    with example("03-apps/poll/server.nut", direct=True) as url:
        for path, mime in [("/", "text/html"), ("/poll.js", "text/javascript"), ("/poll.css", "text/css")]:
            data, fields = fetch(url, path)
            assert data and fields.get_content_type() == mime
            fetch(url, path, headers={"If-None-Match": fields["ETag"]}, status=304)
        fetch(url, "/votes", "POST", {"choice": 3}, 400)
        fetch(url, "/votes", "POST", {"choice": 0}, 403, {"Origin": "https://other.test"})
        results = fetch(url, "/votes", "POST", {"choice": 1})[0]
        assert [drink["votes"] for drink in results] == [0, 1, 0]
        assert results == fetch(url, "/results")[0]


def blog():
    with example("03-apps/blog/server.nut", direct=True) as url:
        title = b"First light at Mirror Lake"
        for path in ["/", "/blog.css", "/blog.js", "/ridge.svg"]:
            data, _ = fetch(url, path)
            assert data and title not in data
        fetch(url, "/journal.html", status=404)
        fetch(url, "/journal", status=403)
        fetch(url, "/login", "POST", {"username": "reader", "password": "wrong"}, 403)
        credentials = {"username": "reader", "password": "trailhead"}
        _, headers = fetch(url, "/login", "POST", credentials, 204)
        cookie = headers["Set-Cookie"]
        assert "HttpOnly" in cookie and "SameSite=Strict" in cookie and "Max-Age=900" in cookie
        reader = {"Cookie": cookie.split(";")[0]}
        assert fetch(url, "/", status=303, headers=reader)[1]["Location"] == "/journal"
        page, headers = fetch(url, "/journal", headers=reader)
        assert title in page and headers["Cache-Control"] == "no-store"
        _, headers = fetch(url, "/logout", "POST", status=204, headers=reader)
        assert "Max-Age=0" in headers["Set-Cookie"]
        fetch(url, "/journal", status=403, headers=reader)


if __name__ == "__main__":
    basics()
    features()
    apps()
    blog()

"""Linux process lifecycle tests for the local SQGI supervisor."""
import hashlib
import http.client
import json
import os
from pathlib import Path
import resource
import select
import signal
import socket
import ssl
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


class Workers(unittest.TestCase):
    def launch(self, recycle=60000, cert=None, *, files=None, inherited=False, asset=None, approved=None):
        env = dict(os.environ, G_DEBUG="fatal-warnings", SQUEEZE_TEST_PARENT_ONLY="parent")
        env.pop("SQUEEZE_WORKER_TEST_CERT", None)
        env.pop("SQUEEZE_TEST_ASSET", None)
        env.pop("SQUEEZE_TEST_APPROVED", None)
        if approved:
            env["SQUEEZE_TEST_APPROVED"] = str(approved)
        if asset:
            env["SQUEEZE_TEST_ASSET"] = str(asset)
        if cert:
            env["SQUEEZE_WORKER_TEST_CERT"] = str(cert)
        cmd = ["sqgi", ROOT / "tests/workers.nut", str(recycle)]
        if files is not None:
            cmd.append(str(files))
        if inherited:
            cmd.append("2048")
            cmd = ["prlimit", "--nofile=96:128", "--cpu=30:40", "--as=805306368:939524096", "--", *cmd]
        self.proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, bufsize=0, start_new_session=True, env=env)
        self.addCleanup(self.close)
        self.port = None
        return self.wait_workers(set())

    def close(self):
        if self.proc.poll() is None:
            self.proc.terminate()
        try:
            self.assertEqual(self.proc.wait(timeout=5), 0)
        finally:
            self.proc.stdout.close()
            if self.proc.poll() is None:
                os.killpg(self.proc.pid, signal.SIGKILL)
                self.proc.wait()

    def wait_workers(self, exclude):
        end = time.monotonic() + 6
        while time.monotonic() < end:
            if not select.select([self.proc.stdout], [], [], max(0, end - time.monotonic()))[0]:
                break
            line = self.proc.stdout.readline()
            self.assertTrue(line, "supervisor exited before reporting ready workers")
            port, *pids = map(int, line.split())
            if self.port is None:
                self.port = port
            self.assertEqual(port, self.port)
            self.assertEqual(len(pids), 2)
            self.assertEqual(len(set(pids)), 2)
            if exclude.isdisjoint(pids):
                return set(pids)
        self.fail("workers failed to start or retire")

    def check_alive(self, workers):
        for pid in workers:
            os.kill(pid, 0)
        self.assertFalse(select.select([self.proc.stdout], [], [], 0)[0], "unexpected replacement")

    def request(self, path="/"):
        sock = socket.create_connection(("127.0.0.1", self.port), timeout=4)
        sock.sendall(f"GET {path} HTTP/1.1\r\nHost: localhost:{self.port}\r\nConnection: close\r\n\r\n".encode())
        return sock

    def verify(self):
        with self.request() as sock, http.client.HTTPResponse(sock) as response:
            response.begin()
            self.assertEqual((response.status, response.read()), (200, b"ok"))

    def test_preopened_page(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "page.bin"
            path.write_bytes(b"initial")
            workers = self.launch(approved=path)

            def expect(payload, status=200):
                with self.request("/page") as sock, http.client.HTTPResponse(sock) as reply:
                    reply.begin()
                    self.assertEqual((reply.status, reply.read()), (status, payload))

            expect(b"initial")
            for data in (b"", bytes(range(256)) * 512, b"shorter"):
                path.write_bytes(data)
                expect(data)
            path.write_bytes(b"X" * 131073)
            expect(b"", 503)
            path.write_bytes(b"approved")
            # The original handle stays attached to the registered object
            # even when another file occupies the original pathname.
            moved = path.with_suffix(".saved")
            path.rename(moved)
            path.write_bytes(b"different file")
            expect(b"approved")
            moved.write_bytes(b"updated")
            expect(b"updated")
            self.check_alive(workers)

    def test_declared_file_only(self):
        if os.getenv("SQUEEZE_TEST_SANDBOX") != "preloaded":
            self.skipTest("requires no new file opens")
        with tempfile.TemporaryDirectory() as tmp:
            public, other = Path(tmp) / "public", Path(tmp) / "other"
            public.write_bytes(b"content")
            other.write_bytes(b"unrelated")
            workers = self.launch(approved=public, asset=other)
            for attempt in range(2):
                for route, result in [("/page", (200, b"content")), ("/asset", (403, b"denied"))]:
                    with self.request(route) as sock, http.client.HTTPResponse(sock) as reply:
                        reply.begin()
                        self.assertEqual((reply.status, reply.read()), result)
                if not attempt:
                    old = next(iter(workers))
                    os.kill(old, signal.SIGTERM)
                    workers = self.wait_workers({old})
            self.check_alive(workers)

    def test_serve_file_after_startup(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "content.txt"
            workers = self.launch(asset=path)
            for content in [b"hello", b"updated"]:
                path.write_bytes(content)
                with self.request("/asset") as sock, http.client.HTTPResponse(sock) as response:
                    response.begin()
                    if os.getenv("SQUEEZE_TEST_SANDBOX") == "preloaded":
                        self.assertEqual((response.status, response.read()), (403, b"denied"))
                    else:
                        self.assertEqual((response.status, response.read()), (200, content))
                self.verify()
                self.check_alive(workers)

    def test_budget_watchdog_and_restart(self):
        workers = self.launch()
        self.verify()
        for pid in workers:
            for kind, configured in [(resource.RLIMIT_NOFILE, 1024), (resource.RLIMIT_AS, 536870912),
                                     (resource.RLIMIT_CPU, 45), (resource.RLIMIT_CORE, 0)]:
                inherited = resource.prlimit(self.proc.pid, kind)[0]
                cap = configured if inherited == resource.RLIM_INFINITY else min(inherited, configured)
                self.assertEqual(resource.prlimit(pid, kind), (cap, cap))
        first, second = workers
        os.kill(first, signal.SIGSTOP)
        replacement = self.wait_workers({first})
        self.assertIn(second, replacement)
        self.verify()
        start = time.monotonic()
        os.kill(second, signal.SIGTERM)
        self.wait_workers({second})
        self.assertGreaterEqual(time.monotonic()-start, .2)
        self.verify()

    def test_per_worker_descriptor_cap(self):
        workers = self.launch(files=80)
        for pid in workers:
            self.assertEqual(resource.prlimit(pid, resource.RLIMIT_NOFILE), (80, 80))
        self.verify()
        self.check_alive(workers)

    def test_inherited_limits_and_replacement(self):
        workers = self.launch(files=192, inherited=True)
        self.assertEqual(resource.prlimit(self.proc.pid, resource.RLIMIT_NOFILE), (96, 128))
        for pid in workers:
            for kind, cap in [(resource.RLIMIT_NOFILE, 96), (resource.RLIMIT_CPU, 30),
                              (resource.RLIMIT_AS, 805306368)]:
                self.assertEqual(resource.prlimit(pid, kind), (cap, cap))
        self.verify()
        # Only the temporary supervisor's soft limit changes. A newly
        # launched runner must inherit it without disturbing its sibling.
        resource.prlimit(self.proc.pid, resource.RLIMIT_NOFILE, (64, 128))
        old, sibling = workers
        os.kill(old, signal.SIGTERM)
        replacements = self.wait_workers({old})
        self.assertIn(sibling, replacements)
        fresh, = replacements - {sibling}
        self.assertEqual(resource.prlimit(fresh, resource.RLIMIT_NOFILE), (64, 64))
        self.assertEqual(resource.prlimit(sibling, resource.RLIMIT_NOFILE), (96, 96))
        self.verify()

    def certificate(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        cert = Path(tmp.name) / "worker.pem"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-nodes",
                        "-pkeyopt", "ec_paramgen_curve:prime256v1", "-days", "1",
                        "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
                        "-out", cert, "-keyout", str(cert)+".key"], check=True, capture_output=True)
        return cert

    @unittest.skipUnless(os.getenv("SQUEEZE_TEST_SANDBOX") or
                         (ROOT / "build/SqGuard-1.0.typelib").is_file(), "requires SqGuard")
    def test_application_listeners(self):
        cert = self.certificate()
        errors = tempfile.TemporaryFile()
        self.addCleanup(errors.close)
        self.proc = subprocess.Popen(["sqgi", ROOT / "tests/apps/mixed.nut", cert],
                                     stdout=subprocess.PIPE, stderr=errors, bufsize=0, start_new_session=True)
        self.addCleanup(self.close)
        self.assertTrue(select.select([self.proc.stdout], [], [], 10)[0], "apps failed to start")
        plain, secure = map(int, self.proc.stdout.readline().split())
        self.assertNotEqual(plain, secure)
        self.port = plain
        with self.request() as sock, http.client.HTTPResponse(sock) as response:
            response.begin()
            self.assertEqual((response.status, response.read()), (200, b"apples"))
        ctx = ssl.create_default_context(cafile=str(cert))
        ctx.minimum_version = ssl.TLSVersion.TLSv1_3
        with socket.create_connection(("127.0.0.1", secure), timeout=4) as sock, \
             ctx.wrap_socket(sock, server_hostname="localhost") as tls:
            tls.sendall(f"GET / HTTP/1.1\r\nHost: localhost:{secure}\r\nConnection: close\r\n\r\n".encode())
            with http.client.HTTPResponse(tls) as response:
                response.begin()
                self.assertEqual(response.status, 200)
                self.assertEqual(json.load(response), {"service": "Private status", "available": True})
        errors.seek(0)
        self.assertNotIn(b"private-test-diagnostic", errors.read())

    def test_shared_tls_listener(self):
        cert = self.certificate()
        workers = self.launch(cert=cert)
        ctx = ssl.create_default_context(cafile=str(cert))
        for _ in range(8):
            with socket.create_connection(("127.0.0.1", self.port), timeout=4) as sock, \
                 ctx.wrap_socket(sock, server_hostname="localhost") as tls:
                tls.sendall(f"GET / HTTP/1.1\r\nHost: localhost:{self.port}\r\nConnection: close\r\n\r\n".encode())
                with http.client.HTTPResponse(tls) as response:
                    response.begin()
                    self.assertEqual((response.status, response.read()), (200, b"ok"))
        self.check_alive(workers)

    @unittest.skipUnless(os.getenv("SQUEEZE_TEST_SANDBOX") or
                         (ROOT / "build/SqGuard-1.0.typelib").is_file(), "requires SqGuard")
    def test_strict_worker(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        secret = Path(tmp.name) / "fixture.txt"
        secret.write_bytes(b"test-only")
        dependency = Path(tmp.name) / "asset.bin"
        dependency.write_bytes(bytes(range(256)) * 257)
        script = ROOT / "tests/apps/strict-site.nut"
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            listener.settimeout(6)
            listener.listen()
            self.proc = subprocess.Popen(
                ["sqgi", ROOT / "tests/apps/strict.nut", script, hashlib.sha256(script.read_bytes()).hexdigest(),
                 dependency, hashlib.sha256(dependency.read_bytes()).hexdigest(), secret,
                 str(listener.getsockname()[1])], stdout=subprocess.PIPE, bufsize=0, start_new_session=True)
            self.addCleanup(self.close)
            self.assertTrue(select.select([self.proc.stdout], [], [], 6)[0], "strict worker startup")
            port, pid = map(int, self.proc.stdout.readline().split())
            channel, _ = listener.accept()
            with channel:
                channel.sendall(b"Y")
                for path, expected in [("/", (200, b'{"ok":true}')), ("/untyped", (500, b""))]:
                    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=4)
                    try:
                        conn.request("GET", path, headers={"Host": "localhost", "Connection": "close"})
                        with conn.getresponse() as reply:
                            self.assertEqual((reply.status, reply.read()), expected)
                    finally:
                        conn.close()
                asset = dependency.read_bytes()
                for method, selection, status, expected in [
                    ("GET", None, 200, asset), ("HEAD", None, 200, b""),
                    ("GET", "bytes=4000-24000", 206, asset[4000:24001]),
                    ("GET", "bytes=-17", 206, asset[-17:]),
                    ("GET", "bytes=99999-", 416, b""),
                ]:
                    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=4)
                    try:
                        headers = {"Host": "localhost", "Connection": "close"}
                        if selection:
                            headers["Range"] = selection
                        conn.request(method, "/asset", headers=headers)
                        with conn.getresponse() as reply:
                            self.assertEqual(reply.status, status)
                            if status != 416:
                                self.assertEqual(reply.getheader("Content-Disposition"), "attachment")
                                self.assertEqual(reply.getheader("Content-Type"), "application/octet-stream")
                                size = len(asset) if method == "HEAD" else len(expected)
                                self.assertEqual(int(reply.getheader("Content-Length")), size)
                            self.assertEqual(reply.read(), expected)
                    finally:
                        conn.close()
                dependency.write_bytes(b"updated")
                os.kill(pid, signal.SIGKILL)
                self.assertTrue(select.select([self.proc.stdout], [], [], 6)[0], "replacement quarantine")
                self.assertEqual(self.proc.stdout.readline().strip(), b"paused 2")
                self.assertFalse(select.select([listener], [], [], 0)[0], "changed dependency prevents setup")

    def test_rolling_recycle(self):
        initial = self.launch(1800)
        self.verify()
        self.wait_workers(initial)
        self.verify()

    def test_idle_keepalive_shutdown(self):
        self.launch()
        with socket.create_connection(("127.0.0.1", self.port), timeout=4) as idle:
            idle.sendall(f"GET / HTTP/1.1\r\nHost: localhost:{self.port}\r\n\r\n".encode())
            with http.client.HTTPResponse(idle) as reply:
                reply.begin()
                self.assertEqual(reply.read(), b"ok")
                self.assertFalse(reply.will_close)
            self.proc.terminate()
            # The worker has a two-second grace period for admitted work.
            # An idle socket should not require the parent's forced exit.
            idle.settimeout(1.5)
            self.assertEqual(idle.recv(1), b"")
        self.assertEqual(self.proc.wait(timeout=2), 0)

    def test_graceful_shutdown(self):
        workers = self.launch()
        self.verify()
        with self.request("/slow") as sock, http.client.HTTPResponse(sock) as response:
            time.sleep(.15)
            self.proc.terminate()
            response.begin()
            self.assertEqual(response.read(), b"finished")
        self.assertEqual(self.proc.wait(timeout=4), 0)
        for pid in workers:
            with self.assertRaises(ProcessLookupError):
                os.kill(pid, 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)

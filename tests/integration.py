"""Loopback-only tests. Each suite starts its own SQGI instance on ephemeral ports."""
import contextlib
import gzip
import http.client
import json
import os
from pathlib import Path
from fixture_io import read_status
import socket
import ssl
import struct
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_CSP = ("default-src 'self'; base-uri 'none'; object-src 'none'; "
               "form-action 'self'; frame-ancestors 'none'")
GET = b"GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
POST = b"POST /echo HTTP/1.1\r\nHost: localhost\r\n"
WS = (b"GET /ws HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\n"
      b"Upgrade: websocket\r\nSec-WebSocket-Version: 13\r\n"
      b"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n")


def exact(sock, n):
    buf = bytearray()
    while len(buf) < n:
        part = sock.recv(n - len(buf))
        if not part:
            raise EOFError(f"short read {len(buf)}/{n}")
        buf.extend(part)
    return bytes(buf)


def head(sock):
    buf = bytearray()
    while not buf.endswith(b"\r\n\r\n"):
        buf.extend(exact(sock, 1))
        if len(buf) > 8192:
            raise ValueError("response headers too large")
    return bytes(buf)


def response(sock, method="GET"):
    with http.client.HTTPResponse(sock, method=method) as reply:
        reply.begin()
        return reply.status, reply.headers, reply.read()


def frame(op, data=b"", fin=True):
    # Masked client frames for the in-process test fixture.
    mask = b"\x01\x02\x03\x04"
    n = len(data)
    length = (bytes([n]) if n < 126 else b"\x7e" + struct.pack(">H", n)
              if n <= 65535 else b"\x7f" + struct.pack(">Q", n))
    return (bytes([op | (128 if fin else 0), length[0] | 128]) + length[1:] +
            mask + bytes(c ^ mask[i % 4] for i, c in enumerate(data)))


def read_frame(sock):
    op, n = exact(sock, 2)
    if n >= 128 or not op & 128:
        raise ValueError("expected unmasked final frame")
    if n >= 126:
        n = int.from_bytes(exact(sock, 2 if n == 126 else 8), "big")
    return op & 15, exact(sock, n)


class Fixture(unittest.TestCase):
    protocols = ()
    csrf = False
    defaults = False
    tight = False
    short_io = False
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.work = Path(tmp.name)
        cls.cert, cls.key = cls.work / "crt", cls.work / "key"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-nodes",
                        "-pkeyopt", "ec_paramgen_curve:prime256v1", "-days", "1",
                        "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1",
                        "-out", cls.cert, "-keyout", cls.key], check=True, capture_output=True)
        cls.tls = ssl.create_default_context(cafile=str(cls.cert))
        cls.tls.set_alpn_protocols(["h2", "http/1.1"])
        env = os.environ.copy()
        if env.get("SQUEEZE_TEST_SANDBOX"):
            env["SQGI_JIT"] = "0"
        cls.proc = subprocess.Popen(["sqgi", ROOT / "tests/fixture.nut", cls.cert, cls.key, *cls.protocols],
                                    cwd=tmp.name, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, bufsize=0,
                                    env=dict(env, G_DEBUG="fatal-warnings",
                                             SQUEEZE_SHORT_IO="1" if cls.short_io else "0",
                                             SQUEEZE_TIGHT="1" if cls.tight else "0",
                                             SQUEEZE_CSRF="1" if cls.csrf else "0",
                                             SQUEEZE_DEFAULTS="1" if cls.defaults else "0"))
        cls.addClassCleanup(cls.cleanup_server)
        cls.port, cls.secure = map(int, read_status(cls.proc).split())

    @classmethod
    def cleanup_server(cls):
        running = cls.proc.poll() is None
        if running:
            cls.proc.terminate()
        out = cls.proc.communicate(timeout=5)[0]
        expected = (0, 1 if os.name == "nt" else -15) if running else (0,)
        if out or cls.proc.returncode not in expected:
            raise AssertionError((cls.proc.returncode, out.decode(errors="replace")))

    def connect(self, secure=False):
        sock = socket.create_connection(("127.0.0.1", self.secure if secure else self.port), 4)
        return self.tls.wrap_socket(sock, server_hostname="localhost") if secure else sock

    def request(self, data=GET, secure=False, method="GET"):
        with self.connect(secure) as sock:
            sock.sendall(data)
            return response(sock, method)

    def release_waiter(self):
        self.assertEqual(self.request(GET.replace(b"/ ", b"/release "))[2], b"released")

    def closed(self, sock):
        try:
            self.assertEqual(sock.recv(1), b"")
        except ConnectionResetError:
            pass

    def work_stats(self):
        return json.loads(self.request(GET.replace(b"/ ", b"/work "))[2])

    def wait_for_work(self, stage, active):
        deadline = time.monotonic() + 2
        while self.work_stats()[stage]["active"] != active:
            if time.monotonic() >= deadline:
                self.fail(f"{stage} did not reach {active}")
            time.sleep(.01)

    def wait_for_buffers(self, *, readers=0, incoming=0, native=0, outgoing=0):
        deadline = time.monotonic() + 2
        expected = dict(requestBytes=incoming, outputBytes=outgoing, uploadPeers=int(bool(incoming)),
                        downloadPeers=int(bool(outgoing)), codecBytes=native)
        while True:
            stats = self.work_stats()
            if stats["bodyReaders"]["active"] == readers and stats["buffers"] == expected:
                self.assertEqual(stats["bodyReaders"]["peers"], int(bool(readers)))
                return stats["completedUploads"]
            if time.monotonic() >= deadline:
                self.fail(f"expected {readers} readers and {expected}, got {stats}")
            time.sleep(.01)

    @contextlib.contextmanager
    def uploading(self):
        with self.connect() as first:
            first.sendall(POST + b"Origin: http://localhost\r\nExpect: 100-continue\r\nContent-Length: 1\r\n\r\n")
            self.assertIn(b"100 Continue", head(first))
            yield
            first.sendall(b"a")
            self.assertEqual(response(first)[2], b"a")
        self.wait_for_work("bodyReaders", 0)


class TightAdmission(Fixture):
    tight = True

    def test_handshakes(self):
        self.wait_for_work("handshakes", 0)
        with socket.create_connection(("127.0.0.1", self.secure), 4):
            self.wait_for_work("handshakes", 1)
            with socket.create_connection(("127.0.0.1", self.secure), 4) as second:
                self.closed(second)
            self.assertEqual(self.work_stats()["handshakes"]["peerRejected"], 1)
        self.wait_for_work("handshakes", 0)
        self.assertEqual(self.request(GET, True)[0], 200)

    def test_minimum_version(self):
        ctx = ssl.create_default_context(cafile=str(self.cert))
        ctx.minimum_version = ctx.maximum_version = ssl.TLSVersion.TLSv1_2
        with socket.create_connection(("127.0.0.1", self.secure), 4) as raw:
            try:
                with ctx.wrap_socket(raw, server_hostname="localhost") as sock:
                    sock.sendall(GET)
                    self.closed(sock)
            except (ssl.SSLError, ConnectionResetError, BrokenPipeError):
                pass
        self.wait_for_work("handshakes", 0)
        with self.connect(True) as sock:
            self.assertEqual(sock.version(), "TLSv1.3")
            sock.sendall(GET)
            self.assertEqual(response(sock)[0], 200)

    def test_uploads(self):
        with self.uploading():
            with self.connect() as second:
                second.sendall(POST + b"Expect: 100-continue\r\nContent-Length: 1\r\n\r\n")
                self.assertTrue(head(second).startswith(b"HTTP/1.1 429 "))
            self.assertEqual(self.request()[2], b"ok")
            self.assertEqual(self.work_stats()["bodyReaders"]["peerRejected"], 1)
        with self.uploading():
            self.assertEqual(self.work_stats()["bodyReaders"]["active"], 1)


class Recovery(Fixture):
    tight = True

    def test_cancelled_uploads(self):
        for secure in (False, True):
            for chunked in (False, True):
                with self.subTest(tls=secure, chunked=chunked):
                    before = self.wait_for_buffers()
                    with self.connect(secure) as first:
                        framing = b"Transfer-Encoding: chunked" if chunked else b"Content-Length: 4"
                        first.sendall(POST + b"Expect: 100-continue\r\n" + framing + b"\r\n\r\n")
                        self.assertIn(b"100 Continue", head(first))
                        first.sendall(b"4\r\nab" if chunked else b"ab")
                        self.assertEqual(self.wait_for_buffers(readers=1, incoming=4), before)
                        self.assertEqual(self.request(GET, not secure)[2], b"ok")
                    self.assertEqual(self.wait_for_buffers(), before)
                    body = b"done"
                    status, _, reply = self.request(POST + b"Content-Length: 4\r\n\r\n" + body, secure)
                    self.assertEqual((status, reply), (200, body))
                    self.assertEqual(self.wait_for_buffers(), before + 1)

    def test_handshake_timeout_preserves_existing_connection(self):
        with self.connect(True) as established:
            self.wait_for_work("handshakes", 0)
            with socket.create_connection(("127.0.0.1", self.secure), 4) as pending:
                self.wait_for_work("handshakes", 1)
                established.sendall(GET)
                self.assertEqual(response(established)[2], b"ok")
                self.closed(pending)
            self.wait_for_work("handshakes", 0)
            established.sendall(GET)
            self.assertEqual(response(established)[2], b"ok")
        self.assertEqual(self.request(GET, True)[2], b"ok")

    def test_client_certificate_check_cancelled(self):
        # A client rejecting the temporary server certificate must not
        # consume the sole handshake slot after closing.
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        with self.assertRaises(ssl.SSLCertVerificationError):
            with socket.create_connection(("127.0.0.1", self.secure), 4) as raw:
                with ctx.wrap_socket(raw, server_hostname="localhost"):
                    self.fail("unexpected trust in ephemeral certificate")
        self.wait_for_work("handshakes", 0)
        self.assertEqual(self.request(GET, True)[2], b"ok")


class TransportDeadlines(Fixture):
    short_io = True

    def test_waiting_for_headers(self):
        for secure in (True, False):
            with self.subTest(secure=secure), self.connect(secure) as sock:
                sock.sendall(b"GET / HTTP/1.1\r\n")
                self.closed(sock)
            self.assertEqual(self.request(GET, secure)[2], b"ok")

    def test_partial_upload_deadline(self):
        for secure in (True, False):
            for chunked in (True, False):
                with self.subTest(secure=secure, chunked=chunked), self.connect(secure) as sock:
                    before = self.wait_for_buffers()
                    framing = b"Transfer-Encoding: chunked" if chunked else b"Content-Length: 4"
                    sock.sendall(POST + framing + b"\r\n\r\n" + (b"4\r\na" if chunked else b"a"))
                    self.assertEqual(self.wait_for_buffers(readers=1, incoming=4), before)
                    self.closed(sock)
                    self.assertEqual(self.wait_for_buffers(), before)
                self.assertEqual(self.request(GET, secure)[2], b"ok")

    def test_websocket_idle_deadline(self):
        for secure in (True, False):
            with self.subTest(secure=secure), self.connect(secure) as sock:
                sock.sendall(WS + b"\r\n")
                self.assertIn(b"101 Switching Protocols", head(sock))
                self.closed(sock)
            self.assertEqual(self.request(GET, secure)[2], b"ok")


class SecureDefaults(Fixture):
    defaults = True

    def test_response_storage(self):
        for tls, port in [(False, self.port), (True, self.secure)]:
            get = GET.replace(b"localhost", f"localhost:{port}".encode())
            for path, status, policy in [(b"/", 200, "no-store"), (b"/public", 200, "public, max-age=60"),
                                         (b"/asset", 200, "no-cache"), (b"/bad-status", 500, "no-store"),
                                         (b"/raw-cookie", 500, "no-store"), (b"/blocked", 403, "no-store")]:
                raw = get.replace(b"/ ", path + b" ")
                for field in (b"", b"Cookie: theme=light\r\n", b"Authorization: Example\r\n"):
                    code, h, body = self.request(raw[:-2] + field + b"\r\n", tls)
                    self.assertEqual(code, status)
                    self.assertEqual(h.get_all("Cache-Control"), ["no-store" if field else policy])
                    if not field and policy != "no-store":
                        keys = "Accept-Encoding, " if path == b"/asset" else ""
                        self.assertEqual(h.get_all("Vary"), [keys + "Cookie, Authorization"])
                    self.assertEqual(h["Cross-Origin-Opener-Policy"], "same-origin")
                    self.assertEqual(h["Cross-Origin-Resource-Policy"], "same-origin")
                    if status == 500:
                        self.assertEqual((body, h["Set-Cookie"], h["X-Original"]), (b"", None, None))

    def test_no_policy_call(self):
        for tls, port in [(False, self.port), (True, self.secure)]:
            for name in ("localhost", "127.0.0.1"):
                authority = f"{name}:{port}".encode()
                for path, expected in [(b"/", 200), (b"/blocked", 403), (b"/invalid", 500)]:
                    raw = GET.replace(b"localhost", authority).replace(b"/ ", path + b" ")
                    code, h, _ = self.request(raw, tls)
                    self.assertEqual(code, expected)
                    self.assertEqual(h["Content-Security-Policy"], DEFAULT_CSP)
                    self.assertEqual(h["X-Frame-Options"], "DENY")
                    self.assertEqual(h["X-Content-Type-Options"], "nosniff")
                    self.assertEqual(h["Referrer-Policy"], "no-referrer")
                    self.assertNotIn("Strict-Transport-Security", h)
                    self.assertNotIn("Access-Control-Allow-Origin", h)
            for name in (f"other.test:{port}", "localhost:1"):
                self.assertEqual(self.request(GET.replace(b"localhost", name.encode()), tls)[0], 421)
        self.assertEqual(self.request(b"GET / HTTP/1.0\r\n\r\n")[0], 200)

    def test_origins_before_continue_and_upgrade(self):
        for tls, port in [(False, self.port), (True, self.secure)]:
            authority = f"localhost:{port}".encode()
            origin = (b"https://" if tls else b"http://") + authority
            post = POST.replace(b"localhost", authority)
            ws = WS.replace(b"/ws", b"/same").replace(b"localhost", authority)
            for value in (None, b"null", b"https://other.test", b"http://localhost:1"):
                field = b"" if value is None else b"Origin: " + value + b"\r\n"
                with self.connect(tls) as s:
                    s.sendall(post + field + b"Expect: 100-continue\r\nContent-Length: 1\r\n\r\n")
                    self.assertTrue(head(s).startswith(b"HTTP/1.1 403"))
                self.assertEqual(self.request(ws + field + b"\r\n", tls)[0], 403)
            field = b"Origin: " + origin + b"\r\n"
            self.assertEqual(self.request(post + field + b"Content-Length: 1\r\n\r\nx", tls)[2], b"x")
            with self.connect(tls) as s:
                s.sendall(ws + field + b"\r\n")
                self.assertTrue(head(s).startswith(b"HTTP/1.1 101"))
                s.sendall(frame(8, b""))
                self.assertEqual(read_frame(s), (8, b""))


class BrowserPolicy(Fixture):
    csrf = True

    def test_tls_headers_and_cookies(self):
        for tls in (False, True):
            for path in (b"/", b"/blocked", b"/missing", b"/invalid"):
                _, h, _ = self.request(GET.replace(b"/ ", path + b" "), tls)
                self.assertEqual(h["Content-Security-Policy"], DEFAULT_CSP)
                self.assertEqual(h["X-Frame-Options"], "DENY")
                self.assertEqual(h["X-Content-Type-Options"], "nosniff")
                self.assertEqual(h["Referrer-Policy"], "no-referrer")
                self.assertEqual(h["Strict-Transport-Security"], "max-age=31536000" if tls else None)
        raw = GET.replace(b"/ ", b"/browser ")
        code, h, body = self.request(raw, True)
        self.assertEqual((code, body), (200, b"browser"))
        self.assertEqual(h.get_all("Cache-Control"), ["no-store"])
        self.assertEqual(h.get_all("Set-Cookie"), [
            "__Host-demo=sample; Path=/; Secure; HttpOnly; SameSite=Lax",
            "old=; Path=/; Max-Age=0; Secure; HttpOnly; SameSite=Lax"])
        code, h, _ = self.request(raw)
        self.assertEqual((code, h["Set-Cookie"]), (500, None))

    def test_origin_check_precedes_body(self):
        for tls in (False, True):
            origin = b"https://localhost" if tls else b"http://localhost"
            for field in (b"", b"Origin: null\r\n", b"Origin: https://ui.example.test\r\n"):
                with self.connect(tls) as s:
                    s.sendall(POST + field + b"Expect: 100-continue\r\nContent-Length: 1\r\n\r\n")
                    self.assertTrue(head(s).startswith(b"HTTP/1.1 403"))
                    self.closed(s)
            code, _, body = self.request(POST + b"Origin: " + origin + b"\r\nContent-Length: 1\r\n\r\nx", tls)
            self.assertEqual((code, body), (200, b"x"))

    def test_cors_preflight_and_caching(self):
        field = b"Origin: https://ui.example.test\r\n"
        raw = (b"OPTIONS /asset HTTP/1.1\r\nHost: localhost\r\n" + field +
               b"Access-Control-Request-Method: GET\r\nAccess-Control-Request-Headers: X-Requested-With\r\n\r\n")
        code, h, body = self.request(raw, True)
        self.assertEqual((code, body), (204, b""))
        self.assertEqual(h["Access-Control-Allow-Methods"], "GET")
        self.assertEqual(h["Access-Control-Allow-Headers"], "x-requested-with")
        self.assertEqual(h["Access-Control-Allow-Credentials"], "true")
        self.assertEqual(h["Access-Control-Allow-Origin"], "https://ui.example.test")
        self.assertEqual(h["Vary"], "Origin, Access-Control-Request-Method, Access-Control-Request-Headers")
        code, h, _ = self.request(raw.replace(b"X-Requested-With", b"X-Other"), True)
        self.assertEqual((code, h["Access-Control-Allow-Origin"]), (403, None))
        code, h, _ = self.request(GET.replace(b"/ ", b"/asset ")[:-2] + field + b"\r\n", True)
        self.assertEqual((code, h["Vary"]), (200, "Accept-Encoding, Origin"))
        self.assertEqual(h["Access-Control-Expose-Headers"], "etag")


class HTTP(Fixture):
    def test_route_rate_policy(self):
        code, _, body = self.request(GET.replace(b"/ ", b"/limited/one "))
        self.assertEqual((code, body), (200, b"127.0.0.1"))
        second = GET.replace(b"/ ", b"/limited/two?x=1 ").replace(
            b"Host:", b"X-Forwarded-For: 192.0.2.1\r\nHost:")
        code, fields, body = self.request(second, True)
        self.assertEqual((code, fields["Connection"], body), (429, "close", b""))
        self.assertIn(int(fields["Retry-After"]), range(1, 61))
        self.assertEqual(self.request()[0], 200)

    def test_shared_request_bytes(self):
        # The interim reply marks the point at which the reservation exists.
        with self.connect() as first:
            first.sendall(POST + b"Content-Length: 65536\r\nExpect: 100-continue\r\n\r\n")
            self.assertTrue(head(first).startswith(b"HTTP/1.1 100"))
            with self.connect(True) as second:
                second.sendall(POST + b"Content-Length: 1\r\nExpect: 100-continue\r\n\r\n")
                self.assertTrue(head(second).startswith(b"HTTP/1.1 503"))
                self.closed(second)
            data = bytes(range(256)) * 256
            first.sendall(data)
            self.assertEqual(response(first)[2], data)
        self.assertEqual(self.request(POST + b"Content-Length: 1\r\n\r\nx", True)[2], b"x")

    def test_routing(self):
        for tls in [False, True]:
            code, headers, body = self.request(GET.replace(b"/ ", b"/users/20?z=2 "), tls)
            self.assertEqual((code, headers["Content-Type"]), (200, "application/json"))
            self.assertEqual(json.loads(body), {"id": "20", "query": "z=2", "secure": tls})
        for path, expected in [(b"blocked", 403), (b"empty", 204), (b"missing", 404),
                               (b"error", 500), (b"invalid", 500)]:
            code, _, body = self.request(GET.replace(b"/ ", b"/" + path + b" "))
            self.assertEqual(code, expected, path)
            self.assertNotIn(b"private", body)
        for method, status in [(b"HEAD", 200), (b"OPTIONS", 204), (b"PUT", 405)]:
            code, h, body = self.request(GET.replace(b"GET", method), method=method.decode())
            self.assertEqual(code, status)
            if method == b"HEAD":
                self.assertEqual((h["Content-Length"], body), ("2", b""))
            else:
                self.assertEqual(h["Allow"], "GET, HEAD, OPTIONS")

    def test_https(self):
        with self.connect(True) as s:
            self.assertEqual(s.selected_alpn_protocol(), "http/1.1")
            s.sendall(GET)
            self.assertEqual(response(s)[2], b"ok")
        with socket.create_connection(("127.0.0.1", self.secure), 3) as s:
            s.sendall(GET)
            try:
                self.assertFalse(s.recv(100).startswith(b"HTTP/"))
            except ConnectionResetError:
                pass

    def test_http10_and_persistence(self):
        with self.connect() as s:
            s.sendall(b"GET / HTTP/1.0\r\nHost: localhost\r\n\r\n")
            self.assertTrue(head(s).startswith(b"HTTP/1.0 200"))
            self.assertEqual(exact(s, 2), b"ok")
            self.closed(s)
        with self.connect() as s:
            s.sendall(GET * 4)
            for i in range(4):
                headers = head(s)
                self.assertEqual(b"Connection: close" in headers, i == 3)
                self.assertEqual(exact(s, 2), b"ok")
            self.closed(s)

    def test_segmented_and_binary(self):
        body = bytes(range(256)) * 256
        for tls in [False, True]:
            with self.connect(tls) as s:
                for chunk in [POST[:7], POST[7:], b"Content-Length: 65536\r", b"\n\r", b"\n", body]:
                    s.sendall(chunk)
                self.assertEqual(response(s)[2], body)

    def test_chunked(self):
        with self.connect() as s:
            s.sendall(POST + b"Transfer-Encoding: chunked\r\n\r\n1\r\na\r\n2\r\n\x00b\r\n0\r\n\r\n" + GET)
            self.assertIn(b"Content-Length: 3", head(s))
            self.assertEqual(exact(s, 3), b"a\x00b")
            self.assertEqual(response(s)[2], b"ok")
        code, h, body = self.request(GET.replace(b"/ ", b"/stream "))
        self.assertEqual((code, h["Transfer-Encoding"], body), (200, "chunked", b"a\x00b"))

    def test_expect_continue(self):
        with self.connect() as s:
            s.sendall(POST + b"Expect: 100-continue\r\nContent-Length: 3\r\n\r\n")
            self.assertEqual(head(s), b"HTTP/1.1 100 Continue\r\n\r\n")
            s.sendall(b"abc")
            self.assertEqual(response(s)[2], b"abc")

    def test_assets(self):
        def asset(extra=b""):
            return self.request(GET.replace(b"/ ", b"/asset ")[:-2] + extra + b"\r\n")

        status, h, data = asset()
        self.assertEqual((status, data), (200, b"0123456789"))
        self.assertIn("GMT", h["Date"])
        tag = h["ETag"].encode()
        self.assertEqual(asset(b"If-None-Match: W/" + tag + b"\r\n")[0], 304)
        for req, expected in [(b"3-5", b"345"), (b"-2", b"89"), (b"8-", b"89"), (b"7-99", b"789")]:
            code, headers, payload = asset(b"Range: bytes=" + req + b"\r\n")
            self.assertEqual((code, payload), (206, expected))
            self.assertIn("/10", headers["Content-Range"])
        self.assertEqual(asset(b"Range: BYTES=2-2147483648\r\n")[2], b"23456789")
        self.assertEqual(asset(b"Range: bytes=-2147483648\r\n")[2], data)
        self.assertEqual(asset(b"Range: bytes=10-\r\n")[0], 416)
        self.assertEqual(asset(b"Range: bytes=-0\r\n")[0], 416)
        self.assertEqual(asset(b"Range: bytes=3-5\r\nIf-Range: other\r\n")[0], 200)
        _, headers, body = asset(b"Accept-Encoding: br, gzip;q=0.8\r\n")
        self.assertEqual(headers["Content-Encoding"], "gzip")
        self.assertNotEqual(headers["ETag"], tag.decode())
        self.assertEqual(gzip.decompress(body), data)
        self.assertEqual(gzip.decompress(asset(b"Accept-Encoding: gzip;q=1.\r\n")[2]), data)
        self.assertEqual(asset(b"Accept-Encoding: gzip;q=0\r\n")[2], data)

    def test_json(self):
        for data, status in [(b'{"a":2}', 200), (b"{", 400)]:
            code, _, payload = self.request(POST.replace(b"/echo", b"/json") +
                                             b"Content-Length: %d\r\n\r\n" % len(data) + data)
            self.assertEqual(code, status)
            if status == 200:
                self.assertEqual(json.loads(payload), {"a": 2})

    def test_reject_and_close(self):
        chunked = POST + b"Transfer-Encoding: chunked\r\n\r\n"
        cases = [(b"GET / HTTP/1.1\n", 400), (b"GET / HTTP/1.1\r\n\r\n", 400),
                 (POST + b"X: a\x00b\r\n\r\n", 400), (POST + b"X: " + b"z"*1025, 431),
                 (POST + b"X: x\r\n"*21 + b"\r\n", 431),
                 (POST + b"Expect: 100-continue\r\nContent-Length: 65537\r\n\r\n", 413),
                 (POST + b"Expect: bad\r\n\r\n", 417),
                 (POST + b"Content-Length: 0\r\nTransfer-Encoding: chunked\r\n\r\n", 400),
                 (chunked + b"10001\r\n", 413), (chunked + b"1\r\na\n\n", 400),
                 (chunked + b"1\r\na\r\n"*5 + b"0\r\n\r\n", 413),
                 (chunked + b"0\r\nX: trailer\r\n\r\n", 400)]
        for data, status in cases:
            with self.subTest(status=status, prefix=data[:70]), self.connect() as s:
                s.sendall(data + GET)
                code, headers, body = response(s)
                self.assertEqual((code, headers["Connection"], body), (status, "close", b""))
                self.closed(s)

    def test_parallel_async(self):
        with self.connect() as s:
            s.sendall(GET.replace(b"/ ", b"/wait "))
            self.assertEqual(self.request()[2], b"ok")
            self.release_waiter()
            self.assertEqual(response(s)[2], b"ready")

    def test_deadlines(self):
        with contextlib.ExitStack() as stack:
            sockets = [stack.enter_context(self.connect()) for _ in range(3)]
            sockets[0].sendall(b"GET /")
            sockets[1].sendall(POST + b"Content-Length: 10\r\n\r\na")
            sockets[2].sendall(GET.replace(b"/ ", b"/hang "))
            time.sleep(.45)
            sockets[0].sendall(b" ")
            for s in sockets:
                self.closed(s)
        self.assertEqual(self.request(GET.replace(b"/ ", b"/active "))[2], b"1")

    def test_z_shutdown(self):
        self.assertEqual(self.request(GET.replace(b"/ ", b"/done "))[2], b"bye")
        self.assertEqual(self.proc.wait(timeout=4), 0)


# This test needs every connection slot. Give it its own listener so async
# teardown of an earlier test cannot still occupy one of those slots.
class ConnectionBudget(Fixture):
    def test_connection_budget(self):
        with contextlib.ExitStack() as stack:
            sockets = [stack.enter_context(self.connect()) for _ in range(8)]
            for s in sockets:
                s.sendall(GET)
                self.assertEqual(response(s)[2], b"ok")
            with self.connect() as extra:
                self.closed(extra)
            # Wait for the server to observe EOF before testing slot reuse.
            for s in sockets:
                s.shutdown(socket.SHUT_WR)
                self.closed(s)
        self.assertEqual(self.request()[2], b"ok")


class HandlerBudget(Fixture):
    def test_handler_budget(self):
        with contextlib.ExitStack() as stack:
            sockets = []
            for _ in range(5):
                s = stack.enter_context(self.connect())
                sockets.append(s)
                s.sendall(GET.replace(b"/ ", b"/hold "))
                self.assertEqual(read_status(self.proc, 2), b"entered")
            self.assertEqual(self.request()[0], 503)
            for s in sockets:
                self.closed(s)
                self.assertEqual(read_status(self.proc, 2), b"released")
        self.assertEqual(self.request()[0], 200)


class WebSocket(Fixture):
    def upgrade(self, s, request=WS, early=b""):
        s.sendall(request + b"\r\n" + early)
        headers = head(s)
        self.assertIn(b"101 Switching Protocols", headers)
        self.assertIn(b"Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", headers)
        return headers

    def test_roundtrip(self):
        for tls in [False, True]:
            with self.connect(tls) as s:
                self.upgrade(s, early=frame(1, "🐿".encode()))
                self.assertEqual(read_frame(s), (1, "🐿".encode()))
                for n in [0, 125, 126, 256, 65535, 65536]:
                    payload = (bytes(range(256)) * 256)[:n]
                    s.sendall(frame(2, payload))
                    self.assertEqual(read_frame(s), (2, payload))
                s.sendall(frame(8, b"\x03\xe8bye"))
                self.assertEqual(read_frame(s), (8, b"\x03\xe8bye"))
                self.closed(s)

    def test_socket_quota(self):
        with self.connect() as first, self.connect(True) as second:
            self.upgrade(first)
            self.upgrade(second)
            self.assertEqual(self.request(WS + b"\r\n")[0], 429)
            self.assertEqual(self.request()[0], 200)
            first.sendall(frame(8))
            self.assertEqual(read_frame(first), (8, b""))
            self.closed(first)
            with self.connect() as replacement:
                self.upgrade(replacement)
                for peer in (replacement, second):
                    peer.sendall(frame(8))
                    self.assertEqual(read_frame(peer), (8, b""))
                    self.closed(peer)

    def test_fragments_and_ping(self):
        with self.connect() as s:
            self.upgrade(s)
            s.sendall(frame(1, b"a\xc2", False) + frame(9, b"ping") + frame(0, b"\xa2"))
            self.assertEqual(read_frame(s), (10, b"ping"))
            self.assertEqual(read_frame(s), (1, b"a\xc2\xa2"))

    def test_subprotocol_and_origins(self):
        chat = WS.replace(b"/ws", b"/chat") + b"Sec-WebSocket-Protocol: other, chat\r\n"
        with self.connect() as s:
            headers = self.upgrade(s, chat + b"Origin: https://example.test\r\n")
            self.assertIn(b"Sec-WebSocket-Protocol: chat", headers)
        for req, status in [(chat, 403), (WS + b"Origin: https://other.test\r\n", 403),
                            (WS.replace(b"/ws", b"/blocked"), 403),
                            (WS.replace(b"13", b"12"), 426), (WS.replace(b"GET", b"POST"), 400),
                            (WS.replace(b"dGhl", b"XX"), 400), (WS.replace(b"/ws", b"/other"), 404)]:
            self.assertEqual(self.request(req + b"\r\n")[0], status)

    def test_invalid_messages(self):
        cases = [(b"\x81\x00", 1002), (b"\xc1\x80", 1002), (frame(3), 1002),
                 (frame(0), 1002), (frame(9, b"x", False), 1002), (frame(8, b"a"), 1002),
                 (frame(8, b"\x03\xed"), 1002), (frame(8, b"\x03\xe8\xff"), 1007),
                 (frame(1, b"\xc0\x80"), 1007), (frame(1, b"a", False) + frame(2), 1002),
                 (b"\x82\xfe\x00\x01", 1002), (b"\x82\xff" + struct.pack(">Q", 65537), 1009),
                 (frame(1, b"", False) + frame(0, b"", False)*3 + frame(0), 1009)]
        for data, code in cases:
            with self.subTest(data=data), self.connect() as s:
                self.upgrade(s)
                s.sendall(data)
                self.assertEqual(read_frame(s), (8, struct.pack(">H", code)))
                self.closed(s)


if __name__ == "__main__":
    unittest.main(verbosity=2)

"""Run the GIO reverse proxy against two independent loopback origins."""
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import unittest

from fixture_io import read_status

ROOT = Path(__file__).resolve().parents[1]
HTTP2 = "--http2" in sys.argv
LARGE = bytes(range(256)) * 1024


resume = threading.Event()
closed = threading.Event()


class Backend(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def serve(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if self.path in ("/hold", "/busy"):
            self.close_connection = True
            self.send_response(200)
            self.send_header("Content-Length", "1")
            self.end_headers()
            if self.path == "/hold":
                resume.wait(10)
                self.wfile.write(b"x")
            else:
                self.connection.settimeout(5)
                if not self.connection.recv(1):
                    closed.set()
            return
        if self.path == "/socket":
            self.close_connection = True
            self.wfile.write(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                             b"Connection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n"
                             b"Sec-WebSocket-Protocol: chat\r\n\r\n\x81\x02hi")
            data = self.rfile.read(8)
            if data == b"\x81\x82abcd" + bytes([ord("o") ^ 97, ord("k") ^ 98]):
                self.wfile.write(b"\x81\x02ok")
            if self.rfile.read(6) == b"\x88\x80abcd":
                self.wfile.write(b"\x88\x00")
            return
        if self.path == "/delay":
            time.sleep(1)
            self.close_connection = True
            return
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", f"http://127.0.0.1:{self.server.server_port}/next?q=1")
            self.send_header("Set-Cookie", "a=1; Path=/; HttpOnly")
            self.send_header("Set-Cookie", "b=2; Secure; SameSite=Lax")
            body = b""
        elif self.path == "/domain":
            self.send_response(200)
            self.send_header("Set-Cookie", "theme=dark; Domain=example.com")
            body = b""
        elif self.path == "/binary":
            self.send_response(200)
            body = LARGE
        elif self.path == "/tiny-chunks":
            self.send_response(200)
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            self.wfile.write(b"1\r\nx\r\n" * 257 + b"0\r\n\r\n")
            return
        elif self.path == "/chunks":
            self.send_response(200)
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            self.wfile.write(b"3\r\na\x00b\r\n3\r\nxyz\r\n0\r\n\r\n")
            return
        elif self.path == "/progress":
            self.wfile.write(b"HTTP/1.1 103 Early Hints\r\nX-Interim: yes\r\n\r\n")
            self.send_response(200)
            self.send_header("Transfer-Encoding", "chunked")
            self.send_header("Trailer", "X-Finished")
            self.end_headers()
            self.wfile.write(b"40000;part=1\r\n" + LARGE + b"\r\n0\r\nX-Finished: yes\r\n\r\n")
            return
        elif self.path == "/until-close":
            self.close_connection = True
            self.wfile.write(b"HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\n\r\nhello")
            return
        elif self.path == "/early-end":
            self.close_connection = True
            self.wfile.write(b"HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nshort")
            return
        elif self.path == "/bad-status":
            self.close_connection = True
            self.wfile.write(b"not an HTTP response\r\n\r\n")
            return
        elif self.path == "/empty":
            self.send_response(204)
            self.end_headers()
            return
        elif self.path in ("/download", "/mismatch"):
            self.send_response(200)
            self.send_header("X-Accel-Redirect", "/files/download")
            self.send_header("Content-Type", "application/zip")
            body = b"ignored"
        elif self.path == "/echo":
            self.send_response(201)
            self.send_header("Content-Type", self.headers.get("Content-Type", "text/plain"))
        else:
            self.send_response(404 if self.path == "/missing" else 200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Security-Policy", "default-src 'none'")
            body = json.dumps({
                "service": self.server.service,
                "peer_port": self.client_address[1],
                "path": self.path,
                "method": self.command,
                "headers": {k.lower(): v for k, v in self.headers.items()},
            }).encode()
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    do_HEAD = do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = serve


class Proxy(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        ports = []
        for service in ["logs", "cloud"]:
            backend = ThreadingHTTPServer(("127.0.0.1", 0), Backend)
            backend.service = service
            threading.Thread(target=backend.serve_forever, daemon=True).start()
            cls.addClassCleanup(backend.server_close)
            cls.addClassCleanup(backend.shutdown)
            ports.append(str(backend.server_port))
        unused = socket.socket()
        cls.addClassCleanup(unused.close)
        unused.bind(("127.0.0.1", 0))
        ports.append(str(unused.getsockname()[1]))
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cert, key = Path(tmp.name) / "cert.pem", Path(tmp.name) / "key.pem"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-nodes", "-days", "1",
                        "-pkeyopt", "ec_paramgen_curve:prime256v1", "-subj", "/CN=logs.example.com",
                        "-addext", "subjectAltName=DNS:logs.example.com,DNS:cloud.example.com",
                        "-out", cert, "-keyout", key], check=True, capture_output=True)
        cls.backend_port = ports[0]
        cls.tls = ssl.create_default_context(cafile=str(cert))
        cls.proc = subprocess.Popen(["sqgi", ROOT / "tests/proxy.nut", cert, key, *ports,
                                     *(["h2"] if HTTP2 else [])], stdout=subprocess.PIPE,
                                    cwd=tmp.name, env=dict(os.environ, G_DEBUG="fatal-warnings"))
        cls.addClassCleanup(cls.cleanup)
        cls.port = int(read_status(cls.proc))

    @classmethod
    def cleanup(cls):
        cls.proc.terminate()
        cls.proc.communicate(timeout=5)

    def setUp(self):
        self.conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        self.conn.connect()
        self.conn.sock = self.tls.wrap_socket(self.conn.sock, server_hostname="logs.example.com")
        self.addCleanup(self.conn.close)

    def request(self, service, path="/", method="GET", data=None, status=200, **headers):
        host = f"{service}.example.com:{self.port}"
        self.conn.request(method, path, data, {"Host": host, "Origin": "https://" + host, **headers})
        with self.conn.getresponse() as response:
            content = response.read()
            self.assertEqual(response.status, status, (path, content[:120]))
            return content, response.headers

    def test_route_handler(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "download").write_bytes(LARGE)
            (root / ".hidden").write_bytes(b"hidden")
            (root / "nested").mkdir()
            (root / "nested/data").write_bytes(b"ok")
            if os.name != "nt":
                (root / "alias").symlink_to("download")
                (root / "nested/link").symlink_to("../download")
            with subprocess.Popen(["sqgi", ROOT / "tests/proxy-route.nut", self.backend_port, root],
                                  stdout=subprocess.PIPE, cwd=root) as proc:
                try:
                    port = int(read_status(proc))

                    def fetch(path, status=200, method="GET", data=None, **headers):
                        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
                        try:
                            conn.request(method, path, data, headers)
                            with conn.getresponse() as r:
                                result = r.read()
                                self.assertEqual(r.status, status, (path, result[:128]))
                                return result, r.headers
                        finally:
                            conn.close()

                    self.assertEqual(fetch("/ready")[0], b"ready")
                    fetch("/only", 405)
                    data, fields = fetch("/mapped?x=%2B", Cookie="private", **{
                        "X-Signature": "signed", "X-Forwarded-For": "unused"})
                    upstream = json.loads(data)
                    self.assertEqual(upstream["path"], "/inspect?x=%2B")
                    self.assertEqual(upstream["headers"]["x-signature"], "signed")
                    self.assertEqual(upstream["headers"]["x-forwarded-for"], "127.0.0.1")
                    self.assertEqual(upstream["headers"]["x-forwarded-proto"], "http")
                    self.assertNotIn("cookie", upstream["headers"])
                    data, fields = fetch("/echo", 201, "POST", b"raw\0body", **{"Content-Type": "application/octet-stream"})
                    self.assertEqual(data, b"raw\0body")
                    self.assertEqual(fields["Content-Type"], "application/octet-stream")
                    self.assertEqual(fetch("/tiny-chunks")[0], b"x" * 257)
                    self.assertEqual(fetch("/chunks")[0], b"a\0bxyz")
                    self.assertEqual(fetch("/until-close")[0], b"hello")
                    self.assertEqual(fetch("/empty", 204)[0], b"")
                    self.assertNotIn("Set-Cookie", fetch("/redirect", 302)[1])
                    fetch("/delay", 504)
                    for path in ("/binary", "/progress", "/early-end", "/bad-status", "/mismatch"):
                        fetch(path, 502)
                    for path in ("/.hidden", "/alias", "/nested/link"):
                        fetch(path, 404)
                    self.assertEqual(fetch("/nested/data")[0], b"ok")
                    data, fields = fetch("/download")
                    self.assertEqual(data, LARGE)
                    self.assertNotIn("X-Accel-Redirect", fields)
                    self.assertEqual(fields["Content-Type"], "application/zip")
                    self.assertEqual(int(fetch("/download", method="HEAD")[1]["Content-Length"]), len(LARGE))
                    fetch("/download", 304, **{"If-None-Match": fields["ETag"]})
                    self.assertEqual(fetch("/download", 206, Range="bytes=3-5")[0], LARGE[3:6])
                    fetch("/download", 416, Range="bytes=1000000-")
                finally:
                    proc.terminate()

    def test_busy_producer_releases_upstream(self):
        # Four responses occupy the per-peer producer budget. A fifth
        # upstream has sent headers but its producer will never start.
        resume.clear()
        closed.clear()
        streams = []
        try:
            for _ in range(4):
                client = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
                self.addCleanup(client.close)
                client.connect()
                client.sock = self.tls.wrap_socket(client.sock, server_hostname="logs.example.com")
                client.request("GET", "/hold", headers={"Host": f"logs.example.com:{self.port}"})
                reply = client.getresponse()
                streams.append(reply)
                self.assertEqual(reply.status, 200)
            self.request("logs", "/busy", status=429)
            self.assertTrue(closed.wait(2), "rejected exchange retained the upstream socket")
        finally:
            resume.set()
            for reply in streams:
                with reply:
                    self.assertEqual(reply.read(), b"x")

    def test_websocket_relay(self):
        host = f"socket.example.com:{self.port}"
        raw = self.conn.sock
        hello = (f"GET /socket HTTP/1.1\r\nHost: {host}\r\nOrigin: https://{host}\r\n"
                 "Connection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\n"
                 "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Protocol: chat\r\n\r\n")
        raw.sendall(hello.encode())
        with raw.makefile("rb") as stream:
            self.assertTrue(stream.readline().startswith(b"HTTP/1.1 101 "))
            headers = []
            while (line := stream.readline()) not in (b"", b"\r\n"):
                headers.append(line)
            self.assertIn(b"Sec-WebSocket-Protocol: chat\r\n", headers)
            self.assertEqual(stream.read(4), b"\x81\x02hi")
            raw.sendall(b"\x81\x82abcd" + bytes([ord("o") ^ 97, ord("k") ^ 98]))
            self.assertEqual(stream.read(4), b"\x81\x02ok")
            raw.sendall(b"\x88\x80abcd")
            self.assertEqual(stream.read(2), b"\x88\x00")

    def test_socket_origin(self):
        self.request("socket", "/socket", status=403, **{"Connection": "Upgrade",
                     "Upgrade": "websocket", "Sec-WebSocket-Version": "13",
                     "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ==", "Origin": "https://other.example.com"})

    def test_balance_reuse_and_failover(self):
        rows = [json.loads(self.request("balanced")[0]) for _ in range(4)]
        self.assertEqual([row["service"] for row in rows], ["logs", "cloud"] * 2)
        self.assertEqual(rows[0]["peer_port"], rows[2]["peer_port"])
        self.assertEqual(rows[1]["peer_port"], rows[3]["peer_port"])
        self.assertEqual(json.loads(self.request("failover")[0])["service"], "logs")

    def test_site_policy(self):
        self.request("vpn", status=403)

    def test_site_rate(self):
        self.request("limited")
        self.request("limited", status=429)

    def test_site_headers(self):
        data, headers = self.request("custom", Cookie="private=x", **{"Accept-Encoding": "gzip"})
        backend = json.loads(data)["headers"]
        self.assertNotIn("cookie", backend)
        self.assertEqual(backend["accept-encoding"], "gzip")
        self.assertEqual(headers["Strict-Transport-Security"], "max-age=3600")
        _, headers = self.request("custom", "/redirect", status=302)
        self.assertIsNone(headers.get("Set-Cookie"))
        self.request("custom", "/echo", "POST", b"ok", 201, Origin="https://trusted.example.com")
        self.request("logs", "/echo", "POST", b"ok", 403, Origin="https://trusted.example.com")

    def test_local_backend_authority(self):
        body, _ = self.request("localapp")
        headers = json.loads(body)["headers"]
        self.assertRegex(headers["host"], r"^localhost:[0-9]+$")
        self.assertEqual(headers["origin"], "http://" + headers["host"])
        self.assertEqual(headers["x-forwarded-host"], f"localapp.example.com:{self.port}")
        self.assertEqual(headers["x-forwarded-proto"], "https")

    def test_hosts_on_one_connection(self):
        path = "/v1/%69tems?a=one%20two&b=%32&b=3"
        defaults = {
            "Cache-Control": "no-store",
            "X-Frame-Options": "DENY",
            "X-Content-Type-Options": "nosniff",
            "Referrer-Policy": "no-referrer",
            "Cross-Origin-Resource-Policy": "same-origin",
            "Cross-Origin-Opener-Policy": "same-origin",
        }
        for service in ["logs", "cloud", "LOGS"]:
            body, headers = self.request(service, path)
            self.assertEqual(headers.get_all("Content-Security-Policy"), ["default-src 'none'"])
            for name, value in defaults.items():
                self.assertEqual(headers.get_all(name), [value], (service, name))
            result = json.loads(body)
            self.assertEqual(result["service"], service.lower())
            self.assertEqual(result["path"], path)
            self.assertEqual(result["headers"]["host"].lower(), f"{service.lower()}.example.com:{self.port}")
        _, headers = self.request("unknown", status=421)
        for name, value in defaults.items():
            self.assertEqual(headers.get_all(name), [value], ("unknown", name))
        self.assertEqual(headers.get_all("Content-Security-Policy"), [
            "default-src 'self'; base-uri 'none'; object-src 'none'; form-action 'self'; frame-ancestors 'none'"
        ])

    @unittest.skipUnless(HTTP2, "pass --http2 for SqMux")
    def test_multiplexed_hosts(self):
        import h2.connection
        import h2.events

        self.tls.set_alpn_protocols(["h2"])
        self.addCleanup(self.tls.set_alpn_protocols, ["http/1.1"])
        with socket.create_connection(("127.0.0.1", self.port), timeout=5) as raw, \
                self.tls.wrap_socket(raw, server_hostname="cloud.example.com") as sock:
            self.assertEqual(sock.selected_alpn_protocol(), "h2")
            client = h2.connection.H2Connection()
            client.initiate_connection()
            services = {1: "logs", 3: "cloud", 5: "logs", 7: "unknown"}
            bodies = {key: bytearray() for key in services}
            pending = set(services)
            for key, service in services.items():
                client.send_headers(key, [(":method", "GET"), (":scheme", "https"),
                                          (":authority", f"{service}.example.com:{self.port}"),
                                          (":path", "/same")], end_stream=True)
            while pending:
                sock.sendall(client.data_to_send())
                data = sock.recv(65536)
                self.assertTrue(data)
                for event in client.receive_data(data):
                    if isinstance(event, h2.events.ResponseReceived):
                        self.assertEqual(dict(event.headers)[b":status"],
                                         b"421" if event.stream_id == 7 else b"200")
                    elif isinstance(event, h2.events.DataReceived):
                        bodies[event.stream_id].extend(event.data)
                    elif isinstance(event, h2.events.StreamEnded):
                        pending.remove(event.stream_id)
            for key in [1, 3, 5]:
                self.assertEqual(json.loads(bodies[key])["service"], services[key])

    def test_client_metadata(self):
        body, _ = self.request("logs", **{"X-Forwarded-Host": "ignored", "X-Forwarded-For": "ignored",
                                          "Forwarded": "ignored", "X-Real-IP": "ignored"})
        headers = json.loads(body)["headers"]
        self.assertEqual(headers["x-forwarded-host"], f"logs.example.com:{self.port}")
        self.assertEqual(headers["x-forwarded-proto"], "https")
        self.assertEqual(headers["x-forwarded-port"], str(self.port))
        self.assertEqual(headers["x-forwarded-for"], "127.0.0.1")
        self.assertEqual(headers["connection"], "close")
        self.assertNotIn("forwarded", headers)
        self.assertNotIn("x-real-ip", headers)

    def test_methods(self):
        for method in ["POST", "PUT", "PATCH", "DELETE"]:
            payload = b"binary\x00data\xff"
            body, headers = self.request("cloud", "/echo", method, payload, 201,
                                         **{"Content-Type": "application/octet-stream"})
            self.assertEqual(body, payload)
            self.assertEqual(headers["Content-Type"], "application/octet-stream")
        self.assertEqual(json.loads(self.request("logs", method="OPTIONS")[0])["method"], "OPTIONS")
        self.request("logs", "/echo", "POST", b"x" * 2049, 413)

    def test_streams(self):
        self.assertEqual(self.request("cloud", "/binary")[0], LARGE)
        body, headers = self.request("cloud", "/binary", "HEAD")
        self.assertEqual(body, b"")
        self.assertEqual(int(headers["Content-Length"]), len(LARGE))
        self.assertEqual(self.request("logs", "/chunks")[0], b"a\x00bxyz")
        self.request("logs", "/empty", status=204)
        self.request("logs", "/missing", status=404)

    def test_upstream_framing(self):
        body, headers = self.request("logs", "/progress")
        self.assertEqual(body, LARGE)
        for name in ["X-Interim", "Trailer", "X-Finished"]:
            self.assertNotIn(name, headers)
        self.assertEqual(self.request("cloud", "/until-close")[0], b"hello")
        self.request("logs", "/bad-status", status=502)

    def test_short_response(self):
        with self.assertRaises(http.client.IncompleteRead) as error:
            self.request("cloud", "/early-end")
        self.assertEqual(error.exception.partial, b"short")

    def test_chunked_upload(self):
        data = iter([b"first", b"\0", b"last"])
        body, _ = self.request("cloud", "/echo", "POST", data, 201)
        self.assertEqual(body, b"first\0last")

    def test_redirect_and_cookies(self):
        body, headers = self.request("logs", "/redirect", status=302)
        self.assertEqual(body, b"")
        self.assertEqual(headers["Location"], f"https://logs.example.com:{self.port}/next?q=1")
        self.assertEqual(headers.get_all("Set-Cookie"), ["a=1; Path=/; HttpOnly; Secure",
                                                         "b=2; Secure; SameSite=Lax"])
        _, headers = self.request("logs", "/domain", status=502)
        self.assertNotIn("Set-Cookie", headers)

    def test_origin_and_authority(self):
        self.request("logs", "/echo", "POST", b"x", 403, Origin="https://cloud.example.com")

    def test_port(self):
        self.request("cloud", status=421, Host="cloud.example.com:443")

    def test_access(self):
        self.request("private", **{"X-Demo-User": "reader"})
        self.request("private", status=403)

    def test_down(self):
        self.request("down", status=502)

    def test_timeout(self):
        self.request("slow", "/delay", status=504)


if __name__ == "__main__":
    if HTTP2:
        sys.argv.remove("--http2")
    unittest.main()

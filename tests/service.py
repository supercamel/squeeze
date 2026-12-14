"""Exercise the Linux service CLI, restricted builder and live HTTPS reload."""
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import signal
import socket
import ssl
import subprocess
import tempfile
import threading
import unittest

from fixture_io import read_status

CLI = Path(__file__).resolve().parents[1] / "tools/squeeze"


class Origin(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/slow":
            self.server.started.set()
            self.server.resume.wait(10)
        data = self.server.service.encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        size = len(self.rfile.read(int(self.headers["Content-Length"])))
        data = str(size).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Set-Cookie", "a=b; Secure; HttpOnly; SameSite=Strict")
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


class Service(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="squeeze service ")
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.conf = self.base / "server.nut"
        self.flags = ["--config", self.conf]

    def cli(self, *cmd, ok=True):
        result = subprocess.run([CLI, *cmd, *self.flags], capture_output=True, cwd="/",
                                timeout=10, env=dict(os.environ, SQUEEZE_TLS="system"))
        self.assertEqual(result.returncode == 0, ok, (cmd, result.stdout, result.stderr))
        return result.stdout if ok else result.stdout + result.stderr

    def certificate(self, number):
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-nodes", "-days", "2",
                        "-pkeyopt", "ec_paramgen_curve:prime256v1", "-subj", "/CN=logs.example.com",
                        "-set_serial", str(number), "-addext", "subjectAltName=DNS:*.example.com",
                        "-out", self.base / "fullchain.pem", "-keyout", self.base / "privkey.pem"],
                       check=True, capture_output=True)
        return ssl.create_default_context(cafile=str(self.base / "fullchain.pem"))

    def test_init(self):
        self.cli("init", "--non-interactive")
        original = self.conf.read_bytes()
        self.cli("init", ok=False)
        self.assertEqual(self.conf.read_bytes(), original)
        self.assertIn(b"logs.example.com -> http://localhost:8081", self.cli("sites"))
        self.assertIn(b"certificate", self.cli("check", ok=False))
        self.certificate(10)
        self.assertIn(b"Configuration OK", self.cli("check"))
        dump = self.cli("config", "--dump")
        self.assertNotIn(b"privkey.pem", dump)
        self.assertEqual(json.loads(dump)["tls"]["private_key"], "[redacted]")

    def test_local_wizard_with_squeeze_run(self):
        # Use dynamic ports so this also runs on a developer workstation.
        script = self.base / "site.nut"
        script.write_text('return function(app) { app.get("/", {public=true}, @(req) "Hello!") }')
        backend = subprocess.Popen([CLI, "run", script, "--port", "0"], stdout=subprocess.PIPE)
        try:
            backend_port = int(read_status(backend).rsplit(b":", 1)[1])
            with socket.socket() as sock:
                sock.bind(("127.0.0.1", 0))
                port = sock.getsockname()[1]
            answers = ["", str(port), "", str(backend_port), "", "", "", ""]
            subprocess.run([CLI, "init", "--interactive", *self.flags], check=True, timeout=12,
                           input=("\n".join(answers) + "\n").encode(), capture_output=True)
            tls = ssl.create_default_context(cafile=str(self.base / "fullchain.pem"))
            front = subprocess.Popen([CLI, "start", *self.flags], stdout=subprocess.PIPE)
            try:
                read_status(front)
                with socket.create_connection(("127.0.0.1", port), 6) as raw:
                    with tls.wrap_socket(raw, server_hostname="localhost") as stream:
                        client = HTTPConnection("localhost", port)
                        client.sock = stream
                        client.request("GET", "/")
                        with client.getresponse() as response:
                            self.assertEqual(response.status, 200)
                            self.assertEqual(response.read(), b"Hello!")
            finally:
                front.terminate()
                front.communicate(timeout=12)
        finally:
            backend.terminate()
            backend.communicate(timeout=12)

    def test_wizard(self):
        def answer(*values):
            result = subprocess.run([CLI, "init", "--interactive", *self.flags], capture_output=True,
                                    input=("\n".join(values) + "\n").encode(), timeout=12)
            self.assertEqual(result.returncode, 0, result)
        answer(*([""] * 7), "no")
        self.assertFalse(self.conf.exists())
        answer(*([""] * 8))
        self.cli("check")
        self.assertEqual((self.base / "privkey.pem").stat().st_mode & 0o777, 0o600)
        plan = json.loads(self.cli("config", "--dump"))
        self.assertEqual((plan["bind"], plan["port"]), ("127.0.0.1", 8443))
        self.conf.unlink()
        answer("vpn", "", "", "logs.example.com", "", "realtime", "yes",
               "cloud.example.com", "", "uploads", "", "", "")
        sites = json.loads(self.cli("config", "--dump"))["sites"]
        self.assertTrue(sites[0]["options"]["webSockets"])
        self.assertEqual(sites[1]["options"]["allow"], ["10.8.0.0/24"])
        self.assertEqual(sites[1]["options"]["bodyBytes"], 8388608)
        self.assertIn(b"localhost:8082", self.cli("sites", "--pending"))
        self.conf.unlink()
        answer("public", "", "logs.example.com", "", "web", "", "", "admin@example.com", "")
        plan = json.loads(self.cli("config", "--dump"))
        self.assertEqual(plan["redirect"], 80)
        self.assertEqual(plan["acme"]["logs.example.com"]["challenge"], "http")
        self.assertTrue(plan["sites"][0]["options"]["compression"])

    def test_doctor_reports_independent_failures(self):
        with socket.socket() as busy, socket.socket() as down:
            busy.bind(("127.0.0.1", 0))
            busy.listen()
            down.bind(("127.0.0.1", 0))
            port = busy.getsockname()[1]
            self.conf.write_text('''return function(server) {
                server.https(%d, {bind="127.0.0.1"})
                server.proxy("logs.example.com", "http://localhost:%d")
                server.proxy("cloud.example.com", "http://localhost:%d")
            }''' % (port, port, down.getsockname()[1]))
            report = self.cli("doctor", ok=False)
            for expected in (b"unavailable", b"certificate", b"private key", b" reachable", b" unreachable"):
                self.assertIn(expected, report)

    def test_profiles(self):
        tls = self.certificate(39)
        backend = ThreadingHTTPServer(("127.0.0.1", 0), Origin)
        self.addCleanup(backend.server_close)
        self.addCleanup(backend.shutdown)
        threading.Thread(target=backend.serve_forever, daemon=True).start()
        self.conf.write_text('''return function(server) {
            server.https(0, {bind="127.0.0.1"})
            foreach (p in ["api","web","uploads","realtime"])
                server.proxy(p+".example.com","http://localhost:%d",{profile=p})
        }''' % backend.server_port)
        proc = subprocess.Popen([CLI, "start", *self.flags], stdout=subprocess.PIPE)
        try:
            port = int(read_status(proc).rsplit(b":", 1)[1])

            def post(name, headers, size=1):
                host = name + ".example.com"
                with socket.create_connection(("127.0.0.1", port), 6) as raw:
                    with tls.wrap_socket(raw, server_hostname=host) as sock:
                        client = HTTPConnection("127.0.0.1", port)
                        client.sock = sock
                        client.request("POST", "/", b"x" * size, {"Host": f"{host}:{port}", **headers})
                        with client.getresponse() as response:
                            return response.status, response.read(), response.getheader("Set-Cookie")

            token = {"Authorization": "Bearer demo"}
            self.assertEqual(post("api", token), (200, b"1", None))
            self.assertEqual(post("api", {})[0], 403)
            self.assertEqual(post("api", dict(token, Cookie="a=b"))[0], 403)
            self.assertEqual(post("api", dict(token, Origin="https://web.example.com"))[0], 403)
            self.assertEqual(post("web", token)[0], 403)
            for name in ("web", "realtime", "uploads"):
                origin = {"Origin": f"https://{name}.example.com:{port}"}
                self.assertEqual(post(name, origin)[0], 200)
            self.assertEqual(post("uploads", origin, 1048577)[:2], (200, b"1048577"))
        finally:
            proc.terminate()
            proc.communicate(timeout=12)

    def test_acme_config(self):
        self.conf.write_text('''return function(server) {
            server.proxy("logs.example.com", "http://localhost:8081")
            server.acme("logs.example.com", {email="admin@example.com", dns="rfc2136"})
        }''')
        dump = json.loads(self.cli("config", "--dump"))
        self.assertEqual(dump["acme"]["logs.example.com"]["dns"], "rfc2136")
        self.assertEqual(dump["certificates"]["logs.example.com"]["private_key"], "[redacted]")
        self.conf.write_text(self.conf.read_text().replace("rfc2136", "invalid"))
        self.cli("config", "--dump", ok=False)

    def test_automatic_certificates(self):
        script = '''return function(server) {
            server.acme("admin@example.com")
            server.proxy("logs.example.com","http://localhost:8081")
            server.proxy("cloud.example.com","http://localhost:8082")
            server.proxy("own.example.com","http://localhost:8083")
            server.certificate("own.example.com","chain.pem","key.pem")
            server.acme("cloud.example.com",{email="admin@example.com",dns="cloudflare"})
        }'''
        self.conf.write_text(script)
        plan = json.loads(self.cli("config", "--dump"))
        self.assertEqual(plan["acme"], {
            "logs.example.com": {"email": "admin@example.com", "challenge": "http"},
            "cloud.example.com": {"email": "admin@example.com", "dns": "cloudflare"}})
        for bad in [script.replace("admin@", "@"), script.replace("logs.example.com", "localhost"),
                    script.replace("server.proxy", "server.redirectHttp(8080)\nserver.proxy", 1)]:
            self.conf.write_text(bad)
            self.cli("config", "--dump", ok=False)

    def test_restrictions(self):
        reg = 'server.proxy("a.example.com", "http://localhost:1234")'
        other = self.base / "other.nut"
        other.write_text("return function(server) {}")
        (self.base / "link.nut").symlink_to(other)
        for code in ['import("GLib")', 'file("data","w")', 'getenv("HOME")',
                     'compilestring("return 1")', 'server.include("../other.nut")',
                     'server.include("link.nut")', 'server.include("server.nut")',
                     'server.include("other.nut"); server.include("other.nut")',
                     f'server.include("{other}")', reg.replace("a.example.com", "A.example.com"),
                     'server.proxy("b.example.com","http://outside.example.com:80")',
                     'server.proxy("b.example.com","http://localhost:0")',
                     'server.proxy("b.example.com","http://localhost:80",{typo=1})',
                     'server.proxy("b.example.com","http://localhost:80",{profile="other"})',
                     'server.proxy("b.example.com","http://localhost:80",{profile="api",cookies=true})',
                     'server.https(443,{bind="example.com"})', "while (true) {}"]:
            with self.subTest(code=code):
                self.conf.write_text("return function(server) {\n" + reg + "\n" + code + "\n}")
                self.cli("sites", ok=False)
        self.conf.write_text('throw "do-not-echo-this"')
        self.assertNotIn(b"do-not-echo-this", self.cli("sites", ok=False))

    def test_mixed_sites(self):
        tls = self.certificate(31)
        root = self.base / "public"
        root.mkdir()
        (root / "index.html").write_text("<p>hello</p>")
        (root / ".hidden.txt").write_text("private")
        app = self.base / "app.nut"
        app.write_bytes((CLI.parents[1] / "examples/01-basics/quick.nut").read_bytes())
        subprocess.run([CLI, "build", app], check=True, capture_output=True)
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            http = sock.getsockname()[1]
        self.conf.write_text('''return function(server) {
            server.https(0, {bind="127.0.0.1"})
            server.redirectHttp(%d)
            server.static_site("site.example.com", "public", {compression=true})
            server.application("app.example.com", "app.squeeze")
        }''' % http)
        self.cli("check")
        proc = subprocess.Popen([CLI, "start", *self.flags], stdout=subprocess.PIPE, cwd="/")
        try:
            port = int(read_status(proc, timeout=14).rsplit(b":", 1)[1])
            with socket.create_connection(("127.0.0.1", port), 5) as raw:
                with tls.wrap_socket(raw, server_hostname="site.example.com") as sock:
                    client = HTTPConnection("127.0.0.1", port)
                    client.sock = sock
                    for name, path, data in [("site", "/", b"<p>hello</p>"),
                                             ("app", "/", b"Hello from Squeeze!\n")]:
                        client.request("GET", path, headers={"Host": f"{name}.example.com:{port}"})
                        with client.getresponse() as response:
                            self.assertEqual((response.status, response.read()), (200, data))
                    client.request("GET", "/.hidden.txt", headers={"Host": f"site.example.com:{port}"})
                    with client.getresponse() as response:
                        self.assertEqual(response.status, 404)
            client = HTTPConnection("127.0.0.1", http, timeout=4)
            self.addCleanup(client.close)
            client.request("GET", "/test?data=1", headers={"Host": f"app.example.com:{http}"})
            with client.getresponse() as response:
                self.assertEqual(response.status, 308)
                self.assertEqual(response.headers["Location"], f"https://app.example.com:{port}/test?data=1")
            app.write_text("return 0")
            self.assertIn(b"integrity mismatch", self.cli("check", ok=False))
            proc.send_signal(signal.SIGHUP)
            self.assertIn(b"Reload rejected", read_status(proc))
        finally:
            proc.terminate()
            proc.communicate(timeout=16)
        self.assertEqual(proc.returncode, 0)

    def test_https_and_reload(self):
        ports = {}
        for name in ["logs", "cloud"]:
            backend = ThreadingHTTPServer(("127.0.0.1", 0), Origin)
            backend.service = name
            backend.started = threading.Event()
            backend.resume = threading.Event()
            threading.Thread(target=backend.serve_forever, daemon=True).start()
            self.addCleanup(backend.server_close)
            self.addCleanup(backend.shutdown)
            ports[name] = backend.server_port
        cloud = self.certificate(21)
        (self.base / "fullchain.pem").rename(self.base / "cloud.pem")
        (self.base / "privkey.pem").rename(self.base / "cloud-key.pem")
        tls = self.certificate(11)
        sites = self.base / "sites"
        sites.mkdir()
        extra = sites / "blog.nut"
        extra.write_text("return function(server) {}")
        original = '''return function(server) {
            server.https(0, {bind="127.0.0.1"})
            server.certificate("cloud.example.com","cloud.pem","cloud-key.pem")
            local policy={handlerMs=5000}
            foreach (site, port in {logs=%d, cloud=%d})
                server.proxy(site+".example.com","http://localhost:"+port,policy)
            server.include("sites/blog.nut")
        }''' % (ports["logs"], ports["cloud"])
        self.conf.write_text(original)
        self.assertEqual(self.cli("doctor").count(b" reachable"), 2)
        proc = subprocess.Popen([CLI, "start", *self.flags], stdout=subprocess.PIPE,
                                cwd="/", env=dict(os.environ, G_DEBUG="fatal-warnings"))
        try:
            port = int(read_status(proc).rsplit(b":", 1)[1])

            def get(service, path="/"):
                name = service + ".example.com"
                with socket.create_connection(("127.0.0.1", port), 5) as raw:
                    context = cloud if service == "cloud" else tls
                    with context.wrap_socket(raw, server_hostname=name) as sock:
                        serial = int(sock.getpeercert()["serialNumber"], 16)
                        client = HTTPConnection("127.0.0.1", port)
                        client.sock = sock
                        client.request("GET", path, headers={"Host": f"{name}:{port}"})
                        with client.getresponse() as response:
                            return serial, response.status, response.read()

            def reload(expected):
                proc.send_signal(signal.SIGHUP)
                message = read_status(proc)
                self.assertIn(expected, message)

            self.assertEqual(get("logs"), (11, 200, b"logs"))
            self.assertEqual(get("cloud"), (21, 200, b"cloud"))
            with ThreadPoolExecutor() as pool:
                slow = pool.submit(get, "cloud", "/slow")
                self.assertTrue(backend.started.wait(3))
                try:
                    extra.write_text('return function(server) {server.proxy("blog.example.com",'
                                     '"http://localhost:%d")}' % ports["logs"])
                    tls = self.certificate(12)
                    reload(b"Reloaded 3 sites")
                    self.assertEqual(get("blog"), (12, 200, b"logs"))
                finally:
                    backend.resume.set()
                self.assertEqual(slow.result(), (21, 200, b"cloud"))
            for bad in ["return function(", original.replace("cloud-key.pem", "privkey.pem"), original.replace('server.include("sites/blog.nut")',
                        'server.proxy("logs.example.com","http://localhost:80")'),
                        original.replace('bind=', 'privateKey="missing",bind=')]:
                self.conf.write_text(bad)
                reload(b"Reload rejected")
                self.assertEqual(get("cloud"), (21, 200, b"cloud"))
            self.conf.write_text(original)
            backend.shutdown()
            backend.server_close()
            self.assertIn(b"unreachable", self.cli("doctor", ok=False))
            self.assertEqual(get("cloud")[1], 502)
        finally:
            proc.terminate()
            proc.communicate(timeout=12)
        self.assertEqual(proc.returncode, 0)


if __name__ == "__main__":
    unittest.main()

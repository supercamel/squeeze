"""Installed package acceptance test. Only for a disposable Ubuntu VM."""
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import os
import socket
import ssl
import subprocess
import sys
import tempfile
import threading

CONFIG = Path("/etc/squeeze/server.nut")
EXAMPLE = Path("/usr/share/sqgi/squeeze/examples/service/server.nut")
STARTED = threading.Event()
RELEASE = threading.Event()


class Backend(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/slow":
            STARTED.set()
            RELEASE.wait(35)
        data = str(self.server.server_port).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


def get(host, certificate, path="/"):
    name = host + ".example.com"
    tls = ssl.create_default_context(cafile=str(certificate))
    with socket.create_connection(("127.0.0.1", 443), 35) as raw:
        with tls.wrap_socket(raw, server_hostname=name) as stream:
            client = HTTPConnection("127.0.0.1", 443)
            client.sock = stream
            client.request("GET", path, headers={"Host": name})
            with client.getresponse() as response:
                assert response.status == 200, response.status
                return response.read()


def run(*args):
    return subprocess.run(args, capture_output=True, check=True, timeout=30).stdout


def main():
    if (sys.argv[1:] != ["--disposable-vm"] or os.getuid() != 0 or
            run("systemd-detect-virt", "--vm").strip() not in (b"kvm", b"qemu") or
            CONFIG.read_bytes() != EXAMPLE.read_bytes()):
        raise SystemExit("Requires a disposable QEMU VM running the unmodified squeeze init example")
    original = CONFIG.read_text()
    first = CONFIG.parent / "fullchain.pem"
    pid = run("systemctl", "show", "-p", "MainPID", "squeeze")
    backends = []
    for port in [8081, 8082]:
        backend = ThreadingHTTPServer(("127.0.0.1", port), Backend)
        threading.Thread(target=backend.serve_forever, daemon=True).start()
        backends.append(backend)
    assert get("logs", first) == b"8081" and get("cloud", first) == b"8082"
    assert b"already served by Squeeze" in run("runuser", "-u", "squeeze", "--", "squeeze", "doctor")
    assert b"privkey.pem" not in run("squeeze", "config", "--live")
    print("PASS logs and cloud on HTTPS 443", Path("/proc/sys/kernel/random/boot_id").read_text().strip())
    with tempfile.TemporaryDirectory(dir=CONFIG.parent) as tmp:
        folder = Path(tmp)
        second, key = folder / "chain.pem", folder / "key.pem"
        run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
            "-subj", "/CN=logs.example.com", "-addext", "subjectAltName=DNS:*.example.com",
            "-out", second, "-keyout", key)
        run("chgrp", "squeeze", folder, key)
        folder.chmod(0o750)
        key.chmod(0o640)
        web = folder / "public"
        web.mkdir()
        (web / "index.html").write_text("static")
        app = folder / "app.nut"
        app.write_text('local S = import("squeeze.nut")\n'
                       'return function(app) {app.get("/", {public=true}, @(req) "worker")}')
        run("squeeze", "build", app)
        new = original.replace("fullchain.pem", str(second)).replace("privkey.pem", str(key))
        new = new.rstrip()[:-1] + '    server.proxy("third.example.com","http://localhost:8081")\n}\n'
        new = (new.rstrip()[:-1] + f'    server.static_site("www.example.com","{web}")\n'
               f'    server.application("app.example.com","{folder}/app.squeeze")\n'
               f'    server.certificate("app.example.com","{second}","{key}")\n' + '}\n')
        try:
            with ThreadPoolExecutor() as executor:
                slow = executor.submit(get, "cloud", first, "/slow")
                try:
                    assert STARTED.wait(5)
                    CONFIG.write_text(new)
                    assert b"third.example.com" not in run("squeeze", "sites")
                    assert b"third.example.com" in run("squeeze", "sites", "--pending")
                    diff = run("squeeze", "config", "--diff")
                    assert b"third.example.com" in diff and b"key.pem" not in diff
                    run("squeeze", "reload")
                    assert b"third.example.com" in run("squeeze", "sites")
                    assert b"No pending" in run("squeeze", "config", "--diff")
                    assert not slow.done()
                    assert get("third", second) == b"8081"
                    assert get("www", second) == b"static"
                    assert get("app", second) == b"worker"
                finally:
                    RELEASE.set()
                assert slow.result() == b"8082"
            CONFIG.write_text("return function(")
            failed = subprocess.run(["squeeze", "reload"], capture_output=True, timeout=20)
            assert failed.returncode and get("third", second) == b"8081"
            assert b"third.example.com" in run("squeeze", "sites")
            assert run("systemctl", "show", "-p", "MainPID", "squeeze") == pid
            print("PASS certificate rotation, third site, active request drain and failed reload")
        finally:
            CONFIG.write_text(original)
            run("squeeze", "reload")
    backends[1].shutdown()
    backends[1].server_close()
    result = subprocess.run(["squeeze", "doctor"], capture_output=True, timeout=15)
    assert result.returncode and b"8082 unreachable" in result.stdout and b"8081 reachable" in result.stdout
    print("PASS backend diagnosis")
    backends[0].shutdown()
    backends[0].server_close()


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Bounded HTTPS endurance test against two disposable local HTTP origins."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import selectors
import signal
import socket
import ssl
import subprocess
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]


class Origin(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        body = self.server.name.encode() * 256
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def run(args, base, backends):
    key, cert = base / "key.pem", base / "cert.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-nodes", "-days", "1",
                    "-pkeyopt", "ec_paramgen_curve:prime256v1", "-subj", "/CN=logs.example.com",
                    "-addext", "subjectAltName=DNS:*.example.com", "-out", cert, "-keyout", key],
                   check=True, capture_output=True)
    tls = ssl.create_default_context(cafile=str(cert))
    config = base / "server.nut"
    script = '''return function(server) {
    server.https(0, {bind="127.0.0.1",certificate="cert.pem",privateKey="key.pem"})
    server.proxy("logs.example.com","http://localhost:%d",{profile="web"})
    server.proxy("cloud.example.com","http://localhost:%d",{profile="realtime"})
}''' % tuple(b.server_port for b in backends)
    config.write_text(script)
    proc = subprocess.Popen([args.cli.resolve(), "start", "--config", config], stdout=subprocess.PIPE,
                            cwd=base, env=dict(os.environ, SQUEEZE_TLS="system"))
    stats = Path(f"/proc/{proc.pid}")
    stop = threading.Event()

    def status():
        with selectors.DefaultSelector() as sel:
            sel.register(proc.stdout, selectors.EVENT_READ)
            if not sel.select(10):
                raise RuntimeError("Timed out waiting for service")
        line = proc.stdout.readline().decode().strip()
        if not line:
            raise RuntimeError("Service exited")
        return line

    def worker(index):
        times, errors, client = Counter(), Counter(), None
        # Space arrivals across the rate interval. The server deliberately
        # limits simultaneous handshakes and producers from a single IP.
        if not args.burst:
            stop.wait(index / args.rate)
        tick = time.monotonic()
        count = 0
        try:
            while not stop.is_set():
                name = backends[(count + index) % 2].name
                hostname = name + ".example.com"
                start = time.monotonic()
                try:
                    if client is None:
                        client = HTTPConnection("127.0.0.1", port, timeout=5)
                        client.connect()
                        client.sock = tls.wrap_socket(client.sock, server_hostname=hostname)
                    client.request("GET", "/", headers={"Host": f"{hostname}:{port}"})
                    with client.getresponse() as response:
                        if response.status != 200 or response.read() != name.encode() * 256:
                            raise RuntimeError(f"bad response {response.status}")
                    times[round((time.monotonic() - start) * 1000, 1)] += 1
                except Exception as exc:
                    errors[str(exc)[:120]] += 1
                    if client:
                        client.close()
                    client = None
                count += 1
                if client and count % 50 == 0:
                    client.close()
                    client = None
                tick = max(tick + args.clients / args.rate, time.monotonic())
                stop.wait(tick - time.monotonic())
        finally:
            if client:
                client.close()
        return times, errors

    samples, reloads = [], 0
    try:
        port = int(status().rsplit(":", 1)[1])
        start = time.monotonic()
        with ThreadPoolExecutor(args.clients) as pool:
            jobs = [pool.submit(worker, i) for i in range(args.clients)]
            try:
                while True:
                    elapsed = time.monotonic() - start
                    if proc.poll() is not None:
                        raise RuntimeError("Service died")
                    rss = int((stats / "statm").read_text().split()[1]) * os.sysconf("SC_PAGE_SIZE") // 1024
                    samples.append((rss, len(list((stats / "fd").iterdir()))))
                    print(json.dumps(dict(seconds=round(elapsed, 2), rssKiB=rss, fds=samples[-1][1],
                                          reloads=reloads)), flush=True)
                    if elapsed >= args.seconds:
                        break
                    if elapsed >= (reloads + 1) * args.reload:
                        invalid = reloads % 3 == 1
                        config.write_text(script.replace("logs.example", "cloud.example") if invalid else script)
                        proc.send_signal(signal.SIGHUP)
                        line = status()
                        if not line.startswith("Reload rejected" if invalid else "Reloaded "):
                            raise RuntimeError(line)
                        config.write_text(script)
                        reloads += 1
                    stop.wait(min(5, args.seconds - elapsed))
            finally:
                stop.set()
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=16)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
    times, errors = Counter(), Counter()
    for job in jobs:
        buckets, failures = job.result()
        times.update(buckets)
        errors.update(failures)
    total = sum(times.values())

    def percentile(p):
        n = 0
        for bucket in sorted(times):
            n += times[bucket]
            if n >= total * p / 100:
                return bucket

    print(json.dumps(dict(requests=total, errors=errors, seconds=round(elapsed, 2), clients=args.clients,
                          requestsPerSecond=round(total / elapsed, 1), reloads=reloads, exit=proc.returncode,
                          peakRssKiB=max(x for x, _ in samples), peakFds=max(y for _, y in samples),
                          latencyMs={str(p): percentile(p) for p in (50, 95, 99)})))
    if not total or errors or proc.returncode != 0 or total < args.rate * elapsed * .9:
        raise SystemExit(1)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", type=int, default=1800)
    parser.add_argument("--clients", type=int, default=4)
    parser.add_argument("--burst", action="store_true", help="start clients together to exercise admission limits")
    parser.add_argument("--rate", type=int, default=40, help="aggregate requests per second")
    parser.add_argument("--reload", type=int, default=30, help="seconds between reloads")
    parser.add_argument("--cli", type=Path, default=ROOT / "tools/squeeze")
    args = parser.parse_args()
    if min(args.seconds, args.reload, args.rate, args.clients) < 1 or args.clients > 16 or args.rate > 90:
        parser.error("positive values, at most 16 clients and 90 requests/s")
    origins = []
    try:
        for name in ("logs", "cloud"):
            backend = ThreadingHTTPServer(("127.0.0.1", 0), Origin)
            backend.name = name
            origins.append(backend)
            threading.Thread(target=backend.serve_forever, daemon=True).start()
        with tempfile.TemporaryDirectory() as folder:
            run(args, Path(folder), origins)
    finally:
        for backend in origins:
            backend.shutdown()
            backend.server_close()

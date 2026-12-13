"""Compare checkouts on one local machine, using only a private loopback fixture."""
import argparse
from contextlib import closing
import http.client
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "tools/benchmark.nut"
sys.path.insert(0, str(ROOT / "tests"))
from fixture_io import read_status

WORK = {
    "/ping": b"ok",
    "/sum": b'{"sum":42}',
    "/resource/255": b"ok",
    "/item/42": b"42",
    "/download": b"abc\0" * 262144,
}


def sample(conn, path, count):
    expected = WORK[path]
    headers = {"Origin": f"http://127.0.0.1:{conn.port}", "Content-Type": "application/json"}
    start = time.perf_counter()
    for _ in range(count):
        if path == "/sum":
            conn.request("POST", path, b'{"a":10,"b":32}', headers)
        else:
            conn.request("GET", path)
        with conn.getresponse() as response:
            if response.status != 200 or response.read() != expected:
                raise RuntimeError(f"{path} returned unexpected response ({response.status})")
    return count / (time.perf_counter() - start)


def run(root, count):
    cmd = ["sqgi", FIXTURE, root.resolve() / "squeeze.nut"]
    with subprocess.Popen(cmd, stdout=subprocess.PIPE) as proc:
        try:
            port = int(read_status(proc))
            results = {}
            with closing(http.client.HTTPConnection("127.0.0.1", port, timeout=8)) as conn:
                for path in WORK:
                    sample(conn, path, 2 if path == "/download" else 20)
                    n = max(5, count // 25) if path == "/download" else count
                    results[path] = sample(conn, path, n)
            return results
        finally:
            if proc.poll() is None:
                proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, help="older Squeeze checkout")
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--count", type=int, default=500)
    parser.add_argument("--micro", action="store_true")
    args = parser.parse_args()
    if args.rounds < 1 or args.count < 1:
        parser.error("rounds and count must be positive")
    os.environ.setdefault("SQGI_JIT", "0")
    roots = {"current": ROOT}
    if args.baseline:
        roots = {"baseline": args.baseline, **roots}
    samples = {name: [] for name in roots}
    for name, root in roots.items():
        if not (root / "squeeze.nut").is_file():
            parser.error(f"missing squeeze.nut in {root}")
        if args.micro:
            print(name, flush=True)
            subprocess.run(["sqgi", FIXTURE, root.resolve() / "squeeze.nut", "micro"], check=True)
    for i in range(args.rounds):
        order = reversed(roots) if i % 2 else roots
        for name in order:
            result = run(roots[name], args.count)
            samples[name].append(result)
            summary = {k: round(v, 1) for k, v in result.items()}
            print(f"round {i+1} {name} " + json.dumps(summary), flush=True)
    for path in WORK:
        unit = "MiB/s" if path == "/download" else "requests/s"
        medians = [statistics.median(s[path] for s in series) for series in samples.values()]
        change = f" ({medians[-1]/medians[0]-1:+.1%})" if args.baseline else ""
        print(f"{path:16} {' -> '.join(f'{v:.1f}' for v in medians)} {unit}{change}")


if __name__ == "__main__":
    main()

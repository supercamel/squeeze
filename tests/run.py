"""Run the Squeeze suites from PowerShell, cmd or a POSIX shell."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def run(*args):
    print("Testing", *args, flush=True)
    subprocess.run(args, check=True, cwd=ROOT)


def main():
    parser = argparse.ArgumentParser()
    protocols = parser.add_mutually_exclusive_group()
    protocols.add_argument("--http2", action="store_true")
    protocols.add_argument("--http3", action="store_true")
    parser.add_argument("--workers", action="store_true", help="require the optional shared listener backend")
    parser.add_argument("--proxy", action="store_true", help="test the GIO reverse proxy")
    parser.add_argument("--service", action="store_true", help="test the Linux service and site builder")
    parser.add_argument("--sandbox", choices=("read-only", "preloaded"), help="require the Linux syscall sandbox")
    args = parser.parse_args()
    windows = os.name == "nt"
    build = ROOT / "build" / "windows" if windows else ROOT / "build"
    for name in ["GI_TYPELIB_PATH", "PATH" if windows else "LD_LIBRARY_PATH"]:
        os.environ[name] = os.pathsep.join(filter(None, [str(build), os.getenv(name)]))
    os.environ["PYTHONDONTWRITEBYTECODE"] = "1"
    if args.sandbox:
        if not sys.platform.startswith("linux"):
            parser.error("--sandbox requires Linux")
        os.environ["SQUEEZE_TEST_SANDBOX"] = args.sandbox
        run("make", "check-guard")
    run("sqgi", "tests/unit.nut")
    for script in sorted((ROOT / "tests/unit").glob("*.nut")):
        if script.stem not in {"async", "checks", "workers"}:
            run("sqgi", str(script.relative_to(ROOT)))
    run(sys.executable, "tests/integration.py")
    run(sys.executable, "tests/examples.py")
    if args.service:
        run(sys.executable, "tests/service.py")
        run(sys.executable, "tests/acme.py")
        run(sys.executable, "tests/site-update.py")
    if args.proxy or args.service:
        run(sys.executable, "tests/proxy.py", *(["--http2"] if args.http2 or args.http3 else []))
    linux = sys.platform.startswith("linux")
    if linux:
        for name in ("journey", "portable", "deploy"):
            run(sys.executable, f"tests/{name}.py")
    managed = linux and (build / "SqGuard-1.0.typelib").is_file() and shutil.which("prlimit")
    run(sys.executable, "tests/cli.py", *(["--managed"] if managed else []))
    if args.workers or args.sandbox or (linux and shutil.which("prlimit")) or (windows and (build / "SqWin-1.0.typelib").exists()):
        run("sqgi", "tests/unit/workers.nut")
        run("sqgi", "tests/pool.nut")
        if windows or args.sandbox or (linux and (build / "SqGuard-1.0.typelib").is_file()):
            run("sqgi", "tests/applications.nut")
        else:
            print("Skipping application pools. Build SqGuard on Linux to enable them.")
        if linux:
            run(sys.executable, "tests/workers.py")
    else:
        print("Skipping optional worker tests. Pass --workers to require them.")
    if args.http2 or args.http3:
        if args.http3:
            os.environ["SQUEEZE_H3"] = "1"
        else:
            os.environ.pop("SQUEEZE_H3", None)
        if linux:
            run("./tests/native.sh")
        run(sys.executable, "tests/modern.py")


if __name__ == "__main__":
    main()

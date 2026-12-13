"""Check the self-contained Android example on the host, without a device."""
import http.client
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile
from urllib.parse import urlparse

from fixture_io import read_status

ROOT = Path(__file__).resolve().parents[1]
ARCHIVE = ROOT / "build/android/squeeze-android-0.1.0-source.tar.gz"


def package():
    subprocess.run(["tools/android.sh", "package"], cwd=ROOT, check=True)
    return ARCHIVE.read_bytes()


def run():
    first = package()
    assert first == package(), "archive changed between builds"
    with tempfile.TemporaryDirectory() as tmp:
        dest = Path(tmp)
        with tarfile.open(ARCHIVE) as archive:
            archive.extractall(dest, filter="data")
        for source in [ROOT / "squeeze.nut", *(ROOT / "src").glob("*.nut")]:
            assert (dest / "src/squeeze" / source.relative_to(ROOT)).read_bytes() == source.read_bytes()
        for abi in ("arm64-v8a", "x86_64"):
            subprocess.run(["sqgipkg", "check", "--platform", "android", "--arch", abi],
                           cwd=tmp, check=True, timeout=45)
        script = ('local start=import("src/server.nut");local app=start();'
                  'print(app.url+"\\n");stdout.flush();app.server.run()')
        proc = subprocess.Popen(["sqgi", "-e", script], cwd=tmp, stdout=subprocess.PIPE)
        try:
            addr = urlparse(read_status(proc).decode())
            assert addr.hostname == "127.0.0.1" and addr.port
            client = http.client.HTTPConnection(addr.hostname, addr.port, timeout=5)
            try:
                client.request("GET", "/health")
                response = client.getresponse()
                assert response.status == 200
                assert json.load(response) == {"available": True, "service": "Squeeze"}
                client.request("GET", "/")
                response = client.getresponse()
                assert response.status == 200
                assert response.read() == b"Squeeze is running on this device.\n"
            finally:
                client.close()
        finally:
            proc.terminate()
            proc.wait(timeout=5)
    print("PASS Android source archive, both ABI checks and host loopback")


if __name__ == "__main__":
    run()

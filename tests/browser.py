"""Optional browser smoke test using a fresh profile and two loopback origins."""
import os
from pathlib import Path
from fixture_io import read_status
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APP = """
local S=import("squeeze.nut")
local ui=S.DevelopmentServer(), api=S.DevelopmentServer()
local page="http://127.0.0.1:"+ui.listen(0)
local service="http://127.0.0.1:"+api.listen(0)
ui.security({csp="default-src 'self'; connect-src "+service})
api.security({csrf=true, csrfOrigins=[page],
              cors={origins=[page],methods=["POST"],headers=["X-View"]}})
ui.get("/",function(req,res) {
    res.bytes("<!doctype html><body>waiting<script src='/check.js'></script></body>","text/html")
})
ui.get("/check.js",function(req,res) {
    res.bytes("fetch('"+service+"/echo',{method:'POST',headers:{'X-View':'demo'},body:'verified'})"+
              ".then(r=>r.text()).then(t=>document.body.textContent=t)","text/javascript")
})
api.post("/echo",function(req,res){res.text(req.body)})
print(page+"\\n")
stdout.flush()
ui.run()
"""


def main():
    browser = os.environ.get("CHROMIUM") or shutil.which("chromium") or shutil.which("chromium-browser")
    if not browser:
        raise SystemExit("Set CHROMIUM to an installed Chromium executable")
    with tempfile.TemporaryDirectory() as profile:
        proc = subprocess.Popen(["sqgi", "-e", APP], cwd=ROOT,
                                stdout=subprocess.PIPE)
        try:
            url = read_status(proc).decode("ascii")
            if not url.startswith("http://127.0.0.1:"):
                raise RuntimeError("Unexpected fixture output " + url)
            result = subprocess.run([browser, "--headless", "--disable-gpu", "--no-first-run",
                                     "--disable-background-networking", "--disable-sync",
                                     "--user-data-dir=" + profile, "--virtual-time-budget=3000",
                                     "--dump-dom", url], capture_output=True, text=True, timeout=15)
            if result.returncode or "<body>verified</body>" not in result.stdout:
                raise RuntimeError(result.stderr[-500:] + result.stdout[-500:])
            print("PASS Chromium CSP, CORS preflight and origin-checked POST")
        finally:
            proc.terminate()
            proc.wait(timeout=5)


if __name__ == "__main__":
    main()

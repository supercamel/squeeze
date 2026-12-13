"""Optional desktop smoke test. Requires GTK 4, its typelib and a display."""
from pathlib import Path
import socket
import subprocess
from urllib.parse import urlsplit

from examples import fetch
from fixture_io import read_status

ROOT = Path(__file__).resolve().parents[1]

# Drive the actual buttons in the demo's GTK loop. Each POST from Python
# advances the test only when the corresponding number appears in the UI.
DRIVER = """
local Gio = import("Gio")
local stage = 0
sqgi.timeout_add(30, function() {
    local window = Gio.Application.get_default().get_active_window()
    if (!window) return true
    local value = window.get_child().get_first_child()
    local buttons = value.get_next_sibling()
    local text = value.get_label()
    if (stage == 0 && text == "1") {
        ++stage
        buttons.get_first_child().activate()
    } else if (stage == 1 && text == "2") {
        ++stage
        print("added\\n")
        stdout.flush()
    } else if (stage == 2 && text == "3") {
        ++stage
        buttons.get_last_child().activate()
    } else if (stage == 3 && text == "0") {
        ++stage
        print("reset\\n")
        stdout.flush()
    } else if (stage == 4 && text == "1") {
        window.close()
        return false
    }
    return true
})
import("examples/03-apps/gtk4.nut")
print("closed\\n")
stdout.flush()
// Keep the process alive while the client checks that stop() closed the socket.
stdin.readn('b')
"""


def main():
    with subprocess.Popen(["sqgi", "-e", DRIVER], cwd=ROOT, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as proc:
        try:
            url = urlsplit(read_status(proc).decode().split()[-1])
            assert url.hostname == "127.0.0.1" and url.port
            assert fetch(url, "/")[0] == {"count": 0}
            fetch(url, "/increment", "POST", status=403, headers={"Origin": "https://other.test"})
            for action, initial, expected in [(b"added", 1, 2), (b"reset", 3, 0)]:
                assert fetch(url, "/increment", "POST")[0] == {"count": initial}
                assert read_status(proc) == action
                assert fetch(url, "/")[0] == {"count": expected}
            assert fetch(url, "/increment", "POST")[0] == {"count": 1}
            assert read_status(proc) == b"closed"
            with socket.socket() as client:
                client.settimeout(2)
                assert client.connect_ex((url.hostname, url.port)) != 0
            proc.stdin.write(b"x")
            proc.stdin.flush()
            assert proc.wait(timeout=5) == 0
            print("PASS GTK4 controls, HTTP updates, Origin check and listener shutdown")
        finally:
            if proc.poll() is None:
                proc.kill()


if __name__ == "__main__":
    main()

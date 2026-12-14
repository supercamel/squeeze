"""Exercise staging rules without installing a service or requesting certificates."""
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
from deploy import read_release, script, verify_change
from package import stage_files


class Deployment(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(work.name)
        self.site = Path("site.nut")
        self.site.write_text('throw "never execute during staging"')
        Path("style.css").write_text("approved")
        self.pin("style.css")

    def pin(self, name):
        def digest(path):
            return hashlib.sha256(Path(path).read_bytes()).hexdigest()
        Path("squeeze.json").write_text(json.dumps({"dependencies": [name]}))
        Path("site.squeeze").write_text(json.dumps({"version": 2, "sha256": digest(self.site),
                                                    "dependencies": {name: digest(name)}}))

    def test_only_pinned_files(self):
        Path(".env").write_text("excluded")
        self.assertEqual(set(read_release()), {"site.nut", "site.squeeze", "style.css"})
        Path("style.css").write_text("modified")
        self.assertRaisesRegex(ValueError, "changed", read_release)
        Path("squeeze.json").write_text('{"dependencies":[]}')
        self.assertRaisesRegex(ValueError, "Dependencies changed", read_release)

    def test_symlinks_excluded(self):
        Path("linked").symlink_to("style.css")
        self.pin("linked")
        self.assertRaises(OSError, read_release)
        self.assertRaises(ValueError, stage_files, self.site, ["linked"], Path("target"))

    def test_generated_registration(self):
        host = "app.example.com"
        first = script("", host, "/srv/one/site.squeeze", "admin@example.com")
        second = script(first, host, "/srv/two/site.squeeze", None)
        self.assertEqual(first.replace("/one/", "/two/"), second)
        self.assertRaises(ValueError, script, "", host, "missing", None)
        self.assertRaises(ValueError, script, "return function(other) {}", host, "a", None)
        self.assertIn("127.0.0.1", script("", "localhost", "/srv/local/site.squeeze", None))

    def test_other_sites_must_survive(self):
        host = "app.example.com"
        old = dict(port=443, redirect=80, sites=[dict(host="other.example.com")],
                   certificates={}, acme={})
        app = dict(host=host, kind="application", origin="/srv/app/site.squeeze")
        new = dict(old, sites=old["sites"] + [app], acme={host: {}})
        verify_change(old, new, host, app["origin"])
        self.assertRaises(ValueError, verify_change, old, dict(new, sites=[app]), host, app["origin"])


if __name__ == "__main__":
    unittest.main()

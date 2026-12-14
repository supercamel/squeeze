"""Exercise the certificate job with disposable directories and no external requests."""
from pathlib import Path
import importlib.machinery
import importlib.util
import subprocess
import tempfile
import unittest
from unittest.mock import patch

loader = importlib.machinery.SourceFileLoader("acme_job", str(Path(__file__).resolve().parents[1] /
                                                           "packaging/ubuntu/acme"))
job = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(job)


class Certificates(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        job.ETC = job.STATE = Path(folder.name)
        job.OWNER = job.os.getuid()

    def test_http(self):
        options = dict(challenge="http", email="admin@example.com")
        with patch.object(subprocess, "check_output") as live, patch.object(subprocess, "run") as run:
            for active, redirect, expected in [(False, None, "--standalone"),
                                               (True, None, "--standalone"), (True, 80, "--webroot")]:
                live.return_value = b'{"redirect":80}' if redirect else b'{"redirect":null}'
                run.return_value.returncode = int(not active)
                job.request("logs.example.com", options)
                cmd = run.call_args.args[0]
                self.assertIn(expected, cmd)
                self.assertIn("--keep-until-expiring", cmd)
                self.assertEqual(job.WEBROOT in cmd, redirect == 80)

    def test_dns(self):
        for provider in ["cloudflare", "rfc2136"]:
            path = job.ETC / f"dns-{provider}.ini"
            path.write_text("opaque")
            path.chmod(0o600)
            with patch.object(Path, "lstat") as info, patch.object(subprocess, "run") as run:
                info.return_value.st_uid = 0
                info.return_value.st_mode = 0o600
                options = dict(dns=provider, email="admin@example.com")
                job.request("logs.example.com", options)
                cmd = run.call_args.args[0]
                self.assertIn("--keep-until-expiring", cmd)
                self.assertIn(f"--dns-{provider}-credentials", cmd)
                self.assertNotIn("opaque", str(cmd))
                with self.assertRaises(ValueError):
                    job.request("../invalid", options)
                with self.assertRaises(ValueError):
                    job.request("logs.example.com", dict(options, dns="other"))

    def test_rotation(self):
        src = job.ETC / "incoming"
        src.mkdir()
        host = "logs.example.com"
        current = job.ETC / "tls" / host / "current"
        with patch.object(job.os, "chown"), patch.object(subprocess, "run") as run:
            run.return_value.returncode = 0
            (src / "fullchain.pem").write_text("first")
            (src / "privkey.pem").write_text("key")
            job.publish([(host, src)], 100)
            original = current.readlink()
            self.assertEqual(run.call_args.args[0][1], "reload")
            run.reset_mock()
            job.publish([(host, src)], 100)
            run.assert_not_called()
            (src / "fullchain.pem").write_text("second")
            run.side_effect = subprocess.CalledProcessError(1, "check")
            with self.assertRaises(subprocess.CalledProcessError):
                job.publish([(host, src)], 100)
            self.assertEqual(current.readlink(), original)
            run.side_effect = None
            job.publish([(host, src)], 100)
            self.assertNotEqual(current.readlink(), original)
            self.assertEqual((current / "fullchain.pem").read_text(), "second")


if __name__ == "__main__":
    unittest.main()

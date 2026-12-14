"""Exercise the Ooblerg activation transaction without APT or live listeners."""
from pathlib import Path
import os
import runpy
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

SCRIPT = Path(__file__).resolve().parents[1] / 'packaging/ubuntu/site/update'


class SiteUpdate(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.enterContext(patch.dict(os.environ))
        self.update = runpy.run_path(str(SCRIPT))['main']
        self.env = self.update.__globals__
        self.listeners = self.env["listeners"]
        self.env.update(SYSTEMD=root, STATE=root, ACTIVE=root/'active', REJECTED=root/'rejected',
                        PENDING=root/'pending', candidate=Mock(return_value='0.6.0'),
                        installed=Mock(return_value='0.5.0'), run=Mock(), trial=Mock(),
                        install=Mock(), listeners=Mock())
        self.env['ACTIVE'].write_text('0.5.0')
        self.env['package']('0.5.0').touch()
        self.enterContext(patch.object(sys, 'argv', ['update']))
        self.enterContext(patch('os.umask'))

    def test_unchanged(self):
        self.env['candidate'].return_value = '0.5.0'
        self.update()
        self.env['install'].assert_not_called()
        self.env['listeners'].assert_not_called()

    def test_failed_trial_leaves_site_alone(self):
        self.env['trial'].side_effect = RuntimeError('bad listener')
        self.assertRaises(RuntimeError, self.update)
        self.env['install'].assert_not_called()
        self.env['listeners'].assert_not_called()
        self.assertFalse(self.env['PENDING'].exists())

    def test_rollback_and_hold(self):
        def install(version):
            self.env['installed'].return_value = version

        self.env['install'].side_effect = install
        self.env['listeners'].side_effect = [RuntimeError('live check failed'), None]
        self.assertRaises(RuntimeError, self.update)
        self.assertEqual(self.env['installed'](), '0.5.0')
        self.assertEqual(self.env['ACTIVE'].read_text(), '0.5.0')
        self.assertFalse(self.env['PENDING'].exists())
        with self.assertRaisesRegex(RuntimeError, 'Previous activation failed'):
            self.update()
        self.assertEqual(self.env['install'].call_count, 2)

    def test_interrupted_update_is_recovered_before_refresh(self):
        self.env['PENDING'].write_text('0.5.0 0.6.0')
        self.env['installed'].return_value = '0.6.0'
        self.update()
        self.env['candidate'].assert_not_called()
        self.env['install'].assert_called_once_with('0.5.0')
        self.env['listeners'].assert_called_once_with(True)

    def test_catalogue_opt_in(self):
        config = self.env["SYSTEMD"] / "ooblerg-server.service.d" / "50-squeeze-package.conf"
        self.listeners(True)
        run = self.env["run"]
        self.assertNotIn("ooblerg-server.service", str(run.call_args_list))
        config.parent.mkdir()
        config.touch()
        run.reset_mock()
        self.listeners(True)
        restarted = [c.args[2] for c in run.call_args_list if c.args[:2] == ("systemctl", "restart")]
        self.assertEqual(restarted, ["ooblerg-server.service", "squeeze-http.service", "squeeze-https.service"])

    def test_success(self):
        self.update()
        self.env['trial'].assert_called_once_with(self.env['package']('0.6.0'))
        self.env['install'].assert_called_once_with('0.6.0')
        self.env['listeners'].assert_called_once_with(True)
        self.assertEqual(self.env['ACTIVE'].read_text(), '0.6.0')
        self.assertFalse(self.env['PENDING'].exists())


if __name__ == '__main__':
    unittest.main()

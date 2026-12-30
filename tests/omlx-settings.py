import importlib.util
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


script = Path(__file__).resolve().parents[1] / "modules/programs/omlx/merge-settings.py"
spec = importlib.util.spec_from_file_location("omlx_settings", script)
omlx = importlib.util.module_from_spec(spec)
spec.loader.exec_module(omlx)

limits = {
    "cache": {"ssd_cache_max_size": "32GB", "hot_cache_max_size": "32GB"},
    "idle_timeout": {"idle_timeout_seconds": 1800},
}


class SettingsTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name) / "home"
        self.app = self.home / "Applications/oMLX.app"
        self.app.mkdir(parents=True)
        self.system_apps = Path(temp.name) / "Applications"
        self.path = self.home / ".omlx/settings.json"
        self.path.parent.mkdir()
        self.settings = {
            "cache": {"ssd_cache_max_size": "auto", "hot_cache_max_size": "64GB", "enabled": True},
            "idle_timeout": {"idle_timeout_seconds": None, "other": 3},
            "api": {"key": "private-test-value"},
        }
        self.path.write_text(json.dumps(self.settings))
        self.path.chmod(0o600)

    def test_context_only_for_ds4f(self):
        path = self.path.with_name("model_settings.json")
        data = {"version": 3, "models": {"flash": {"model_alias": "ds4f", "mtp_enabled": True}, "other": {}}}
        path.write_text(json.dumps(data))
        omlx.apply_limits(self.home, self.system_apps, dict(limits, ds4fContext=307200))
        data["models"]["flash"]["max_context_window"] = 307200
        self.assertEqual(json.loads(path.read_text()), data)
        self.assertNotIn("ds4fContext", json.loads(self.path.read_text()))

    def apply(self):
        omlx.apply_limits(self.home, self.system_apps, limits)

    def test_merge_preserves_other_fields_owner_and_idempotence(self):
        original = self.path.stat()
        self.apply()
        self.settings["cache"].update(limits["cache"])
        self.settings["idle_timeout"].update(limits["idle_timeout"])
        self.assertEqual(json.loads(self.path.read_bytes()), self.settings)
        updated = self.path.stat()
        self.assertNotEqual(updated.st_ino, original.st_ino)
        self.assertEqual((updated.st_uid, updated.st_gid), (original.st_uid, original.st_gid))
        self.assertEqual(stat.S_IMODE(updated.st_mode), 0o600)
        self.apply()
        self.assertEqual(omlx.revision(self.path.stat()), omlx.revision(updated))

    def test_missing_install_or_settings_is_a_noop(self):
        self.app.rmdir()
        original = self.path.read_bytes()
        self.apply()
        self.assertEqual(self.path.read_bytes(), original)
        (self.system_apps / "oMLX.app").mkdir(parents=True)
        self.path.unlink()
        self.path.parent.rmdir()
        self.apply()
        self.assertFalse(self.path.parent.exists())
        self.path.parent.mkdir()
        self.path.write_text("{}")
        self.apply()
        self.assertEqual(json.loads(self.path.read_bytes()), limits)
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o600)

    def test_failed_private_write_leaves_original_file_intact(self):
        before = self.path.read_bytes()
        original = self.path.stat()

        def fail_write(fd):
            self.assertEqual(stat.S_IMODE(os.fstat(fd).st_mode), 0o600)
            raise OSError("disk full")

        with patch.object(omlx.os, "fsync", side_effect=fail_write), self.assertRaises(OSError):
            self.apply()
        self.assertEqual(self.path.read_bytes(), before)
        self.assertEqual(omlx.revision(self.path.stat()), omlx.revision(original))
        self.assertEqual(list(self.path.parent.iterdir()), [self.path])

    def test_invalid_settings_and_symlinks_are_preserved_without_logging_content(self):
        original = self.path.read_bytes()
        target = self.home / "other"
        self.path.rename(target)
        self.path.symlink_to(target)
        with self.assertRaises(OSError):
            self.apply()
        self.assertTrue(self.path.is_symlink())
        self.assertEqual(target.read_bytes(), original)
        self.path.unlink()
        for invalid in ('{"private-test-value"', '{"cache": "private-test-value"}'):
            with self.subTest(invalid=invalid):
                self.path.write_text(invalid)
                result = subprocess.run(
                    [sys.executable, "-I", script, json.dumps(limits)],
                    env={**os.environ, "HOME": str(self.home)},
                    capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn(b"private-test-value", result.stdout + result.stderr)
                self.assertEqual(self.path.read_text(), invalid)
                self.assertEqual(list(self.path.parent.iterdir()), [self.path])

    def test_concurrent_save_or_removal_wins(self):
        for operation in ("replace", "edit", "remove"):
            with self.subTest(operation=operation):
                self.path.write_text('{"app": 1}')
                saved = '{"app": 2}'

                def save_during_merge(_fd):
                    if operation == "replace":
                        new = self.home / "updated"
                        new.write_text(saved)
                        new.replace(self.path)
                    elif operation == "edit":
                        self.path.write_text(saved)
                    else:
                        self.path.unlink()

                with patch.object(omlx.os, "fsync", side_effect=save_during_merge):
                    self.apply()
                if operation == "remove":
                    self.assertEqual(list(self.path.parent.iterdir()), [])
                else:
                    self.assertEqual(self.path.read_text(), saved)
                    self.assertEqual(list(self.path.parent.iterdir()), [self.path])


if __name__ == "__main__":
    unittest.main()

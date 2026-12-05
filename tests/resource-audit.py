import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/resource-audit.py"
spec = importlib.util.spec_from_file_location("audit", SCRIPT)
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)


class AuditTest(unittest.TestCase):
    def setUp(self):
        self.responses = {
            ("sysctl", "-n", "kern.memorystatus_vm_pressure_level"): "1",
            ("memory_pressure", "-Q"): "The system has 274877906944 (16777216 pages with a page size of 16384).\nSystem-wide memory free percentage: 3%",
            ("df", "-Pk", str(Path.home())): "/dev/disk3s5 10000 7500 1000 89% /System/Volumes/Data",
            ("ps", "-axo", "rss=,ucomm="): "50 App Helper\n300 /private/secret\n90 Finder\n2 ps",
        }
        self.notifications = []
        self.notify_result = ""
        mock = patch.object(audit, "output", side_effect=self.output)
        self.commands = mock.start()
        self.addCleanup(mock.stop)

    def output(self, *command):
        if command[0] == "osascript":
            self.notifications.append(command[-1])
            return self.notify_result
        return self.responses[command]

    def pressure(self, raw):
        self.responses["sysctl", "-n", "kern.memorystatus_vm_pressure_level"] = raw

    def test_pressure_and_disk_are_independent(self):
        for raw, expected in [("1", "normal"), ("2", "warning"), ("4", "critical"), ("3", "unknown"), (None, "unknown")]:
            self.pressure(raw)
            sample = audit.snapshot()
            self.assertEqual(sample["pressure"], expected)
            self.assertEqual(sample["pressure_level"], int(raw) if raw is not None else None)
            self.assertEqual(sample["memory_total_bytes"], 256 * 1024**3)
            self.assertEqual(sample["memory_free_pct"], 3)
            self.assertEqual(sample["disk"]["free_pct"], 10)
            if expected in {"warning", "critical"}:
                self.assertEqual(sample["top_rss_names"], ["Finder", "App Helper", "ps"])
            else:
                self.assertNotIn("top_rss_names", sample)
            if raw == "1":
                self.assertEqual(audit.alerts(sample), {})
        ps = ("ps", "-axo", "rss=,ucomm=")
        self.assertEqual(sum(call.args == ps for call in self.commands.call_args_list), 2)

    def test_missing_diagnostics(self):
        self.pressure("4")
        self.responses["ps", "-axo", "rss=,ucomm="] = None
        self.responses["memory_pressure", "-Q"] = "System-wide memory free percentage: 101%"
        self.responses["df", "-Pk", str(Path.home())] = "malformed"
        sample = audit.snapshot()
        self.assertEqual(sample["pressure"], "critical")
        for key in ("disk", "memory_free_pct", "memory_total_bytes", "top_rss_names"):
            self.assertIsNone(sample[key])
        self.assertEqual(set(audit.alerts(sample)), {"critical", "disk-unknown"})

    def test_cooldown_escalation_and_retention(self):
        self.responses["df", "-Pk", str(Path.home())] = "/dev/mock 10000 7500 999 89% /"
        self.pressure("2")
        with tempfile.TemporaryDirectory() as tmp, patch.object(audit, "HISTORY_LIMIT", 4):
            directory = Path(tmp) / "resource-audit"

            def tick(now):
                with patch.object(audit.time, "time", return_value=now):
                    audit.record(directory)
                return [json.loads(line) for line in (directory / "history.jsonl").read_text().splitlines()]

            self.assertEqual(tick(0)[-1]["notified"], ["warning", "disk-low"])
            self.assertIn("disk-maintenance.log", self.notifications[0])
            self.assertNotIn("notified", tick(900)[-1])
            self.pressure("4")
            self.notify_result = None
            self.assertEqual(tick(1800)[-1]["notification_failed"], ["critical"])
            self.notify_result = ""
            self.assertEqual(tick(2700)[-1]["notified"], ["critical"])
            for now in [3600, 4500, 5400, 6300]:
                self.assertNotIn("notified", tick(now)[-1])
            rows = tick(audit.REMINDER_SECONDS)
            self.assertEqual(rows[-1]["notified"], ["disk-low"])
            self.assertEqual(len(rows), 4)
            self.assertEqual(len(self.notifications), 4)

    def test_notification_center_disconnect_retries_next_sample(self):
        with tempfile.TemporaryDirectory() as tmp:
            notifier = Path(tmp) / "osascript"
            notifier.write_text("#!/bin/sh\necho 'Connection to notification center invalid.' >&2\n")
            notifier.chmod(0o700)
            env = {**os.environ, "XDG_STATE_HOME": tmp, "PATH": tmp}
            args = [sys.executable, "-I", str(SCRIPT)]
            subprocess.run(args, check=True, env=env)
            notifier.write_text("#!/bin/sh\nexit 0\n")
            subprocess.run(args, check=True, env=env)
            history = Path(tmp) / "resource-audit" / "history.jsonl"
            failed, retried = [json.loads(line) for line in history.read_text().splitlines()]
            reasons = ["pressure-unknown", "disk-unknown"]
            self.assertEqual(failed["notification_failed"], reasons)
            self.assertNotIn("last_notified", failed)
            self.assertEqual(retried["notified"], reasons)

    def test_cli_privacy_and_dry_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = {**os.environ, "XDG_STATE_HOME": tmp, "PATH": tmp}
            args = [sys.executable, "-I", str(SCRIPT)]
            sample = json.loads(subprocess.check_output([*args, "--dry-run"], env=env))
            self.assertEqual(sample["pressure"], "unknown")
            self.assertIsNone(sample["disk"])
            self.assertEqual(list(Path(tmp).iterdir()), [])
            subprocess.run(args, check=True, env=env)
            directory = Path(tmp) / "resource-audit"
            self.assertEqual(directory.stat().st_mode & 0o777, 0o700)
            for child in directory.iterdir():
                self.assertEqual(child.stat().st_mode & 0o777, 0o600)
            row = json.loads((directory / "history.jsonl").read_text())
            self.assertEqual(row["notification_failed"], ["pressure-unknown", "disk-unknown"])
            processes = [subprocess.Popen(args, env=env) for _ in range(3)]
            self.assertEqual([process.wait(timeout=15) for process in processes], [0, 0, 0])
            rows = (directory / "history.jsonl").read_text().splitlines()
            self.assertEqual(len([json.loads(line) for line in rows]), 4)


if __name__ == "__main__":
    unittest.main()

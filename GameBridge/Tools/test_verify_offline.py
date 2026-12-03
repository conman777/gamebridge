"""Observe offline supervision using disposable Python children, never an engine."""
import importlib.util
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).with_name("verify-offline.py")
specification = importlib.util.spec_from_file_location("offline_verification", SCRIPT)
offline = importlib.util.module_from_spec(specification)
specification.loader.exec_module(offline)


class OfflineVerificationTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="gamebridge-auto-fixture-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.scratch = self.root / "scratch"

    def command(self, code, timeout=3):
        return {"name": "Synthetic Python check", "cwd": str(self.root),
                "argv": [sys.executable, "-u", "-c", code], "timeout": timeout,
                "terminationGrace": 0.25}

    def status(self):
        return json.loads((self.scratch / "auto-status.json").read_text())

    def test_success_can_restart_without_reusing_old_passes(self):
        marker = self.root / "executions"
        code = "from pathlib import Path; p=Path(%r); p.write_text((p.read_text() if p.exists() else '')+'run\\n')" % str(marker)
        for expected in (1, 2):
            offline.run_commands([self.command(code)], self.scratch, dict(os.environ))
            report = self.status()
            self.assertEqual(report["state"], "passed")
            self.assertEqual(report["completedSteps"], 1)
            self.assertEqual(len(report["steps"]), 1)
            self.assertIsNone(report["activeStep"])
            self.assertIsNotNone(report["finishedAtUTC"])
            self.assertEqual(len(marker.read_text().splitlines()), expected)

    def test_failure_records_exit_and_does_not_start_the_next_step(self):
        marker = self.root / "must-not-exist"
        commands = [self.command("raise SystemExit(7)"),
                    self.command("from pathlib import Path; Path(%r).touch()" % str(marker))]
        with self.assertRaises(subprocess.CalledProcessError):
            offline.run_commands(commands, self.scratch, dict(os.environ))
        report = self.status()
        self.assertEqual(report["state"], "failed")
        self.assertEqual(report["steps"][0]["exitCode"], 7)
        self.assertEqual(report["completedSteps"], 0)
        self.assertFalse(marker.exists())

    def test_timeout_is_bounded_and_recorded(self):
        started = time.monotonic()
        with self.assertRaises(subprocess.TimeoutExpired):
            offline.run_commands([self.command("import time; time.sleep(30)", 0.15)],
                                 self.scratch, dict(os.environ))
        self.assertLess(time.monotonic() - started, 2)
        self.assertEqual(self.status()["state"], "timed-out")
        self.assertEqual(self.status()["steps"][0]["exitCode"], 124)

    def test_failed_command_stops_a_remaining_descendant(self):
        marker = self.root / "owned-group"
        worker = ("import os,subprocess,sys; from pathlib import Path; "
                  "child=subprocess.Popen([sys.executable,'-c','import time; time.sleep(30)']); "
                  "Path(%r).write_text(str(os.getpgrp())); raise SystemExit(7)" % str(marker))
        driver = ("import importlib.util,os; from pathlib import Path; "
                  "s=importlib.util.spec_from_file_location('offline',%r); "
                  "m=importlib.util.module_from_spec(s); s.loader.exec_module(m); "
                  "m.run_commands(%r,Path(%r),dict(os.environ))" %
                  (str(SCRIPT), [self.command(worker)], str(self.scratch)))
        process = subprocess.Popen([sys.executable, "-u", "-c", driver],
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE)
        pipes_closed = False
        try:
            # EOF requires the leftover child to close the inherited output pipes.
            process.communicate(timeout=5)
            pipes_closed = True
            self.assertEqual(process.returncode, 1)
            self.assertTrue(marker.exists())
            self.assertEqual(self.status()["state"], "failed")
            self.assertEqual(self.status()["steps"][0]["exitCode"], 7)
        finally:
            if not pipes_closed:
                if process.poll() is None:
                    process.send_signal(signal.SIGTERM)
                if marker.exists():
                    try:
                        os.killpg(int(marker.read_text()), signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                process.communicate(timeout=5)

    def test_sigterm_stops_descendants_releases_lock_and_records_cancellation(self):
        marker = self.root / "worker-started"
        worker = ("import os,subprocess,sys,time; from pathlib import Path; "
                  "child=subprocess.Popen([sys.executable,'-c','import time; time.sleep(30)']); "
                  "Path(%r).write_text(str(os.getpgrp())); time.sleep(30)" % str(marker))
        driver = ("import importlib.util,os; from pathlib import Path; "
                  "s=importlib.util.spec_from_file_location('offline',%r); "
                  "m=importlib.util.module_from_spec(s); s.loader.exec_module(m); "
                  "m.run_commands(%r,Path(%r),dict(os.environ))" %
                  (str(SCRIPT), [self.command(worker, 30)], str(self.scratch)))
        process = subprocess.Popen([sys.executable, "-u", "-c", driver],
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE)
        pipes_closed = False
        try:
            deadline = time.monotonic() + 5
            while not marker.exists() and time.monotonic() < deadline and process.poll() is None:
                time.sleep(0.01)
            self.assertTrue(marker.exists(), "Synthetic child never reached its running state")
            before = (self.scratch / "auto-status.json").read_bytes()
            with self.assertRaisesRegex(ValueError, "already owns"):
                offline.run_commands([self.command("raise SystemExit(99)")], self.scratch, dict(os.environ))
            self.assertEqual((self.scratch / "auto-status.json").read_bytes(), before)
            process.send_signal(signal.SIGTERM)
            # The grandchild inherits these pipes; EOF proves it no longer holds them.
            process.communicate(timeout=5)
            pipes_closed = True
            self.assertEqual(process.returncode, 143)
            self.assertEqual(self.status()["state"], "cancelled")
            self.assertEqual(self.status()["steps"][0]["exitCode"], 143)
            offline.run_commands([self.command("pass")], self.scratch, dict(os.environ))
            self.assertEqual(self.status()["state"], "passed")
        finally:
            if not pipes_closed:
                if process.poll() is None:
                    process.send_signal(signal.SIGTERM)
                if marker.exists():
                    try:
                        os.killpg(int(marker.read_text()), signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                process.communicate(timeout=5)

    def test_default_plan_does_not_create_caches_outputs_or_status(self):
        output = self.root / "uncreated-output"
        result = subprocess.run([sys.executable, str(SCRIPT), "--package", "--scratch-dir", str(self.scratch),
                                 "--output-dir", str(output)], capture_output=True, text=True, timeout=5,
                                env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"))
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertFalse(report["executed"])
        self.assertFalse(report["launchesAppOrWine"])
        self.assertFalse(report["launchesSteamOrGames"])
        self.assertIn("Packaged release diagnostic checks", [step["name"] for step in report["commands"]])
        self.assertFalse(self.scratch.exists())
        self.assertFalse(output.exists())

    def test_stop_between_steps_preserves_passed_step_and_skips_next(self):
        marker = self.root / "next-step-must-not-run"
        original = offline.write_status
        def stop_after_first(path, value):
            original(path, value)
            if value["state"] == "running" and value["completedSteps"] == 1:
                os.kill(os.getpid(), signal.SIGTERM)
        commands = [self.command("pass"),
                    self.command("from pathlib import Path; Path(%r).touch()" % str(marker))]
        with patch.object(offline, "write_status", side_effect=stop_after_first):
            with self.assertRaises(SystemExit) as stopped:
                offline.run_commands(commands, self.scratch, dict(os.environ))
        self.assertEqual(stopped.exception.code, 143)
        report = self.status()
        self.assertEqual(report["state"], "cancelled")
        self.assertEqual(report["completedSteps"], 1)
        self.assertEqual(report["steps"][0]["state"], "passed")
        self.assertFalse(marker.exists())

    def test_stop_during_initial_status_is_recorded_before_any_command(self):
        original = offline.write_status
        def stop_after_initial(path, value):
            original(path, value)
            if value["state"] == "running" and not value["steps"]:
                os.kill(os.getpid(), signal.SIGTERM)
        with patch.object(offline, "write_status", side_effect=stop_after_initial):
            with self.assertRaises(SystemExit) as stopped:
                offline.run_commands([self.command("raise SystemExit(99)")], self.scratch, dict(os.environ))
        self.assertEqual(stopped.exception.code, 143)
        self.assertEqual(self.status()["state"], "cancelled")
        self.assertEqual(self.status()["steps"], [])

    def test_outer_stop_reaps_nested_term_ignoring_workers(self):
        ready = self.root / "grandchild-ready"
        worker_group, middle_group = self.root / "worker-group", self.root / "middle-group"
        child = ("import signal,time; from pathlib import Path; "
                 "signal.signal(signal.SIGTERM,signal.SIG_IGN); "
                 "Path(%r).touch(); time.sleep(30)" % str(ready))
        worker = ("import os,signal,subprocess,sys,time; from pathlib import Path; "
                  "signal.signal(signal.SIGTERM,signal.SIG_IGN); "
                  "child=subprocess.Popen([sys.executable,'-c',%r]); "
                  "\nwhile not Path(%r).exists(): time.sleep(0.01)\n"
                  "Path(%r).write_text(str(os.getpgrp())); time.sleep(30)" %
                  (child, str(ready), str(worker_group)))
        middle = ("import importlib.util,os; from pathlib import Path; "
                  "s=importlib.util.spec_from_file_location('offline',%r); "
                  "m=importlib.util.module_from_spec(s); s.loader.exec_module(m); "
                  "Path(%r).write_text(str(os.getpgrp())); "
                  "m.run_commands(%r,Path(%r),dict(os.environ))" %
                  (str(SCRIPT), str(middle_group), [self.command(worker, 30)], str(self.root / "inner")))
        middle_command = self.command(middle, 30)
        # The inner group has 0.25s to escalate, before its supervisor's 0.75s.
        middle_command["terminationGrace"] = 0.75
        driver = ("import importlib.util,os; from pathlib import Path; "
                  "s=importlib.util.spec_from_file_location('offline',%r); "
                  "m=importlib.util.module_from_spec(s); s.loader.exec_module(m); "
                  "m.run_commands(%r,Path(%r),dict(os.environ))" %
                  (str(SCRIPT), [middle_command], str(self.scratch)))
        process = subprocess.Popen([sys.executable, "-u", "-c", driver], stdin=subprocess.DEVNULL,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        pipes_closed = False
        try:
            deadline = time.monotonic() + 5
            while not worker_group.exists() and time.monotonic() < deadline and process.poll() is None:
                time.sleep(0.01)
            self.assertTrue(worker_group.exists(), "Nested synthetic workers never became ready")
            process.send_signal(signal.SIGTERM)
            time.sleep(0.05)
            process.send_signal(signal.SIGTERM)
            time.sleep(0.05)
            process.send_signal(signal.SIGINT)
            process.communicate(timeout=5)
            pipes_closed = True
            self.assertEqual(process.returncode, 143)
            self.assertEqual(self.status()["state"], "cancelled")
            inner = json.loads((self.root / "inner/auto-status.json").read_text())
            self.assertEqual(inner["state"], "cancelled")
        finally:
            if not pipes_closed:
                if process.poll() is None:
                    process.send_signal(signal.SIGTERM)
                for marker in (worker_group, middle_group):
                    if marker.exists():
                        try:
                            os.killpg(int(marker.read_text()), signal.SIGKILL)
                        except ProcessLookupError:
                            pass
                process.communicate(timeout=5)


if __name__ == "__main__":
    unittest.main()

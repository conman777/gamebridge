"""Browser experiment checks with synthetic executables and mocked native sessions only."""

from contextlib import ExitStack, redirect_stderr, redirect_stdout
import importlib.util
import io
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


SCRIPT_DIR = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("probe_native_steam_browser", SCRIPT_DIR / "probe-native-steam-browser.py")
probe = importlib.util.module_from_spec(SPEC)
with patch.object(sys, "path", [str(SCRIPT_DIR), *sys.path]):
    SPEC.loader.exec_module(probe)
REAL_KILL = os.kill
REAL_REPLACE = os.replace
REAL_LINK = os.link


class BrowserProbeTests(unittest.TestCase):
    def setUp(self):
        lab_guard = patch.object(probe.native, "validate_lab")
        lab_guard.start()
        self.addCleanup(lab_guard.stop)
        temporary = tempfile.TemporaryDirectory(prefix="native-browser-offline-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.lab = self.root / "native lab"
        self.steam = self.root / "Steam with spaces"
        self.helper = self.steam / probe.HELPER_RELATIVE
        self.original = self.helper.with_name(probe.ORIGINAL_NAME)
        self.wrapper = self.root / "wrapper.exe"
        self.official_bytes = b"MZsynthetic official helper"
        self.wrapper_bytes = b"MZsynthetic diagnostic wrapper"
        self.helper.parent.mkdir(parents=True)
        self.helper.write_bytes(self.official_bytes)
        self.helper.chmod(0o750)
        self.wrapper.write_bytes(self.wrapper_bytes)
        (self.steam / "steam.exe").write_bytes(b"MZsynthetic steam")
        game = self.steam / probe.native.CS2_RELATIVE
        game.parent.mkdir(parents=True)
        game.write_bytes(b"MZsynthetic cs2")
        self.calls = []
        self.launch_action = lambda: 0
        self.cleanup_status = 0
        self.cleanup_statuses = {}
        self.remaining_names = []
        self.args = ["--steam-dir", str(self.steam), "--prefix", "browser-test", "--wrapper", str(self.wrapper)]

    def recovery(self):
        return next((self.lab / "experiments/native-steam-browser").glob("*/recovery.json"))

    def call_runner(self, command, timeout, *, env=None):
        self.calls.append((command, timeout, env))
        if str(probe.NATIVE_HELPER) in command:
            self.assertEqual(self.helper.read_bytes(), self.wrapper_bytes)
            self.assertEqual(self.original.read_bytes(), self.official_bytes)
            record = json.loads(self.recovery().read_text())
            self.assertEqual(record["phase"], "wrapped")
            backup = Path(record["backup"])
            self.assertEqual(backup.read_bytes(), self.official_bytes)
            self.assertNotEqual(backup.stat().st_ino, self.original.stat().st_ino,
                                "Updating the helper copy must not change its recovery backup")
            self.assertIn("--software-steam-browser", command)
            self.assertIn("--steam-arg=-noverifyfiles", command)
            self.assertEqual(command[command.index("--timeout") + 1], "90")
            return self.launch_action()
        self.assertIn(command[-1], ("-k", "-w"))
        self.assertEqual(env["WINEPREFIX"], str(self.lab / "prefixes/browser-test"))
        # Both prefix cleanup commands must run while the wrapper and original copy still exist.
        self.assertTrue(self.helper.exists() or self.remaining_names == ["helper deleted"])
        self.assertTrue(self.original.exists())
        return self.cleanup_statuses.get(command[-1], self.cleanup_status)

    def run_probe(self, *, live=True, extra=(), run_patch=None):
        output = io.StringIO()
        with ExitStack() as stack:
            stack.enter_context(patch.object(probe.native, "lab_root", return_value=self.lab))
            stack.enter_context(patch.object(probe, "running_session_names", side_effect=lambda: self.remaining_names))
            stack.enter_context(patch.object(probe.native, "call_runner", side_effect=self.call_runner))
            stack.enter_context(patch.object(probe.subprocess, "run", side_effect=AssertionError("Unexpected command")))
            if run_patch is not None:
                stack.enter_context(run_patch)
            stack.enter_context(redirect_stdout(output))
            stack.enter_context(redirect_stderr(output))
            status = probe.main([*self.args, *( ["--run-experiment"] if live else []), *extra])
        return status, output.getvalue()

    def assert_restored(self, *, preserved_original=False):
        self.assertEqual(self.helper.read_bytes(), self.official_bytes)
        self.assertEqual(self.helper.stat().st_mode & 0o777, 0o750)
        self.assertEqual(self.original.exists(), preserved_original)
        record = json.loads(self.recovery().read_text())
        self.assertEqual(Path(record["backup"]).read_bytes(), self.official_bytes)
        self.assertTrue(record["official_helper_restored"])
        self.assertEqual(record["phase"], "restored")
        self.assertFalse(record["ui_verified"])
        held_paths = {Path(entry["path"]) for entry in record.get("held_files", [])}
        self.assertEqual(set(self.helper.parent.glob(".gamebridge-browser-*")), held_paths)
        self.assertTrue(all(path.exists() for path in held_paths))

    def test_dry_run_never_creates_backups_or_replaces_files_or_launches(self):
        status, output = self.run_probe(live=False)
        self.assertEqual(status, 0)
        self.assertTrue(json.loads(output)["dry_run"])
        self.assertEqual(self.helper.read_bytes(), self.official_bytes)
        self.assertFalse(self.original.exists())
        self.assertFalse(self.lab.exists())
        self.assertEqual(self.calls, [])

    def test_normal_session_cleans_native_prefix_before_restoring(self):
        status, _ = self.run_probe()
        self.assertEqual(status, 0)
        self.assertEqual([command[-1] for command, _, _ in self.calls[1:]], ["-k", "-w"])
        self.assert_restored()

    def test_preexisting_matching_original_copy_is_preserved_unchanged(self):
        self.original.write_bytes(self.official_bytes)
        self.original.chmod(0o640)
        before = self.original.stat()
        self.assertEqual(self.run_probe()[0], 0)
        self.assert_restored(preserved_original=True)
        self.assertEqual(self.original.stat().st_ino, before.st_ino)
        self.assertEqual(self.original.stat().st_mode, before.st_mode)

    def test_different_original_copy_is_refused_without_mutation(self):
        self.original.write_bytes(b"MZpreexisting different helper")
        with self.assertRaises(SystemExit) as error:
            self.run_probe()
        self.assertEqual(error.exception.code, 2)
        self.assertEqual(self.helper.read_bytes(), self.official_bytes)
        self.assertEqual(self.original.read_bytes(), b"MZpreexisting different helper")
        self.assertEqual(self.calls, [])
        self.assertFalse(self.lab.exists())

    def test_running_windows_steam_is_refused_before_backup_or_launch(self):
        self.remaining_names = ["steam.exe"]
        with self.assertRaises(SystemExit) as error:
            self.run_probe()
        self.assertEqual(error.exception.code, 2)
        self.assertEqual(self.helper.read_bytes(), self.official_bytes)
        self.assertFalse(self.original.exists())
        self.assertFalse(self.lab.exists())

    def test_launch_exception_still_stops_prefix_and_restores(self):
        def fail():
            raise RuntimeError("synthetic launch failure")
        self.launch_action = fail
        self.assertEqual(self.run_probe()[0], 1)
        self.assert_restored()
        self.assertEqual([command[-1] for command, _, _ in self.calls[1:]], ["-k", "-w"])

    def test_timeout_stops_prefix_and_restores(self):
        def timeout():
            raise subprocess.TimeoutExpired(["synthetic-native-helper"], 390)
        self.launch_action = timeout
        self.assertEqual(self.run_probe()[0], 124)
        self.assert_restored()

    def assert_signal_cleanup(self, signum):
        before = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM)}
        self.launch_action = lambda: REAL_KILL(os.getpid(), signum)
        self.assertEqual(self.run_probe()[0], 128 + signum)
        self.assert_restored()
        self.assertEqual([command[-1] for command, _, _ in self.calls[1:]], ["-k", "-w"])
        self.assertEqual({sig: signal.getsignal(sig) for sig in before}, before)

    def test_actual_sigint_restores_after_prefix_cleanup(self):
        self.assert_signal_cleanup(signal.SIGINT)

    def test_actual_sigterm_restores_after_prefix_cleanup(self):
        self.assert_signal_cleanup(signal.SIGTERM)

    def test_interruption_during_atomic_install_restores_without_launching(self):
        interrupted = []
        def link(source, destination, **kwargs):
            installs_wrapper = Path(destination) == self.helper and Path(source).read_bytes() == self.wrapper_bytes
            result = REAL_LINK(source, destination, **kwargs)
            if installs_wrapper:
                REAL_KILL(os.getpid(), signal.SIGTERM)
                interrupted.append(True)
            return result
        self.assertEqual(self.run_probe(run_patch=patch.object(probe.os, "link", side_effect=link))[0], 143)
        self.assertEqual(interrupted, [True])
        self.assertEqual(self.calls, [])
        self.assert_restored()

    def test_unexpected_updater_change_is_preserved_with_recovery_backup(self):
        def update():
            self.helper.write_bytes(b"MZunexpected updater helper")
            return 0
        self.launch_action = update
        self.assertEqual(self.run_probe()[0], 1)
        self.assertEqual(self.helper.read_bytes(), b"MZunexpected updater helper")
        record = json.loads(self.recovery().read_text())
        self.assertEqual(record["phase"], "recovery-required")
        self.assertEqual(Path(record["backup"]).read_bytes(), self.official_bytes)

    def test_unexpected_original_copy_change_does_not_corrupt_backup_or_get_deleted(self):
        def update_copy():
            self.original.write_bytes(b"MZunexpected original copy")
            return 0
        self.launch_action = update_copy
        self.assertEqual(self.run_probe()[0], 1)
        self.assertEqual(self.helper.read_bytes(), self.official_bytes)
        self.assertEqual(self.original.read_bytes(), b"MZunexpected original copy")
        record = json.loads(self.recovery().read_text())
        self.assertEqual(Path(record["backup"]).read_bytes(), self.official_bytes)

    def test_identical_user_replacement_original_copy_is_preserved_by_identity(self):
        replacement = self.root / "user-replacement.exe"
        replacement.write_bytes(self.official_bytes)
        def replace_copy():
            REAL_REPLACE(replacement, self.original)
            return 0
        self.launch_action = replace_copy
        self.assertEqual(self.run_probe()[0], 1)
        self.assertEqual(self.original.read_bytes(), self.official_bytes)
        self.assertEqual(self.helper.read_bytes(), self.official_bytes)

    def test_identical_user_replacement_wrapper_is_preserved_by_identity(self):
        replacement = self.root / "user-replacement.exe"
        replacement.write_bytes(self.wrapper_bytes)
        def replace_wrapper():
            REAL_REPLACE(replacement, self.helper)
            return 0
        self.launch_action = replace_wrapper
        self.assertEqual(self.run_probe()[0], 1)
        self.assertEqual(self.helper.read_bytes(), self.wrapper_bytes)
        self.assertEqual(json.loads(self.recovery().read_text())["phase"], "recovery-required")

    def test_failed_prefix_cleanup_defers_restore_and_retains_backup(self):
        self.cleanup_status = 9
        self.assertEqual(self.run_probe()[0], 1)
        self.assertEqual(self.helper.read_bytes(), self.wrapper_bytes)
        self.assertTrue(self.original.exists())
        record = json.loads(self.recovery().read_text())
        self.assertEqual(record["phase"], "recovery-required")
        self.assertEqual(Path(record["backup"]).read_bytes(), self.official_bytes)

    def test_already_stopped_server_still_waits_and_restores(self):
        self.cleanup_statuses["-k"] = 1
        self.assertEqual(self.run_probe()[0], 0)
        self.assertEqual([call[0][-1] for call in self.calls[-2:]], ["-k", "-w"])
        self.assert_restored()

    def test_no_kill_target_does_not_bypass_failed_wait(self):
        self.cleanup_statuses.update({"-k": 1, "-w": 9})
        self.assertEqual(self.run_probe()[0], 1)
        self.assertEqual(self.helper.read_bytes(), self.wrapper_bytes)
        record = json.loads(self.recovery().read_text())
        self.assertEqual(record["phase"], "recovery-required")
        self.assertEqual(Path(record["backup"]).read_bytes(), self.official_bytes)

    def test_failed_final_process_enumeration_reports_recovery_required(self):
        calls = 0
        def enumerate_names():
            nonlocal calls
            calls += 1
            if calls == 3:
                raise subprocess.CalledProcessError(1, ["/bin/ps", "-axo", "comm="])
            return []
        status, output = self.run_probe(run_patch=patch.object(probe, "running_session_names", side_effect=enumerate_names))
        self.assertEqual(status, 1)
        self.assertEqual(self.helper.read_bytes(), self.wrapper_bytes)
        record = json.loads(self.recovery().read_text())
        self.assertEqual(record["phase"], "recovery-required")
        self.assertIn("/bin/ps", record["cleanup_error"])
        self.assertEqual(Path(record["backup"]).read_bytes(), self.official_bytes)
        self.assertEqual(json.loads(output)["phase"], "recovery-required")

    def test_surviving_cs2_after_prefix_wait_defers_restore(self):
        def leave_game():
            self.remaining_names = ["cs2.exe"]
            return 0
        self.launch_action = leave_game
        self.assertEqual(self.run_probe()[0], 1)
        self.assertEqual(self.helper.read_bytes(), self.wrapper_bytes)
        self.assertTrue(self.original.exists())
        self.assertEqual(json.loads(self.recovery().read_text())["phase"], "recovery-required")

    def test_failed_atomic_install_preserves_official_helper_and_removes_our_copy(self):
        def fail_link(source, destination, **kwargs):
            if Path(destination) == self.helper and Path(source).read_bytes() == self.wrapper_bytes:
                raise OSError("synthetic atomic install failure")
            return REAL_LINK(source, destination, **kwargs)
        self.assertEqual(self.run_probe(run_patch=patch.object(probe.os, "link", side_effect=fail_link))[0], 1)
        self.assert_restored()
        self.assertEqual(self.calls, [])

    def test_updater_write_immediately_before_restore_custody_is_preserved(self):
        changed = []
        def replace(source, destination):
            if Path(source) == self.helper and self.calls and not changed:
                self.helper.write_bytes(b"MZupdater write immediately before restore")
                changed.append(True)
            return REAL_REPLACE(source, destination)
        self.assertEqual(self.run_probe(run_patch=patch.object(probe.os, "replace", side_effect=replace))[0], 1)
        self.assertEqual(self.helper.read_bytes(), b"MZupdater write immediately before restore")
        record = json.loads(self.recovery().read_text())
        self.assertEqual(record["phase"], "recovery-required")
        self.assertTrue(any(Path(entry["path"]).read_bytes() == self.helper.read_bytes() for entry in record["held_files"]))

    def test_updater_write_immediately_before_install_custody_is_preserved(self):
        changed = []
        def replace(source, destination):
            if Path(source) == self.helper and not changed:
                self.helper.write_bytes(b"MZupdater write immediately before install")
                changed.append(True)
            return REAL_REPLACE(source, destination)
        self.assertEqual(self.run_probe(run_patch=patch.object(probe.os, "replace", side_effect=replace))[0], 1)
        self.assertEqual(self.helper.read_bytes(), b"MZupdater write immediately before install")
        self.assertEqual(self.calls, [])

    def test_concurrent_new_live_file_at_restore_publication_is_never_overwritten(self):
        changed = []
        def link(source, destination, **kwargs):
            if Path(destination) == self.helper and Path(source).read_bytes() == self.official_bytes and self.calls and not changed:
                self.helper.write_bytes(b"MZconcurrent restore-time replacement")
                changed.append(True)
            return REAL_LINK(source, destination, **kwargs)
        self.assertEqual(self.run_probe(run_patch=patch.object(probe.os, "link", side_effect=link))[0], 1)
        self.assertEqual(self.helper.read_bytes(), b"MZconcurrent restore-time replacement")
        self.assertEqual(json.loads(self.recovery().read_text())["phase"], "recovery-required")

    def test_concurrent_new_live_file_at_install_publication_is_never_overwritten(self):
        changed = []
        def link(source, destination, **kwargs):
            if Path(destination) == self.helper and Path(source).read_bytes() == self.wrapper_bytes and not changed:
                self.helper.write_bytes(b"MZconcurrent install-time replacement")
                changed.append(True)
            return REAL_LINK(source, destination, **kwargs)
        self.assertEqual(self.run_probe(run_patch=patch.object(probe.os, "link", side_effect=link))[0], 1)
        self.assertEqual(self.helper.read_bytes(), b"MZconcurrent install-time replacement")
        self.assertEqual(self.calls, [])

    def test_user_copy_write_before_retirement_is_preserved(self):
        def replace(source, destination):
            if Path(source) == self.original:
                self.original.write_bytes(b"MZuser write immediately before copy removal")
            return REAL_REPLACE(source, destination)
        self.assertEqual(self.run_probe(run_patch=patch.object(probe.os, "replace", side_effect=replace))[0], 1)
        self.assertEqual(self.original.read_bytes(), b"MZuser write immediately before copy removal")
        self.assertEqual(self.helper.read_bytes(), self.official_bytes)

    def test_late_write_through_open_handle_is_retained_in_custody(self):
        writer = []
        def keep_open_handle():
            writer.append(self.original.open("r+b"))
            return 0
        self.launch_action = keep_open_handle
        self.assertEqual(self.run_probe()[0], 0)
        self.assertFalse(self.original.exists())
        writer[0].seek(0)
        writer[0].write(b"MZlate user bytes through open handle")
        writer[0].truncate()
        writer[0].close()
        record = json.loads(self.recovery().read_text())
        self.assertTrue(any(Path(entry["path"]).read_bytes() == b"MZlate user bytes through open handle"
                            for entry in record["held_files"]))

    def test_process_detection_uses_comm_only_and_normalizes_windows_names(self):
        rows = "S:\\Steam\\steam.exe\nS:\\Steam\\bin\\cef\\cef.win64\\STEAMWEBHELPER.EXE\nG:\\game\\cs2.exe\n/bin/unrelated\n"
        completed = subprocess.CompletedProcess(["fixture"], 0, stdout=rows)
        with patch.object(probe.subprocess, "run", return_value=completed) as command:
            self.assertEqual(probe.running_session_names(), ["cs2.exe", "steam.exe", "steamwebhelper.exe"])
        command.assert_called_once_with(["/bin/ps", "-axo", "comm="], capture_output=True, text=True, check=True, timeout=10)


if __name__ == "__main__":
    unittest.main()

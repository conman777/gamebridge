"""Offline native launcher checks; fixtures contain no account data or real game binaries."""

from contextlib import ExitStack, contextmanager, redirect_stderr, redirect_stdout
import argparse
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
from unittest.mock import Mock


SCRIPT_DIR = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("run_native_cs2", SCRIPT_DIR / "run-native-cs2.py")
launcher = importlib.util.module_from_spec(SPEC)
with patch.object(sys, "path", [str(SCRIPT_DIR), *sys.path]):
    SPEC.loader.exec_module(launcher)


class NativeCS2Tests(unittest.TestCase):
    def setUp(self):
        lab_guard = patch.object(launcher, "validate_lab")
        lab_guard.start()
        self.addCleanup(lab_guard.stop)
        temporary = tempfile.TemporaryDirectory(prefix="native-cs2-test-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.lab = self.root / "native lab"
        self.prefix = self.lab / "prefixes/smoke-test"
        self.steam = self.root / "original Steam with spaces"
        (self.steam / launcher.CS2_RELATIVE).parent.mkdir(parents=True)
        (self.steam / "steam.exe").write_bytes(b"synthetic steam executable")
        (self.steam / launcher.CS2_RELATIVE).write_bytes(b"synthetic cs2 executable")

    def booted_prefix(self):
        (self.prefix / "drive_c/windows/system32").mkdir(parents=True, exist_ok=True)
        (self.prefix / "system.reg").write_text("synthetic Wine registry")

    def run_fixture(self, *, launch_exit=0, wait_timeout=False, bootstrap_exit=0, booted=False,
                    game_args=(), cleanup_exit=0, cleanup_wait_exit=0, software_browser=False, wait_interrupt=False, steam_args=()):
        if booted:
            self.booted_prefix()
        calls = []
        native_calls = []
        def call_runner(command, timeout, *, env=None):
            if command[-1] == "-w":
                native_calls.append((command, {"timeout": timeout, "env": env}))
                self.assertEqual(env["WINEPREFIX"], str(self.prefix))
                self.assertGreater(timeout, 0)
                if wait_timeout:
                    raise subprocess.TimeoutExpired(command, timeout)
                if wait_interrupt:
                    raise SystemExit(143)
                return 0
            calls.append((command, timeout))
            if "wineboot" in command:
                if not bootstrap_exit:
                    self.booted_prefix()
                return bootstrap_exit
            if "start" in command:
                self.assertEqual((self.prefix / "dosdevices/s:").resolve(), self.steam.parent)
                return launch_exit
            return 0
        def bounded(command, **kwargs):
            native_calls.append((command, kwargs))
            self.assertEqual(kwargs["env"]["WINEPREFIX"], str(self.prefix))
            self.assertGreater(kwargs["timeout"], 0)
            status = cleanup_exit if command[-1] == "-k" else cleanup_wait_exit
            return subprocess.CompletedProcess(command, status)
        with patch.object(launcher, "lab_root", return_value=self.lab), \
             patch.object(launcher, "call_runner", side_effect=call_runner), \
             patch.object(launcher, "run_bounded", side_effect=bounded), \
             redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            status = launcher.main(["--steam-dir", str(self.steam), "--prefix", "smoke-test", "--timeout", "15",
                                    *(["--software-steam-browser"] if software_browser else []),
                                    *("--steam-arg=" + value for value in steam_args),
                                    *(["--", *game_args] if game_args else [])])
        return status, calls, native_calls

    def run_dry_fixture(self, *, game_args=(), software_browser=False, steam_args=()):
        output = io.StringIO()
        errors = io.StringIO()
        with ExitStack() as stack:
            stack.enter_context(patch.object(launcher, "lab_root", return_value=self.lab))
            forbidden = []
            for target, name in ((launcher, "session"), (launcher, "call_runner"),
                                 (launcher, "run_bounded"), (launcher, "signal_handlers"),
                                 (launcher.subprocess, "Popen"), (launcher.subprocess, "run"),
                                 (launcher.signal, "signal")):
                forbidden.append(stack.enter_context(patch.object(
                    target, name, side_effect=AssertionError(f"Dry run called {name}"))))
            stack.enter_context(redirect_stdout(output))
            stack.enter_context(redirect_stderr(errors))
            try:
                status = launcher.main([
                    "--steam-dir", str(self.steam), "--prefix", "smoke-test", "--timeout", "15", "--dry-run",
                    *(["--software-steam-browser"] if software_browser else []),
                    *("--steam-arg=" + value for value in steam_args),
                    *(["--", *game_args] if game_args else []),
                ])
            except SystemExit as error:
                status = error.code
            for call in forbidden:
                call.assert_not_called()
        plan = json.loads(output.getvalue()) if output.getvalue() else None
        return status, plan, errors.getvalue()

    def test_dry_run_new_prefix_prints_plan_without_creating_or_starting_anything(self):
        status, plan, errors = self.run_dry_fixture()
        self.assertEqual(status, 0)
        self.assertEqual(errors, "")
        self.assertTrue(plan["dry_run"])
        self.assertFalse(plan["runtime_readiness_verified"])
        self.assertEqual(plan["prefix"], str(self.prefix))
        self.assertTrue(plan["bootstrap_required"])
        self.assertEqual(plan["steam_drive"], {
            "path": str(self.prefix / "dosdevices/s:"),
            "target": str(self.steam.parent),
            "create_required": True,
        })
        self.assertEqual(plan["dxmt_path"], str(self.lab / "stage/dxmt"))
        self.assertEqual(plan["timeout_seconds"], 15)
        command = plan["command"]
        directory = "S:\\" + self.steam.name
        self.assertEqual(command[command.index("start"):], [
            "start", "/wait", "/d", directory, directory + "\\steam.exe",
            "-applaunch", "730", *launcher.DEFAULT_GAME_ARGS,
        ])
        self.assertEqual(command[command.index("--prefix") + 1], "smoke-test")
        self.assertEqual(command[command.index("--dll-path") + 1], str(self.lab / "stage/dxmt"))
        self.assertEqual(command[command.index("--dll-overrides") + 1], launcher.DLL_OVERRIDES)
        self.assertEqual(command[command.index("--timeout") + 1], "15")
        self.assertIn("--keep-server", command)
        self.assertFalse(self.lab.exists())
        self.assertFalse(self.prefix.exists())

    def test_dry_run_preserves_prepared_prefix_and_exact_existing_mapping(self):
        self.booted_prefix()
        mapping = launcher.map_steam_drive(self.prefix, self.steam)
        identity = mapping.lstat().st_ino
        registry = (self.prefix / "system.reg").read_bytes()
        before = sorted(str(path.relative_to(self.root)) for path in self.root.rglob("*"))
        status, plan, errors = self.run_dry_fixture()
        self.assertEqual(status, 0)
        self.assertEqual(errors, "")
        self.assertFalse(plan["bootstrap_required"])
        self.assertFalse(plan["steam_drive"]["create_required"])
        self.assertEqual(mapping.lstat().st_ino, identity)
        self.assertEqual(mapping.resolve(), self.steam.parent)
        self.assertEqual((self.prefix / "system.reg").read_bytes(), registry)
        self.assertEqual(sorted(str(path.relative_to(self.root)) for path in self.root.rglob("*")), before)

    def test_dry_run_preserves_literal_arguments_and_steam_game_boundary(self):
        steam_args = ("-cef-disable-browser-underlays", "literal $HOME; $(echo steam) with spaces")
        game_args = ("-console", "+echo", "literal `echo game` & > output with spaces")
        status, plan, errors = self.run_dry_fixture(
            game_args=game_args, software_browser=True, steam_args=steam_args)
        self.assertEqual(status, 0)
        self.assertEqual(errors, "")
        command = plan["command"]
        directory = "S:\\" + self.steam.name
        self.assertEqual(command[command.index("start"):], [
            "start", "/wait", "/d", directory, directory + "\\steam.exe",
            "-cef-disable-gpu", "-cef-disable-gpu-compositing", *steam_args,
            "-applaunch", "730", *game_args,
        ])
        self.assertFalse(self.lab.exists())

    def test_dry_run_refuses_mapping_collision_without_writing_or_starting_anything(self):
        mapping = launcher.map_steam_drive(self.prefix, self.root / "different parent/Steam")
        identity = mapping.lstat().st_ino
        target = mapping.readlink()
        before = sorted(str(path.relative_to(self.root)) for path in self.root.rglob("*"))
        status, plan, errors = self.run_dry_fixture()
        self.assertEqual(status, 2)
        self.assertIsNone(plan)
        self.assertIn("another directory", errors)
        self.assertEqual(mapping.lstat().st_ino, identity)
        self.assertEqual(mapping.readlink(), target)
        self.assertEqual(sorted(str(path.relative_to(self.root)) for path in self.root.rglob("*")), before)
        self.assertFalse((self.prefix / "system.reg").exists())

    def test_dry_run_refuses_missing_executables_without_writing_or_starting_anything(self):
        for relative in ("steam.exe", launcher.CS2_RELATIVE):
            with self.subTest(missing=relative):
                path = self.steam / relative
                content = path.read_bytes()
                path.unlink()
                status, plan, errors = self.run_dry_fixture()
                self.assertEqual(status, 2)
                self.assertIsNone(plan)
                self.assertIn("missing " + relative, errors)
                self.assertFalse(self.lab.exists())
                path.write_bytes(content)

    def test_prefix_validation_rejects_traversal_and_other_path_syntax(self):
        for value in ("../steam", "steam/foo", "steam\\foo", "-steam", "steam--test", "steam_1", "", "stéam"):
            with self.subTest(prefix=value), self.assertRaises(argparse.ArgumentTypeError):
                launcher.prefix_name(value)
        self.assertEqual(launcher.prefix_name("codex-native-cs2"), "codex-native-cs2")

    def test_symlink_prefix_is_refused(self):
        self.prefix.parent.mkdir(parents=True)
        other = self.root / "other prefix"
        other.mkdir()
        self.prefix.symlink_to(other, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "symlink"):
            launcher.validate_paths(self.lab, "smoke-test", self.steam)

    def test_install_must_contain_steam_and_cs2(self):
        for relative in ("steam.exe", launcher.CS2_RELATIVE):
            with self.subTest(missing=relative):
                path = self.steam / relative
                content = path.read_bytes()
                path.unlink()
                with self.assertRaisesRegex(ValueError, "missing"):
                    launcher.validate_paths(self.lab, "smoke-test", self.steam)
                path.write_bytes(content)

    def test_filesystem_root_cannot_be_used_as_a_steam_installation(self):
        with self.assertRaisesRegex(ValueError, "filesystem root"):
            launcher.validate_paths(self.lab, "smoke-test", Path("/"))

    def test_mapping_creates_short_drive_and_reuses_only_exact_target(self):
        mapping = launcher.map_steam_drive(self.prefix, self.steam)
        self.assertTrue(mapping.is_symlink())
        self.assertEqual(mapping.resolve(), self.steam.parent)
        identity = mapping.lstat().st_ino
        self.assertEqual(launcher.map_steam_drive(self.prefix, self.steam), mapping)
        self.assertEqual(mapping.lstat().st_ino, identity)

    def test_mapping_collision_is_never_overwritten(self):
        devices = self.prefix / "dosdevices"
        devices.mkdir(parents=True)
        other = self.root / "other installation"
        other.mkdir()
        mapping = devices / "s:"
        mapping.symlink_to(other)
        with self.assertRaisesRegex(ValueError, "another directory"):
            launcher.map_steam_drive(self.prefix, self.steam)
        self.assertEqual(mapping.resolve(), other)
        mapping.unlink()
        mapping.write_bytes(b"existing non-symlink entry")
        with self.assertRaisesRegex(ValueError, "overwrite"):
            launcher.map_steam_drive(self.prefix, self.steam)
        self.assertEqual(mapping.read_bytes(), b"existing non-symlink entry")

    def test_collision_is_refused_before_any_runtime_command(self):
        launcher.map_steam_drive(self.prefix, self.root / "different parent/Steam")
        with patch.object(launcher, "lab_root", return_value=self.lab), \
             patch.object(launcher, "call_runner") as call, redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as error:
                launcher.main(["--steam-dir", str(self.steam), "--prefix", "smoke-test"])
        self.assertEqual(error.exception.code, 2)
        call.assert_not_called()

    def test_old_steam_root_mapping_is_refused_without_retargeting(self):
        devices = self.prefix / "dosdevices"
        devices.mkdir(parents=True)
        mapping = devices / "s:"
        mapping.symlink_to(self.steam, target_is_directory=True)
        identity = mapping.lstat().st_ino
        with self.assertRaisesRegex(ValueError, "another directory"):
            launcher.map_steam_drive(self.prefix, self.steam)
        self.assertEqual(mapping.resolve(), self.steam)
        self.assertEqual(mapping.lstat().st_ino, identity)

    def test_new_prefix_bootstraps_and_launches_the_real_short_steam_path(self):
        status, calls, native_calls = self.run_fixture()
        self.assertEqual(status, 0)
        self.assertIn("wineboot", calls[0][0])
        self.assertIn("--install-fex", calls[1][0])
        command = calls[2][0]
        self.assertIn("--keep-server", command)
        self.assertIn(str(self.lab / "stage/dxmt"), command)
        self.assertIn(launcher.DLL_OVERRIDES, command)
        short_directory = "S:\\" + self.steam.name
        self.assertEqual(command[command.index("start"):],
                         ["start", "/wait", "/d", short_directory, short_directory + "\\steam.exe",
                          "-applaunch", "730", *launcher.DEFAULT_GAME_ARGS])
        # Paths containing spaces stay whole argv entries; the runner/Wine handles quoting.
        self.assertEqual(command[command.index("/d") + 1], "S:\\original Steam with spaces")
        self.assertEqual(command[command.index("/d") + 2], "S:\\original Steam with spaces\\steam.exe")
        self.assertEqual([command[-1] for command, _ in native_calls], ["-w", "-k", "-w"])
        self.assertFalse(any("cmd" in command for command, _ in calls))

    def test_existing_prefix_skips_wineboot_and_preserves_custom_game_arguments(self):
        status, calls, _ = self.run_fixture(booted=True, game_args=("-console", "-w", "1920"))
        self.assertEqual(status, 0)
        self.assertFalse(any("wineboot" in command for command, _ in calls))
        command = next(command for command, _ in calls if "start" in command)
        self.assertEqual(command[command.index("730") + 1:], ["-console", "-w", "1920"])

    def test_steam_diagnostic_arguments_do_not_become_game_arguments(self):
        flags = ("-cef-disable-browser-underlays", "literal argument with spaces")
        status, calls, _ = self.run_fixture(booted=True, software_browser=True,
                                           steam_args=flags, game_args=("-console",))
        self.assertEqual(status, 0)
        command = next(command for command, _ in calls if "start" in command)
        start = command.index("-applaunch")
        self.assertEqual(command[start - 2:start], list(flags))
        self.assertEqual(command[start:], ["-applaunch", "730", "-console"])

    def test_timeout_and_failed_launch_both_stop_the_isolated_server(self):
        for launch_exit, timed_out, expected in ((17, False, 17), (0, True, 124)):
            with self.subTest(exit=launch_exit, timeout=timed_out):
                status, calls, native_calls = self.run_fixture(launch_exit=launch_exit, wait_timeout=timed_out)
                self.assertEqual(status, expected)
                self.assertFalse(any("cmd" in command for command, _ in calls))
                self.assertEqual([command[-1] for command, _ in native_calls[-2:]], ["-k", "-w"])

    def test_bootstrap_failure_is_propagated_and_cleaned_up(self):
        status, calls, native_calls = self.run_fixture(bootstrap_exit=9)
        self.assertEqual(status, 9)
        self.assertFalse(any("--install-fex" in command or "start" in command for command, _ in calls))
        self.assertEqual([command[-1] for command, _ in native_calls], ["-k", "-w"])

    def test_cleanup_failure_cannot_report_a_successful_session(self):
        status, _, native_calls = self.run_fixture(cleanup_exit=6)
        self.assertEqual(status, 6)
        self.assertEqual(native_calls[-1][0][-1], "-w")

    def test_absent_kill_target_is_success_only_after_completed_wait(self):
        self.assertEqual(self.run_fixture(cleanup_exit=1)[0], 0)
        self.assertEqual(self.run_fixture(cleanup_exit=1, cleanup_wait_exit=9)[0], 9)

    def test_prefix_descendant_symlink_is_refused_before_launch(self):
        self.prefix.mkdir(parents=True)
        outside = self.root / "outside"
        outside.mkdir()
        (self.prefix / "drive_c").symlink_to(outside, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "symlink"):
            launcher.validate_paths(self.lab, "smoke-test", self.steam)

    def test_interrupted_forwarded_wait_still_cleans_up_the_prefix(self):
        status, calls, native_calls = self.run_fixture(wait_interrupt=True)
        self.assertEqual(status, 143)
        self.assertFalse(any("cmd" in command for command, _ in calls))
        self.assertEqual([command[-1] for command, _ in native_calls], ["-w", "-k", "-w"])

    def test_software_browser_flags_apply_to_steam_and_keep_game_dxmt(self):
        status, calls, _ = self.run_fixture(software_browser=True)
        self.assertEqual(status, 0)
        command = next(command for command, _ in calls if "start" in command)
        game_boundary = command.index("-applaunch")
        self.assertEqual(command[game_boundary - 2:game_boundary], ["-cef-disable-gpu", "-cef-disable-gpu-compositing"])
        self.assertNotIn("-cef-disable-gpu", command[game_boundary:])
        self.assertIn(launcher.DLL_OVERRIDES, command)
        self.assertIn(str(self.lab / "stage/dxmt"), command)


class RunnerSignalTests(unittest.TestCase):
    def test_system_exit_while_waiting_kills_and_reaps_the_owned_wait_helper(self):
        process = Mock(pid=12345)
        process.wait.side_effect = [SystemExit(143), 0]
        environment = {"WINEPREFIX": "/synthetic/isolated-prefix"}
        with patch.object(launcher.subprocess, "Popen", return_value=process) as spawn, \
             patch.object(launcher.os, "killpg") as kill_group:
            with self.assertRaises(SystemExit) as error:
                launcher.call_runner(["synthetic-wineserver", "-w"], 12, env=environment)
        self.assertEqual(error.exception.code, 143)
        spawn.assert_called_once_with(["synthetic-wineserver", "-w"], start_new_session=True, env=environment)
        kill_group.assert_called_once_with(process.pid, signal.SIGKILL)
        self.assertEqual(process.wait.call_args_list, [unittest.mock.call(timeout=12), unittest.mock.call()])

    def test_interruption_during_spawn_reaps_the_registered_runner(self):
        for signum in (signal.SIGINT, signal.SIGTERM):
            with self.subTest(signal=signum):
                original = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM)}
                process = Mock(pid=12345)
                def spawn(*args, **kwargs):
                    os.kill(os.getpid(), signum)
                    return process
                with patch.object(launcher.subprocess, "Popen", side_effect=spawn), \
                     patch.object(launcher.os, "killpg") as kill_group:
                    with self.assertRaises(SystemExit) as error:
                        launcher.call_runner(["synthetic-runner"], 10)
                self.assertEqual(error.exception.code, 128 + signum)
                kill_group.assert_called_once_with(process.pid, signal.SIGKILL)
                process.wait.assert_called_once_with()
                self.assertEqual({sig: signal.getsignal(sig) for sig in original}, original)

    def test_cleanup_keeps_ignored_interruptions_ignored(self):
        process = Mock(pid=12345)
        process.wait.return_value = 0
        def spawn(*args, **kwargs):
            os.kill(os.getpid(), signal.SIGINT)
            os.kill(os.getpid(), signal.SIGTERM)
            return process
        with launcher.signal_handlers(signal.SIG_IGN), \
             patch.object(launcher.subprocess, "Popen", side_effect=spawn), \
             patch.object(launcher.os, "killpg") as kill_group:
            self.assertEqual(launcher.call_runner(["synthetic-cleanup"], 10), 0)
        kill_group.assert_not_called()
        process.wait.assert_called_once_with(timeout=10)

    def test_interruption_after_spawn_handlers_restore_also_reaps_runner(self):
        process = Mock(pid=12345)
        real_handlers = launcher.signal_handlers
        @contextmanager
        def interrupt_after_restore(handler):
            with real_handlers(handler):
                yield
            raise SystemExit(143)
        with patch.object(launcher, "signal_handlers", interrupt_after_restore), \
             patch.object(launcher.subprocess, "Popen", return_value=process), \
             patch.object(launcher.os, "killpg") as kill_group:
            with self.assertRaises(SystemExit):
                launcher.call_runner(["synthetic-runner"], 10)
        kill_group.assert_called_once_with(process.pid, signal.SIGKILL)
        process.wait.assert_called_once_with()


if __name__ == "__main__":
    unittest.main()

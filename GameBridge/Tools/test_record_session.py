"""Recorder failure-path checks using only temporary settings and mocked launches."""
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import signal
import tempfile
import threading
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("record_session", Path(__file__).with_name("record-session.py"))
recorder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(recorder)
REAL_KILL = os.kill


def process(parent, command, started="original"):
    return {"parent": parent, "command": command, "identity": (started, command)}


class RecorderTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.steam = self.root / "Steam"
        self.video = self.steam / "userdata/123/730/local/cfg/cs2_video.txt"
        self.video.parent.mkdir(parents=True)
        self.original = b'"video.cfg"\n{\n "setting.defaultres" "2560"\n "custom" "keep this"\n}\n'
        self.video.write_bytes(self.original)
        self.video.chmod(0o640)
        self.console = self.steam / "game/console.log"
        self.console.parent.mkdir()
        self.clock = 1000.0
        self.events = []
        self.table = {10: process(1, "/runtime/wine Steam/steam.exe"),
                      999: process(1, "/unrelated/application")}
        self.probes = []
        self.launcher = None
        self.sample_action = lambda: None
        self.ignore_term = False
        self.unstoppable = False
        self.launch_signal = None
        self.original_signal_mask = signal.pthread_sigmask(signal.SIG_BLOCK, [])

        case = self
        class Launcher:
            pid = 20
            def poll(self):
                return None if self.pid in case.table else 0
            def send_signal(self, sig):
                case.events.append(("launcher", sig))
                case.table.pop(self.pid, None)
            def wait(self):
                case.events.append(("launcher reaped", self.pid))
                return 0
        self.launcher_type = Launcher

        class Probe:
            def __init__(self, server):
                self.stop = threading.Event()
                self.rows = []
                self.alive = False
                case.probes.append(self)
            def start(self):
                self.alive = True
            def join(self, timeout):
                case.events.append(("probe joined", self.stop.is_set()))
                self.alive = False
            def is_alive(self):
                return self.alive
        self.probe_type = Probe

    def launch(self, *args, **kwargs):
        self.events.append(("launch", args[0] if args else []))
        self.table.update({20: process(1, "/runtime/wine Steam/steam.exe -applaunch 730", "launch"),
                           30: process(10, r"C:\Steam\game\bin\win64\cs2.exe", "game"),
                           31: process(30, "/runtime/game-child", "child")})
        self.video.write_bytes(b"temporary resolution")
        self.console.write_text("P2P_STUN_ServerList to '127.0.0.1:3478'\n")
        self.launcher = self.launcher_type()
        if self.launch_signal is not None:
            self.assertEqual(signal.pthread_sigmask(signal.SIG_BLOCK, []), self.original_signal_mask,
                             "Spawned children must not inherit blocked recording signals")
            REAL_KILL(os.getpid(), self.launch_signal)
            self.events.append(("returned from signal during spawn", self.launch_signal))
        return self.launcher

    def kill(self, pid, sig):
        self.events.append(("kill", pid, sig))
        self.assertIn(pid, (30, 31), "Recorder must not signal an unrelated process")
        if self.unstoppable or (self.ignore_term and sig == signal.SIGTERM):
            return
        if pid == 30:
            self.video.write_bytes(b"last settings write during game exit")
        self.table.pop(pid, None)

    def sleep(self, seconds):
        self.clock += seconds

    def sample(self, pid):
        self.assertEqual(pid, 30)
        self.sample_action()
        return {"t": 0, **{name + suffix: 0 for name in ("game", "wineserver", "steam_browser")
                          for suffix in ("_cpu", "_rss_mb")}}

    @contextlib.contextmanager
    def fixture(self):
        with contextlib.ExitStack() as stack:
            for name, value in {"DATA": self.root / "data", "STEAM_DIR": self.steam,
                                "TELEMETRY": self.root / "telemetry", "FRAMES": self.root / "frames.log",
                                "GAMES": {"730": {"name": "Fixture game", "exe": "cs2.exe",
                                                 "console": self.console, "args": []}}}.items():
                stack.enter_context(patch.object(recorder, name, value))
            stack.enter_context(patch.object(recorder, "process_snapshot", side_effect=lambda: dict(self.table)))
            stack.enter_context(patch.object(recorder, "ensure_steam", return_value=({"launcher_pid": 10}, False)))
            stack.enter_context(patch.object(recorder, "pids", return_value=[]))
            stack.enter_context(patch.object(recorder.subprocess, "Popen", side_effect=self.launch))
            stack.enter_context(patch.object(recorder.subprocess, "run", side_effect=AssertionError("Unexpected real command")))
            stack.enter_context(patch.object(recorder.os, "kill", side_effect=self.kill))
            stack.enter_context(patch.object(recorder, "NetProbe", self.probe_type))
            stack.enter_context(patch.object(recorder, "sample_processes", side_effect=self.sample))
            stack.enter_context(patch.object(recorder, "sample_system", return_value={"t": 0, "cpu_speed_limit": None,
                                      "memory_free_pct": None, "default_interface": None}))
            stack.enter_context(patch.object(recorder, "wait_for_console", return_value=True))
            stack.enter_context(patch.object(recorder.time, "monotonic", side_effect=lambda: self.clock))
            stack.enter_context(patch.object(recorder.time, "sleep", side_effect=self.sleep))
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            yield

    def run_recording(self, extra=()):
        with self.fixture():
            recorder.main(["--bots", "de_dust2", "--resolution", "1920x1200", *extra])

    def assert_clean(self):
        self.assertEqual(self.video.read_bytes(), self.original)
        self.assertEqual(self.video.stat().st_mode & 0o777, 0o640)
        self.assertEqual(set(self.table), {10, 999})
        self.assertEqual(self.launcher.poll(), 0)
        self.assertIn(("launcher reaped", 20), self.events)
        for probe in self.probes:
            self.assertTrue(probe.stop.is_set())
            self.assertFalse(probe.is_alive())
        self.assertFalse(list(self.video.parent.glob(".record-session-*")))

    def test_sampling_exception_stops_owned_game_before_restoring(self):
        def fail():
            raise RuntimeError("sampling failed")
        self.sample_action = fail
        with self.assertRaisesRegex(RuntimeError, "sampling failed"):
            self.run_recording()
        self.assert_clean()
        self.assertIn(("probe joined", True), self.events)

    def test_ctrl_c_restores_video_and_previous_signal_handlers(self):
        previous = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM)}
        self.sample_action = lambda: REAL_KILL(os.getpid(), signal.SIGINT)
        with self.assertRaises(KeyboardInterrupt):
            self.run_recording()
        self.assert_clean()
        self.assertEqual({sig: signal.getsignal(sig) for sig in previous}, previous)

    def test_sigterm_uses_the_same_cleanup_path(self):
        self.sample_action = lambda: REAL_KILL(os.getpid(), signal.SIGTERM)
        with self.assertRaises(SystemExit) as raised:
            self.run_recording()
        self.assertEqual(raised.exception.code, 128 + signal.SIGTERM)
        self.assert_clean()

    def assert_spawn_interruption_cleanup(self, signum, exception):
        previous = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM)}
        self.launch_signal = signum
        with self.assertRaises(exception) as raised:
            self.run_recording()
        if exception is SystemExit:
            self.assertEqual(raised.exception.code, 128 + signum)
        self.assertIn(("returned from signal during spawn", signum), self.events)
        self.assertEqual({sig: signal.getsignal(sig) for sig in previous}, previous)
        self.assertEqual(signal.pthread_sigmask(signal.SIG_BLOCK, []), self.original_signal_mask)
        self.assert_clean()

    def test_sigint_between_child_creation_and_popen_return_is_deferred(self):
        self.assert_spawn_interruption_cleanup(signal.SIGINT, KeyboardInterrupt)

    def test_sigterm_between_child_creation_and_popen_return_is_deferred(self):
        self.assert_spawn_interruption_cleanup(signal.SIGTERM, SystemExit)

    def test_total_time_limit_stops_game_and_reports_the_reason(self):
        self.run_recording(["--max-minutes", "0"])
        self.assert_clean()
        report = json.loads(next((self.root / "data/sessions").glob("*/report.json")).read_text())
        self.assertEqual(report["session"]["ended_by"], "time limit")

    def test_bot_time_limit_forces_only_owned_game_if_term_is_ignored(self):
        self.ignore_term = True
        self.run_recording(["--minutes", "0"])
        self.assert_clean()
        self.assertIn(("kill", 30, signal.SIGKILL), self.events)

    def test_map_load_wait_is_bounded_by_total_time_limit(self):
        def wait_until_deadline(path, pattern, after, timeout, running):
            self.assertLessEqual(timeout, 60)
            self.assertTrue(running())
            self.sleep(timeout)
            return False
        with self.fixture(), patch.object(recorder, "wait_for_console", side_effect=wait_until_deadline):
            recorder.main(["--bots", "de_dust2", "--resolution", "1920x1200", "--max-minutes", "1"])
        self.assert_clean()
        report = json.loads(next((self.root / "data/sessions").glob("*/report.json")).read_text())
        self.assertEqual(report["session"]["ended_by"], "time limit")

    def test_natural_game_exit_restores_video_and_stops_leftover_owned_child(self):
        def close_naturally():
            self.video.write_bytes(b"game saved settings on natural exit")
            self.table.pop(30)
        self.sample_action = close_naturally
        self.run_recording()
        self.assert_clean()
        self.assertNotIn(("kill", 30, signal.SIGTERM), self.events)
        self.assertIn(("kill", 31, signal.SIGTERM), self.events)

    def test_startup_failure_after_spawn_still_cleans_up(self):
        with self.fixture():
            # The first clock read fails after launch; later reads permit cleanup to finish.
            calls = [0]
            def fail_once():
                calls[0] += 1
                if calls[0] == 1:
                    raise RuntimeError("startup failed")
                return self.clock
            with patch.object(recorder.time, "monotonic", side_effect=fail_once), self.assertRaisesRegex(RuntimeError, "startup failed"):
                recorder.main(["--bots", "de_dust2", "--resolution", "1920x1200"])
        self.assert_clean()

    def test_new_config_for_existing_account_is_removed(self):
        self.video.unlink()
        self.run_recording(["--minutes", "0"])
        self.assertFalse(self.video.exists())
        self.assertEqual(set(self.table), {10, 999})

    def test_failed_stop_keeps_recovery_backup_and_does_not_restore_live_config(self):
        self.unstoppable = True
        with self.assertRaisesRegex(RuntimeError, "did not stop"):
            self.run_recording(["--minutes", "0"])
        self.assertEqual(self.video.read_bytes(), b"temporary resolution")
        backup = next((self.root / "data/sessions").glob("*/video-settings-backup.json"))
        self.assertEqual(json.loads(backup.read_text())[0]["path"], str(self.video))
        self.assertTrue(self.probes[0].stop.is_set())

    def test_pid_reuse_and_unrelated_game_are_never_signalled(self):
        with self.fixture():
            out = self.root / "out"
            out.mkdir()
            cleanup = recorder.RecordingCleanup("cs2.exe", 10, out)
            cleanup.launched(self.launch())
            self.assertEqual(cleanup.discover_game(), 30)
            # This different process inherited the old PID; a second game has no ancestry in our launch.
            self.table[30] = process(1, "/other/application", "reused")
            self.table[40] = process(1, r"C:\Other\cs2.exe", "other game")
            self.assertFalse(cleanup.game_running())
            cleanup.finish()
        self.assertEqual(set(self.table), {10, 30, 40, 999})
        self.assertNotIn(("kill", 30, signal.SIGTERM), self.events)

    def test_unrelated_live_game_defers_settings_restore_without_stopping_it(self):
        with self.fixture():
            out = self.root / "out"
            out.mkdir()
            cleanup = recorder.RecordingCleanup("cs2.exe", 10, out)
            cleanup.backup_video()
            cleanup.launched(self.launch())
            cleanup.discover_game()
            self.table[40] = process(1, r"C:\Other\cs2.exe", "other game")
            with self.assertRaisesRegex(RuntimeError, "Another game process"):
                cleanup.finish()
        self.assertEqual(set(self.table), {10, 40, 999})
        self.assertEqual(self.video.read_bytes(), b"last settings write during game exit")
        self.assertTrue((out / "video-settings-backup.json").exists())


class ProbeTests(unittest.TestCase):
    def test_unrelated_datagrams_cannot_extend_a_probe_past_its_deadline(self):
        probe = recorder.NetProbe(("127.0.0.1", 3478))
        clock = [0]
        def monotonic():
            clock[0] += 0.2
            return clock[0]
        class Socket:
            receives = 0
            sends = 0
            closed = False
            def __enter__(self):
                return self
            def __exit__(self, *args):
                self.closed = True
            def sendto(self, *args):
                self.sends += 1
                if self.sends == 2:
                    probe.stop.set()
            def settimeout(self, seconds):
                pass
            def recvfrom(self, *args):
                self.receives += 1
                if self.receives > 5:
                    raise AssertionError("Unrelated packets prevented a probe deadline")
                return b"unrelated datagram", ("127.0.0.1", 9999)
        sock = Socket()
        with patch.object(recorder.socket, "socket", return_value=sock), patch.object(recorder.time, "monotonic", side_effect=monotonic):
            probe.run()
        self.assertEqual(sock.sends, 2)
        self.assertTrue(sock.closed)

    def test_stopping_probe_joins_thread_and_closes_socket(self):
        probe = recorder.NetProbe(("127.0.0.1", 3478))
        closed = threading.Event()
        class Socket:
            def __enter__(self):
                return self
            def __exit__(self, *args):
                closed.set()
            def sendto(self, *args):
                pass
            def settimeout(self, seconds):
                pass
            def recvfrom(self, *args):
                probe.stop.set()
                return b"unrelated datagram", ("127.0.0.1", 9999)
        with patch.object(recorder.socket, "socket", return_value=Socket()):
            probe.start()
            probe.join(timeout=3)
        self.assertFalse(probe.is_alive())
        self.assertTrue(closed.is_set())


if __name__ == "__main__":
    unittest.main()

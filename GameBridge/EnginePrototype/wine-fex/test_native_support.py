"""Lifecycle classification and interruption tests with synthetic processes only."""

from pathlib import Path
import signal
import os
import subprocess
import unittest
from unittest.mock import Mock, patch

from native_support import signal_handlers, stop_prefix
from process_group import run_bounded


class NativeSupportTests(unittest.TestCase):
    def test_absent_server_requires_successful_wait(self):
        for wait_exit, stopped in ((0, True), (9, False)):
            calls = []
            def run(command, **kwargs):
                calls.append(command)
                return subprocess.CompletedProcess(command, 1 if command[-1] == "-k" else wait_exit)
            result = stop_prefix(Path("/synthetic/server"), Path("/synthetic/prefix"), run)
            self.assertEqual(result["stopped"], stopped)
            self.assertEqual([command[-1] for command in calls], ["-k", "-w"])

    def test_system_exit_kills_and_reaps_whole_owned_process_group(self):
        process = Mock(pid=12345)
        process.communicate.side_effect = [SystemExit(143), (None, None)]
        with patch("process_group.subprocess.Popen", return_value=process), patch("process_group.os.killpg") as kill:
            with self.assertRaises(SystemExit):
                run_bounded(["synthetic"], timeout=5)
        self.assertEqual(kill.call_args_list[0].args, (12345, signal.SIGTERM))
        self.assertEqual(kill.call_args_list[-1].args, (12345, signal.SIGKILL))
        self.assertEqual(process.communicate.call_count, 2)

    def test_failed_kill_still_performs_a_bounded_wait(self):
        calls = []
        def run(command, **kwargs):
            calls.append(command)
            if command[-1] == "-k":
                raise subprocess.TimeoutExpired(command, kwargs["timeout"])
            return subprocess.CompletedProcess(command, 0)
        result = stop_prefix(Path("/synthetic/server"), Path("/synthetic/prefix"), run)
        self.assertEqual([command[-1] for command in calls], ["-k", "-w"])
        self.assertFalse(result["stopped"])
        self.assertIn("kill_error", result)

    def test_interruption_during_spawn_registers_then_reaps_owned_helper(self):
        process = Mock(pid=12345)
        def spawn(*args, **kwargs):
            os.kill(os.getpid(), signal.SIGTERM)
            return process
        def interrupt(signum, frame):
            raise SystemExit(128 + signum)
        with signal_handlers(interrupt), patch("process_group.subprocess.Popen", side_effect=spawn), \
             patch("process_group.os.killpg") as kill:
            with self.assertRaises(SystemExit):
                run_bounded(["synthetic"], timeout=5)
        self.assertEqual(kill.call_args_list[0].args, (12345, signal.SIGTERM))
        self.assertEqual(kill.call_args_list[-1].args, (12345, signal.SIGKILL))
        process.communicate.assert_called_once_with()


if __name__ == "__main__":
    unittest.main()

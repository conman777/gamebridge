"""Synthetic native runner contracts. Every runtime/process operation is mocked."""

from contextlib import ExitStack, redirect_stderr, redirect_stdout
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


SCRIPT_DIR = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("portable_runner", SCRIPT_DIR / "run-portable.py")
portable = importlib.util.module_from_spec(SPEC)
with patch.object(sys, "path", [str(SCRIPT_DIR), *sys.path]):
    SPEC.loader.exec_module(portable)


class PortableRunnerTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="portable-runner-test-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.lab = self.root / "native lab"
        self.prefix = self.lab / "prefixes/synthetic"

    def files(self):
        for relative in ("build/wine-arm64/loader/wine-16k-standard", "build/wine-arm64/server/wineserver"):
            path = self.lab / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"synthetic native binary")

    def invoke(self, arguments, run=None):
        output, errors = io.StringIO(), io.StringIO()
        with ExitStack() as stack:
            stack.enter_context(patch.object(portable, "lab_root", return_value=self.lab))
            stack.enter_context(patch.object(portable, "validate_lab"))
            runner = stack.enter_context(patch.object(portable, "run_bounded", side_effect=run or AssertionError("unexpected process")))
            stack.enter_context(redirect_stdout(output))
            stack.enter_context(redirect_stderr(errors))
            try:
                status = portable.main(["--prefix", "synthetic", *arguments])
            except SystemExit as error:
                status = error.code
        return status, output.getvalue(), errors.getvalue(), runner

    def test_dry_run_does_not_create_lab_or_invoke_any_process(self):
        status, output, _, runner = self.invoke(["--dry-run", "--install-fex", "--dll-path", str(self.lab / "stage/dxmt")])
        self.assertEqual(status, 0)
        self.assertFalse(self.lab.exists())
        self.assertTrue(json.loads(output)["dry_run"])
        runner.assert_not_called()

    def test_dry_run_preserves_literal_command_and_rejects_invalid_timeout(self):
        literal = "literal $HOME; `command` & text with spaces"
        status, output, _, _ = self.invoke(["--dry-run", "--", "synthetic.exe", literal])
        self.assertEqual(status, 0)
        self.assertEqual(json.loads(output)["command"][-2:], ["synthetic.exe", literal])
        self.assertEqual(self.invoke(["--dry-run", "--timeout", "0", "synthetic.exe"])[0], 2)

    def test_dry_run_refuses_redirected_prefix_directory(self):
        outside = self.root / "outside"
        outside.mkdir()
        self.prefix.mkdir(parents=True)
        (self.prefix / "drive_c").symlink_to(outside, target_is_directory=True)
        status, _, errors, runner = self.invoke(["--dry-run", "synthetic.exe"])
        self.assertEqual(status, 2)
        self.assertIn("symlink", errors)
        runner.assert_not_called()
        self.assertEqual(list(outside.iterdir()), [])

    def test_failed_registration_cleans_up_and_never_starts_requested_command(self):
        self.files()
        (self.prefix / "drive_c/windows/system32").mkdir(parents=True)
        dll = self.lab / "build/fex-arm64ec-16k/Bin/libarm64ecfex.dll"
        dll.parent.mkdir(parents=True)
        dll.write_bytes(b"synthetic FEX")
        (self.lab / "fex-16k-build-result.json").write_text(json.dumps({
            "phase_passed": True, "artifact": {"sha256": hashlib.sha256(dll.read_bytes()).hexdigest()}}))
        calls = []
        def run(command, **kwargs):
            calls.append(command)
            return subprocess.CompletedProcess(command, 7 if "reg" in command else 0)
        status, _, _, _ = self.invoke(["--install-fex", "synthetic.exe"], run)
        self.assertEqual(status, 7)
        self.assertEqual([command[-1] for command in calls[-2:]], ["-k", "-w"])
        self.assertFalse(any("synthetic.exe" in command for command in calls))

    def test_keep_server_does_not_leak_after_timeout_or_interruption(self):
        self.files()
        for failure, expected in ((subprocess.TimeoutExpired("synthetic", 1), 124), (SystemExit(143), 143)):
            with self.subTest(failure=type(failure).__name__):
                calls = []
                def run(command, **kwargs):
                    calls.append(command)
                    if "synthetic.exe" in command:
                        raise failure
                    return subprocess.CompletedProcess(command, 1 if command[-1] == "-k" else 0)
                status, _, _, _ = self.invoke(["--keep-server", "synthetic.exe"], run)
                self.assertEqual(status, expected)
                self.assertEqual([command[-1] for command in calls[-2:]], ["-k", "-w"])

    def test_cleanup_failure_cannot_report_success(self):
        self.files()
        def run(command, **kwargs):
            return subprocess.CompletedProcess(command, 9 if command[-1] == "-w" else 0)
        self.assertEqual(self.invoke(["synthetic.exe"], run)[0], 9)

    def test_unexpected_fex_symlink_is_preserved(self):
        self.files()
        system32 = self.prefix / "drive_c/windows/system32"
        system32.mkdir(parents=True)
        dll = self.lab / "build/fex-arm64ec-16k/Bin/libarm64ecfex.dll"
        dll.parent.mkdir(parents=True)
        dll.write_bytes(b"synthetic FEX")
        (self.lab / "fex-16k-build-result.json").write_text(json.dumps({
            "phase_passed": True, "artifact": {"sha256": hashlib.sha256(dll.read_bytes()).hexdigest()}}))
        other = self.root / "unowned.dll"
        other.write_bytes(b"unowned")
        target = system32 / "libarm64ecfex.dll"
        target.symlink_to(other)
        status, _, _, runner = self.invoke(["--install-fex"])
        self.assertEqual(status, 1)
        self.assertEqual(target.resolve(), other)
        runner.assert_not_called()

    def test_environment_names_are_unique_and_reserved_variables_are_rejected(self):
        for values in (("=value",), ("A=1", "A=2"), ("WINEPREFIX=elsewhere",), ("FEX_OPTION=1",)):
            with self.subTest(values=values), self.assertRaises(ValueError):
                portable.environment_options(values)


if __name__ == "__main__":
    unittest.main()

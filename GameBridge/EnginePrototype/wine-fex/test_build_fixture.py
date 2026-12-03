"""Synthetic fixture build guards and receipts; every compiler call is mocked."""
from contextlib import redirect_stdout
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.dont_write_bytecode = True
SCRIPT_DIR = Path(__file__).resolve().parent
specification = importlib.util.spec_from_file_location("fixture_builder_tests", SCRIPT_DIR / "build-fixture.py")
builder = importlib.util.module_from_spec(specification)
with patch.object(sys, "path", [str(SCRIPT_DIR), *sys.path]):
    specification.loader.exec_module(builder)


def executable_pe():
    data = bytearray(1024)
    data[:2] = b"MZ"
    struct.pack_into("<I", data, 0x3C, 0x80)
    data[0x80:0x84] = b"PE\0\0"
    struct.pack_into("<HHIIIHH", data, 0x84, 0x8664, 1, 0, 0, 0, 240, 2)
    optional = 0x98
    struct.pack_into("<H", data, optional, 0x20B)
    struct.pack_into("<I", data, optional + 16, 0x1000)
    struct.pack_into("<Q", data, optional + 24, 0x140000000)
    struct.pack_into("<II", data, optional + 32, 4096, 512)
    struct.pack_into("<II", data, optional + 56, 8192, 512)
    struct.pack_into("<H", data, optional + 68, 3)
    struct.pack_into("<I", data, optional + 108, 16)
    struct.pack_into("<8sIIIIIIHHI", data, optional + 240,
                     b".text\0\0\0", 16, 0x1000, 512, 512, 0, 0, 0, 0, 0x60000020)
    data[512] = 0xC3
    return bytes(data)


class FixtureBuildTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="gamebridge-fixture-test-")
        self.addCleanup(temporary.cleanup)
        self.base = Path(temporary.name).resolve()
        self.workspace = self.base / "workspace"
        self.workspace.mkdir()
        self.source = self.base / "recipe"
        self.source.mkdir()
        for name in (*builder.SOURCES, *builder.SCRIPT_NAMES):
            data = (SCRIPT_DIR / name).read_bytes() if name == "prepare-native-provider.py" else b"synthetic input\n"
            (self.source / name).write_bytes(data)
        self.compiler = self.base / "compiler/zig"
        self.compiler.parent.mkdir()
        self.compiler.write_bytes(b"synthetic compiler identity\n")
        self.compiler.chmod(0o755)
        headers = self.compiler.parent / "lib/libc/include/any-windows-any"
        headers.mkdir(parents=True)
        for name in builder.HEADER_NAMES:
            (headers / name).write_bytes(b"synthetic header\n")
        self.output = self.workspace / "GameBridge/.build-artifacts/verification/fixture"
        for name, value in (("WORKSPACE", self.workspace), ("SOURCE_DIR", self.source)):
            guard = patch.object(builder, name, value)
            guard.start()
            self.addCleanup(guard.stop)

    def arguments(self):
        return SimpleNamespace(build=True, output_dir=self.output, compiler=self.compiler, timeout=10)

    def receipt(self):
        return json.loads((self.output / "build-result.json").read_text())

    def assert_failed(self, state="failed"):
        receipt = self.receipt()
        self.assertFalse(receipt["build_passed"])
        self.assertEqual(receipt["state"], state)
        self.assertFalse(receipt["runtime_launched"])
        self.assertFalse((self.output / "gamebridge-integration.exe").exists())
        return receipt

    def compiler_call(self, command, **options):
        self.assertEqual(command[:4], [str(self.compiler), "cc", "-target", "x86_64-windows-gnu"])
        self.assertTrue(options["check"])
        self.assertEqual(options["stdin"], subprocess.DEVNULL)
        self.assertEqual(options["timeout"], 10)
        self.assertEqual(Path(options["env"]["TMPDIR"]).parent, self.output)
        self.assertNotIn("WINEPREFIX", options["env"])
        self.assertNotIn("DYLD_INSERT_LIBRARIES", options["env"])
        Path(command[-1]).write_bytes(executable_pe())
        return subprocess.CompletedProcess(command, 0)

    def test_default_plan_does_not_run_a_command_or_create_outputs(self):
        paths_before = sorted(str(path) for path in self.base.rglob("*"))
        output = io.StringIO()
        with patch.object(builder, "run_bounded", side_effect=AssertionError("compiler forbidden")) as run, redirect_stdout(output):
            self.assertEqual(builder.main([]), 0)
        self.assertFalse(json.loads(output.getvalue())["executed"])
        self.assertFalse(self.output.exists())
        self.assertEqual(sorted(str(path) for path in self.base.rglob("*")), paths_before)
        run.assert_not_called()

    def test_output_boundary_and_symlink_escape_are_rejected(self):
        for path in (self.workspace, self.base / "outside", self.workspace / "GameBridge/.build-artifacts",
                     self.output / "../../../../../outside"):
            with self.subTest(path=path), self.assertRaises(ValueError):
                builder.output_path(path)
        artifacts = self.workspace / "GameBridge/.build-artifacts"
        artifacts.parent.mkdir()
        artifacts.symlink_to(self.base)
        with self.assertRaises(ValueError):
            builder.output_path(self.output)

    def test_nonregular_and_symlink_input_identities_are_rejected_without_opening_a_stream(self):
        fifo = self.base / "input-fifo"
        os.mkfifo(fifo)
        with self.assertRaises(ValueError):
            builder.identity(fifo)
        alias = self.base / "source-alias"
        alias.symlink_to(self.source / "integration.c")
        with self.assertRaises(OSError):
            builder.identity(alias)

    def test_existing_output_and_receipt_are_preserved(self):
        self.output.mkdir(parents=True)
        previous = self.output / "build-result.json"
        previous.write_bytes(b"existing receipt")
        with patch.object(builder, "run_bounded", side_effect=AssertionError("compiler forbidden")) as run, self.assertRaises(ValueError):
            builder.FixtureBuild(self.arguments()).execute()
        self.assertEqual(previous.read_bytes(), b"existing receipt")
        run.assert_not_called()

    def test_failed_compiler_preserves_log_and_never_publishes(self):
        def failed(command, **options):
            options["stdout"].write("synthetic compile failure\n")
            raise subprocess.CalledProcessError(7, command)
        before = {name: (self.source / name).read_bytes() for name in builder.SOURCES}
        with patch.object(builder, "run_bounded", side_effect=failed) as run, self.assertRaises(subprocess.CalledProcessError):
            builder.FixtureBuild(self.arguments()).execute()
        self.assertEqual(self.assert_failed()["returncode"], 7)
        self.assertIn("synthetic compile failure", (self.output / "build.log").read_text())
        self.assertEqual({name: (self.source / name).read_bytes() for name in builder.SOURCES}, before)
        self.assertEqual(run.call_count, 1)

    def test_cancelled_compiler_retains_cancelled_receipt(self):
        with patch.object(builder, "run_bounded", side_effect=KeyboardInterrupt), self.assertRaises(KeyboardInterrupt):
            builder.FixtureBuild(self.arguments()).execute()
        self.assertEqual(self.assert_failed("cancelled")["returncode"], 130)

    def test_verified_build_receipt_pins_a_regular_amd64_executable_without_running_it(self):
        hostile = {"WINEPREFIX": "/private/unrelated", "DYLD_INSERT_LIBRARIES": "/private/unrelated.dylib"}
        with patch.dict(os.environ, hostile), patch.object(builder, "run_bounded", side_effect=self.compiler_call) as run:
            builder.FixtureBuild(self.arguments()).execute()
        receipt = self.receipt()
        self.assertEqual(receipt["schema_version"], 1)
        self.assertEqual(receipt["fixture"], "native-combined")
        self.assertTrue(receipt["build_passed"])
        self.assertTrue(receipt["inputs_stable"])
        self.assertEqual(receipt["input_identities_before"], receipt["input_identities_after"])
        self.assertEqual(receipt["machine"], "AMD64")
        self.assertEqual(receipt["format"], "PE32+")
        self.assertFalse(receipt["runtime_launched"])
        self.assertFalse(receipt["fixture_runtime_verified"])
        executable = Path(receipt["path"])
        self.assertEqual(executable.parent, self.output)
        self.assertEqual(receipt["executable"], receipt["path"])
        self.assertEqual(receipt["sha256"], hashlib.sha256(executable.read_bytes()).hexdigest())
        self.assertEqual(receipt["log_sha256"], hashlib.sha256(b"").hexdigest())
        self.assertFalse((self.output / "gamebridge-integration.pending.exe").exists())
        self.assertEqual(set(receipt["sources"]), set(builder.SOURCES))
        self.assertEqual(run.call_count, 1)

    def test_changed_source_or_compiler_identity_refuses_publication(self):
        for input_path in (self.source / "integration.c", self.compiler):
            with self.subTest(changed=input_path):
                output = self.output.with_name(input_path.name + "-changed")
                args = self.arguments()
                args.output_dir = output
                def altered(command, **options):
                    Path(command[-1]).write_bytes(executable_pe())
                    input_path.write_bytes(input_path.read_bytes() + b"changed\n")
                    return subprocess.CompletedProcess(command, 0)
                with patch.object(builder, "run_bounded", side_effect=altered), self.assertRaises(ValueError):
                    builder.FixtureBuild(args).execute()
                receipt = json.loads((output / "build-result.json").read_text())
                self.assertFalse(receipt["build_passed"])
                self.assertFalse(receipt["inputs_stable"])
                self.assertFalse((output / "gamebridge-integration.exe").exists())

    def test_pe_validation_rejects_bad_architecture_dll_entry_and_bounds(self):
        cases = {"wrong-machine": (0x84, "<H", 0xAA64), "pe32": (0x98, "<H", 0x10B),
                 "dll": (0x96, "<H", 0x2002), "empty-entry": (0xA8, "<I", 0),
                 "unmapped-entry": (0xA8, "<I", 0x4000), "invalid-pe-offset": (0x3C, "<I", 2048),
                 "oversized-section-table": (0x86, "<H", 97), "section-file-escape": (0x198, "<I", 2048)}
        for name, (offset, format, value) in cases.items():
            with self.subTest(image=name):
                data = bytearray(executable_pe())
                struct.pack_into(format, data, offset, value)
                image = self.base / (name + ".exe")
                image.write_bytes(data)
                with self.assertRaises(ValueError):
                    builder.pe_identity(image)


if __name__ == "__main__":
    unittest.main()

"""Synthetic native-host build planning and failure tests.

Build commands are always mocked. Nothing in this suite compiles a library,
opens a runtime or game, contacts a server, or touches a user's installation.
"""

from contextlib import nullcontext, redirect_stdout
import importlib.util
import io
import json
from pathlib import Path
import shlex
import subprocess
import sys
import tarfile
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


SCRIPT_DIR = Path(__file__).resolve().parent


def load_builder():
    spec = importlib.util.spec_from_file_location(
        "gamebridge_native_host_build_tests", SCRIPT_DIR / "build-native-host.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    with patch.object(sys, "path", [str(SCRIPT_DIR), *sys.path]):
        spec.loader.exec_module(module)
    return module


builder = load_builder()


class NativeHostBuildTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="gamebridge-host-build-test-")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name).resolve()
        self.workspace = self.temporary / "workspace"
        self.workspace.mkdir()
        self.input_lab = self.temporary / "input-lab"
        self.input_lab.mkdir()
        self.output = self.workspace / "GameBridge/.build-artifacts/native-host"
        workspace_patch = patch.object(builder, "WORKSPACE", self.workspace)
        workspace_patch.start()
        self.addCleanup(workspace_patch.stop)

    def arguments(self, **changes):
        values = {"build": True, "input_lab": self.input_lab,
                  "output_dir": self.output, "workers": 2}
        values.update(changes)
        return SimpleNamespace(**values)

    def tree(self):
        return {str(path.relative_to(self.temporary)): path.read_bytes()
                for path in self.temporary.rglob("*") if path.is_file()}

    def test_default_invocation_only_prints_a_plan_and_never_runs_a_command(self):
        marker = self.workspace / "existing-work"
        marker.write_bytes(b"untouched")
        before_files = self.tree()
        before_paths = sorted(str(path.relative_to(self.temporary))
                              for path in self.temporary.rglob("*"))
        stdout = io.StringIO()
        with patch.object(builder, "run_bounded", side_effect=AssertionError("process forbidden")) as run, \
             redirect_stdout(stdout):
            result = builder.main([])

        self.assertEqual(result, 0)
        specification = json.loads(stdout.getvalue())
        self.assertEqual(specification["recipe"], "build-native-host")
        for key in ("executed", "launchesRuntime", "launchesSteamOrGames", "downloads", "runtimeAccepted"):
            self.assertFalse(specification[key], key)
        run.assert_not_called()
        self.assertEqual(self.tree(), before_files)
        self.assertEqual(sorted(str(path.relative_to(self.temporary))
                                for path in self.temporary.rglob("*")), before_paths)
        self.assertFalse(self.output.exists())

    def test_output_directory_must_be_normalized_dedicated_and_space_free(self):
        self.assertEqual(builder.output_path(self.output), self.output)
        self.assertEqual(builder.output_path(self.output / "../other"), self.output.parent / "other")
        invalid = [
            self.temporary / "outside",
            self.workspace,
            self.workspace / "GameBridge/.build-artifacts",
            self.workspace / "GameBridge/.build-artifacts/native host",
            self.output / "../../unowned",
        ]
        for path in invalid:
            with self.subTest(path=path), self.assertRaises(ValueError):
                builder.output_path(path)
        self.assertFalse(self.output.parent.exists())

    def test_output_directory_cannot_follow_a_symlink_outside_the_workspace(self):
        outside = self.temporary / "outside"
        outside.mkdir()
        artifacts = self.workspace / "GameBridge/.build-artifacts"
        artifacts.parent.mkdir()
        artifacts.symlink_to(outside, target_is_directory=True)
        marker = outside / "existing"
        marker.write_bytes(b"unrelated work")
        with self.assertRaises(ValueError):
            builder.output_path(artifacts / "native-host")
        self.assertEqual(marker.read_bytes(), b"unrelated work")
        self.assertEqual(list(outside.iterdir()), [marker])

    def test_compiler_and_linker_use_the_same_arm64_sdk_and_deployment_target(self):
        host = builder.HostBuild(self.arguments())
        (host.root / "tools").mkdir(parents=True)
        sdk = self.temporary / "MacOSX.sdk"
        sdk.mkdir()
        hostile = {"CFLAGS": "-arch x86_64", "CXXFLAGS": "-arch x86_64",
                   "LDFLAGS": "-mmacosx-version-min=11.0", "CPATH": "/unrelated/include",
                   "LIBRARY_PATH": "/unrelated/lib", "DYLD_INSERT_LIBRARIES": "/unrelated/hook",
                   "lt_cv_sys_max_cmd_len": ""}
        with patch.dict(builder.os.environ, hostile, clear=True):
            environment = host.environment(sdk)

        for key in ("CFLAGS", "CXXFLAGS", "CPPFLAGS", "CCASFLAGS", "LDFLAGS"):
            with self.subTest(variable=key):
                self.assertIn("-arch arm64", environment[key])
                self.assertIn(f"-isysroot {sdk}", environment[key])
                self.assertIn("-mmacosx-version-min=14.0", environment[key])
                self.assertNotIn("x86_64", environment[key])
        for key in ("CPATH", "LIBRARY_PATH", "DYLD_INSERT_LIBRARIES"):
            self.assertNotIn(key, environment)
        # GMP invokes $CCAS directly for feature checks; these invocations must
        # compile an assembly object rather than attempt to link an executable.
        self.assertEqual(shlex.split(environment["CCAS"]), [str(host.root / "tools/clang"), "-c"])
        # A sandbox-denied kern.argmax query must not produce empty libtool limits.
        self.assertGreater(int(environment["lt_cv_sys_max_cmd_len"]), 0)
        self.assertLessEqual(int(environment["lt_cv_sys_max_cmd_len"]), 65536)

    def test_hostile_archive_members_are_rejected_before_any_extraction(self):
        expected_root = "pinned-source"
        external = self.temporary / "external-marker"
        external.write_bytes(b"unrelated data")
        cases = [
            ("symlink", f"{expected_root}/link", tarfile.SYMTYPE, "../external-marker"),
            ("hardlink", f"{expected_root}/link", tarfile.LNKTYPE, str(external)),
            ("absolute", str(self.temporary / "escaped-file"), tarfile.REGTYPE, ""),
            ("traversal", f"{expected_root}/../escaped-file", tarfile.REGTYPE, ""),
            ("special", f"{expected_root}/device", tarfile.CHRTYPE, ""),
            ("duplicate", f"{expected_root}/fresh-file", tarfile.REGTYPE, ""),
            ("wrong-root", "different-source/file", tarfile.REGTYPE, ""),
        ]
        for label, name, kind, link in cases:
            with self.subTest(member=label):
                destination = self.temporary / "extract" / label
                marker = destination / expected_root / "existing-marker"
                marker.parent.mkdir(parents=True)
                marker.write_bytes(b"existing extraction is preserved")
                archive = self.temporary / f"{label}.tar"
                with tarfile.open(archive, "w") as bundle:
                    valid = tarfile.TarInfo(f"{expected_root}/fresh-file")
                    valid.size = 4
                    bundle.addfile(valid, io.BytesIO(b"data"))
                    hostile = tarfile.TarInfo(name)
                    hostile.type = kind
                    hostile.linkname = link
                    if hostile.isfile():
                        hostile.size = 4
                        bundle.addfile(hostile, io.BytesIO(b"evil"))
                    else:
                        bundle.addfile(hostile)

                with self.assertRaises(ValueError):
                    builder.extract_archive(archive, destination, expected_root)
                self.assertEqual(marker.read_bytes(), b"existing extraction is preserved")
                self.assertEqual(list(marker.parent.iterdir()), [marker])
                self.assertFalse((destination / "escaped-file").exists())
                self.assertFalse((self.temporary / "escaped-file").exists())
                self.assertEqual(external.read_bytes(), b"unrelated data")

    def test_existing_output_tree_is_preserved_without_a_command_or_receipt_write(self):
        host = builder.HostBuild(self.arguments())
        self.output.mkdir(parents=True)
        (self.output / "build-state.json").write_bytes(b"existing receipt")
        (self.output / "unrelated-product").write_bytes(b"existing product")
        before = self.tree()
        with patch.object(builder, "run_bounded", side_effect=AssertionError("process forbidden")) as run, \
             patch.object(builder, "signal_handlers", return_value=nullcontext()), \
             self.assertRaises(ValueError):
            host.execute()

        run.assert_not_called()
        self.assertFalse(host.owns_output)
        self.assertEqual(self.tree(), before)

    def run_failed_configure(self, error):
        host = builder.HostBuild(self.arguments())
        sdk = self.temporary / "MacOSX.sdk"
        sdk.mkdir()
        original = self.input_lab / "original-marker"
        original.write_bytes(b"read-only input")
        commands = []

        def snapshot():
            # Simulate verified snapshots, without real archives or processes.
            host.root.parent.mkdir(parents=True, exist_ok=True)
            host.root.mkdir()
            host.owns_output = True
            for name in ("sources", "build", "stage/host", "logs", "archives", "tmp", "modules", "tools"):
                (host.root / name).mkdir(parents=True, exist_ok=True)
            for library in builder.LIBRARIES:
                source = host.root / "sources" / library["name"]
                source.mkdir()
                (source / "configure").write_text("synthetic configure; never executed\n")
            host.record()

        def run(command, **options):
            commands.append(command)
            if command[0] == "/usr/bin/xcrun":
                return subprocess.CompletedProcess(command, 0, stdout=str(sdk) + "\n", stderr="")
            if Path(command[0]).name == "configure":
                self.assertTrue(Path(command[0]).is_relative_to(host.root / "sources"))
                if error == "nonzero":
                    raise subprocess.CalledProcessError(7, command)
                raise error
            raise AssertionError("Unexpected build command: " + repr(command))

        with patch.object(host, "snapshot", side_effect=snapshot), \
             patch.object(builder, "run_bounded", side_effect=run), \
             patch.object(host, "inspect_products", side_effect=AssertionError("inspection after failure")) as inspect, \
             patch.object(builder, "signal_handlers", return_value=nullcontext()), \
             redirect_stdout(io.StringIO()):
            expected = subprocess.CalledProcessError if error == "nonzero" else type(error)
            with self.assertRaises(expected):
                host.execute()

        inspect.assert_not_called()
        self.assertEqual(original.read_bytes(), b"read-only input")
        self.assertEqual(len(commands), 2)
        self.assertEqual(Path(commands[-1][0]).name, "configure")
        self.assertTrue((host.root / "logs").is_dir())
        return json.loads((host.root / "build-state.json").read_text())

    def test_configure_failure_stops_before_make_and_preserves_a_failed_receipt(self):
        receipt = self.run_failed_configure("nonzero")
        self.assertEqual(receipt["recipe"], "build-native-host")
        self.assertEqual(receipt["state"], "failed")
        self.assertFalse(receipt["complete"])
        self.assertIsNone(receipt["activePhase"])
        self.assertEqual(receipt["steps"][-1]["state"], "failed")
        self.assertEqual(receipt["steps"][-1]["exitCode"], 7)
        self.assertIn("finishedAtUTC", receipt)

    def test_interruption_preserves_a_cancelled_receipt_and_never_continues_building(self):
        receipt = self.run_failed_configure(KeyboardInterrupt())
        self.assertEqual(receipt["state"], "cancelled")
        self.assertFalse(receipt["complete"])
        self.assertIsNone(receipt["activePhase"])
        self.assertEqual(receipt["steps"][-1]["state"], "cancelled")
        self.assertIn("finishedAtUTC", receipt)


if __name__ == "__main__":
    unittest.main()

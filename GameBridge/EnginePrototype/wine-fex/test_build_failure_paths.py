"""Offline build receipts and artifact publication; no compiler or runtime access."""

from contextlib import ExitStack, redirect_stdout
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


def load_builder(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), SCRIPT_DIR / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    with patch.object(sys, "path", [str(SCRIPT_DIR), *sys.path]):
        spec.loader.exec_module(module)
    return module


BUILDERS = ((load_builder("build-dxmt"), "dxmt", "aarch64-unix/winemetal.so"),
            (load_builder("build-llvm"), "llvm15", "lib/libLLVMCore.a"))
DXMT_DLLS = tuple(f"aarch64-windows/{name}.dll" for name in ("d3d11", "dxgi", "d3d10core", "winemetal"))


class BuildFailureTests(unittest.TestCase):
    def run_build(self, builder, kind, product, *, failed_step=None, failure=None,
                  install_product=False, postprocess_failure=False, missing_dll=None,
                  architecture="arm64", publication_failure=False, rename_failure=False):
        with tempfile.TemporaryDirectory(prefix="gamebridge-build-test-") as folder:
            root = Path(folder).resolve() / "project"
            home = Path(folder).resolve() / "home"
            lab = root / "work/gamebridge-wine-fex"
            stage = lab / "stage" / kind
            old_product = stage / product
            old_product.parent.mkdir(parents=True)
            old_product.write_bytes(b"old artifact")
            (stage / "previous-stage-marker").write_bytes(b"previous stage")
            if kind == "dxmt":
                for name in DXMT_DLLS:
                    path = stage / name
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(b"old DLL")
            previous_files = {str(path.relative_to(stage)): path.read_bytes()
                              for path in stage.rglob("*") if path.is_file()}
            llvm_core = lab / "stage/llvm15/lib/libLLVMCore.a"
            llvm_core.parent.mkdir(parents=True, exist_ok=True)
            if not llvm_core.exists():
                llvm_core.write_bytes(b"LLVM prerequisite")
            calls = []
            postprocessed = []
            installed_paths = []

            def run(command, **kwargs):
                index = len(calls)
                calls.append(command)
                if index == 2 and install_product:
                    installed_stage = Path(kwargs["env"]["DESTDIR"]) / stage.relative_to(stage.anchor)
                    fresh = installed_stage / product
                    fresh.parent.mkdir(parents=True)
                    fresh.write_bytes(b"fresh artifact")
                    installed_paths.append(fresh)
                    if kind == "dxmt":
                        for name in DXMT_DLLS:
                            if name != missing_dll:
                                path = installed_stage / name
                                path.parent.mkdir(parents=True, exist_ok=True)
                                path.write_bytes(b"fresh DLL")
                if index == failed_step:
                    if isinstance(failure, BaseException):
                        raise failure
                    return subprocess.CompletedProcess(command, failure)
                return subprocess.CompletedProcess(command, 0)

            def postprocess(command, **kwargs):
                postprocessed.append(command)
                self.assertEqual(Path(command[-1]).read_bytes(), b"fresh artifact")
                self.assertNotEqual(Path(command[-1]), old_product)
                if postprocess_failure:
                    raise subprocess.CalledProcessError(9, command)
                return subprocess.CompletedProcess(command, 0)

            def check_output(command, **kwargs):
                if command[0] == "/usr/bin/xcrun":
                    return "/synthetic/sdk\n"
                self.assertEqual(command[0], "/usr/bin/lipo")
                postprocessed.append(command)
                self.assertEqual(Path(command[-1]).read_bytes(), b"fresh artifact")
                self.assertNotEqual(Path(command[-1]), old_product)
                if postprocess_failure:
                    raise subprocess.CalledProcessError(9, command)
                return architecture + "\n"

            def copy_failure(source, destination, **kwargs):
                # A copy can fail after writing some files. They must stay outside
                # the live stage until the whole candidate is ready.
                self.assertNotEqual(Path(destination), stage)
                (Path(destination) / "partial-copy").write_bytes(b"incomplete")
                raise OSError("synthetic publication copy failure")

            real_rename = Path.rename

            def fail_new_stage_rename(path, target):
                if Path(target) == stage and path.name.startswith(f".{kind}-publish-") and not path.name.endswith("-previous"):
                    raise OSError("synthetic replacement failure")
                return real_rename(path, target)

            receipt_name = "dxmt-build-result.json" if kind == "dxmt" else "llvm15-build-result.json"
            with ExitStack() as stack:
                stack.enter_context(patch.object(builder, "__file__", str(root / "GameBridge/EnginePrototype/wine-fex/build.py")))
                stack.enter_context(patch.object(builder.Path, "home", return_value=home))
                stack.enter_context(patch.object(builder, "run_bounded", side_effect=run))
                stack.enter_context(patch.object(builder.subprocess, "run", side_effect=postprocess))
                stack.enter_context(patch.object(builder.subprocess, "check_output", side_effect=check_output))
                if publication_failure:
                    stack.enter_context(patch.object(builder.shutil, "copytree", side_effect=copy_failure))
                if rename_failure:
                    stack.enter_context(patch.object(builder.Path, "rename", new=fail_new_stage_rename))
                stack.enter_context(redirect_stdout(io.StringIO()))
                exit_status = builder.main()
            receipt = json.loads((lab / receipt_name).read_text())
            return {
                "exit": exit_status, "receipt": receipt, "calls": calls,
                "postprocessed": postprocessed, "artifact": old_product.read_bytes(),
                "temporary_install_cleaned": all(not path.exists() for path in installed_paths),
                "previous_files": previous_files,
                "stage_files": {str(path.relative_to(stage)): path.read_bytes()
                                for path in stage.rglob("*") if path.is_file()},
                "publication_directories": list(stage.parent.glob(f".{kind}-publish-*")),
            }

    def test_nonzero_at_each_step_ignores_previous_products(self):
        for builder, kind, product in BUILDERS:
            for step in range(3):
                with self.subTest(builder=kind, step=step):
                    result = self.run_build(builder, kind, product, failed_step=step, failure=7,
                                            install_product=True)
                    self.assertEqual(result["exit"], 7)
                    self.assertFalse(result["receipt"]["complete"])
                    self.assertEqual(len(result["calls"]), step + 1)
                    self.assertEqual(result["receipt"]["steps"][-1]["exit"], 7)
                    self.assertIn("failed", result["receipt"]["error"])
                    self.assertEqual(result["postprocessed"], [])
                    self.assertEqual(result["artifact"], b"old artifact")
                    self.assertTrue(result["temporary_install_cleaned"])

    def test_timeout_at_each_step_records_failure_and_stops(self):
        for builder, kind, product in BUILDERS:
            for step in range(3):
                with self.subTest(builder=kind, step=step):
                    result = self.run_build(builder, kind, product, failed_step=step,
                                            failure=subprocess.TimeoutExpired("synthetic-command", 1),
                                            install_product=True)
                    self.assertEqual(result["exit"], 124)
                    self.assertFalse(result["receipt"]["complete"])
                    self.assertEqual(len(result["calls"]), step + 1)
                    failed = result["receipt"]["steps"][-1]
                    self.assertEqual(failed["exit"], 124)
                    self.assertTrue(failed["timed_out"])
                    self.assertIn("timed out", result["receipt"]["error"])
                    self.assertEqual(result["postprocessed"], [])
                    self.assertEqual(result["artifact"], b"old artifact")

    def test_missing_command_records_failure(self):
        for builder, kind, product in BUILDERS:
            with self.subTest(builder=kind):
                result = self.run_build(builder, kind, product, failed_step=0,
                                        failure=FileNotFoundError("synthetic missing build tool"))
                self.assertNotEqual(result["exit"], 0)
                self.assertFalse(result["receipt"]["complete"])
                self.assertIn("missing build tool", result["receipt"]["steps"][0]["error"])
                self.assertEqual(result["postprocessed"], [])

    def test_successful_commands_without_fresh_product_fail(self):
        for builder, kind, product in BUILDERS:
            with self.subTest(builder=kind):
                result = self.run_build(builder, kind, product)
                self.assertNotEqual(result["exit"], 0)
                self.assertFalse(result["receipt"]["complete"])
                self.assertEqual(len(result["calls"]), 3)
                self.assertIn("did not produce", result["receipt"]["error"])
                self.assertEqual(result["postprocessed"], [])
                self.assertEqual(result["artifact"], b"old artifact")

    def test_fresh_success_is_verified_and_published(self):
        for builder, kind, product in BUILDERS:
            with self.subTest(builder=kind):
                result = self.run_build(builder, kind, product, install_product=True)
                self.assertEqual(result["exit"], 0)
                self.assertTrue(result["receipt"]["complete"])
                self.assertNotIn("error", result["receipt"])
                self.assertEqual(result["artifact"], b"fresh artifact")
                self.assertTrue(result["postprocessed"])
                self.assertTrue(result["temporary_install_cleaned"])
                if kind == "dxmt":
                    self.assertEqual(result["receipt"]["products"], sorted([product, *DXMT_DLLS]))
                else:
                    self.assertEqual(result["receipt"]["arch"], "arm64")
                self.assertNotIn("previous-stage-marker", result["stage_files"])
                self.assertEqual(result["publication_directories"], [])

    def test_failed_product_verification_preserves_previous_stage(self):
        for builder, kind, product in BUILDERS:
            with self.subTest(builder=kind):
                result = self.run_build(builder, kind, product, install_product=True,
                                        postprocess_failure=True)
                self.assertNotEqual(result["exit"], 0)
                self.assertFalse(result["receipt"]["complete"])
                self.assertIn("non-zero exit status 9", result["receipt"]["error"])
                self.assertEqual(result["artifact"], b"old artifact")
                self.assertTrue(result["temporary_install_cleaned"])

    def test_missing_dxmt_dll_fails_even_when_previous_dll_exists(self):
        builder, kind, product = BUILDERS[0]
        for missing in DXMT_DLLS:
            with self.subTest(missing=missing):
                result = self.run_build(builder, kind, product, install_product=True, missing_dll=missing)
                self.assertNotEqual(result["exit"], 0)
                self.assertFalse(result["receipt"]["complete"])
                self.assertIn(missing, result["receipt"]["error"])
                self.assertEqual(result["postprocessed"], [])
                self.assertEqual(result["stage_files"], result["previous_files"])

    def test_llvm_rejects_wrong_architecture(self):
        builder, kind, product = BUILDERS[1]
        for arch in ("x86_64", "x86_64 arm64"):
            with self.subTest(architecture=arch):
                result = self.run_build(builder, kind, product, install_product=True, architecture=arch)
                self.assertNotEqual(result["exit"], 0)
                self.assertFalse(result["receipt"]["complete"])
                self.assertEqual(result["receipt"]["arch"], arch)
                self.assertIn("expected arm64", result["receipt"]["error"])
                self.assertEqual(result["stage_files"], result["previous_files"])

    def test_partial_publication_copy_preserves_the_complete_previous_stage(self):
        for builder, kind, product in BUILDERS:
            with self.subTest(builder=kind):
                result = self.run_build(builder, kind, product, install_product=True, publication_failure=True)
                self.assertNotEqual(result["exit"], 0)
                self.assertFalse(result["receipt"]["complete"])
                self.assertIn("publication copy failure", result["receipt"]["error"])
                self.assertEqual(result["stage_files"], result["previous_files"])
                self.assertEqual(result["publication_directories"], [])

    def test_failed_replacement_rolls_back_the_complete_previous_stage(self):
        for builder, kind, product in BUILDERS:
            with self.subTest(builder=kind):
                result = self.run_build(builder, kind, product, install_product=True, rename_failure=True)
                self.assertNotEqual(result["exit"], 0)
                self.assertFalse(result["receipt"]["complete"])
                self.assertIn("replacement failure", result["receipt"]["error"])
                self.assertEqual(result["stage_files"], result["previous_files"])
                self.assertEqual(result["publication_directories"], [])


if __name__ == "__main__":
    unittest.main()

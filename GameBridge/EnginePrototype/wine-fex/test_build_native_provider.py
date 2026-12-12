"""Native builder integration with disposable inputs and mocked commands only."""
from contextlib import ExitStack, redirect_stdout
import argparse
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

from build_snapshot import OutputLock, seal_paths
from test_prepare_native_provider import macho_bytes

SCRIPT = Path(__file__).with_name("build-native-provider.py")
SPEC = importlib.util.spec_from_file_location("native_build_recipe", SCRIPT)
native = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(native)


class NativeBuildRecipeTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="gamebridge-native-recipe-")
        self.addCleanup(temporary.cleanup)
        self.workspace = Path(temporary.name).resolve()
        self.stack = ExitStack()
        self.addCleanup(self.stack.close)
        self.stack.enter_context(patch.object(native, "WORKSPACE", self.workspace))
        self.stack.enter_context(patch.object(native, "PATCHES", ()))
        self.stack.enter_context(patch.object(native, "RUNTIME_PATCHES", {}))
        self.command = self.stack.enter_context(patch.object(native, "run_bounded", side_effect=self.metadata_query))
        self.lab = self.workspace / "input-lab"
        self.host = self.lab / "stage/host"
        self.host.mkdir(parents=True)
        (self.host / "header.h").write_bytes(b"host fixture")
        self.output = self.workspace / "output"
        self.metal = self.workspace / "Metal.xctoolchain"
        self.sdk = self.workspace / "sdk"
        self.file(self.sdk / "SDKSettings.json", b'{"fixture":true}')
        self.apple_clang = self.workspace / "apple-clang-fixture"
        self.file(self.apple_clang, b"synthetic Apple compiler identity")
        self.generator = self.workspace / "python-fixture"
        self.file(self.generator, b"synthetic Python identity")
        self.stack.enter_context(patch.object(native.sys, "executable", str(self.generator)))
        for path in (
                self.lab / "toolchains/llvm-mingw-20260908-ucrt-macos-universal/bin/clang",
                self.lab / "stage/llvm15/lib/libLLVMCore.a",
                self.metal / "usr/bin/metal", self.metal / "usr/bin/metallib",
                self.workspace / "work/gamebridge-metal-lab/build-tools/lib/python3.9/site-packages/cmake/data/bin/cmake",
                self.workspace / "work/gamebridge-metal-lab/build-tools/bin/ninja",
                self.workspace / "work/gamebridge-metal-lab/build-tools/lib/python3.9/site-packages/mesonbuild/__init__.py"):
            self.file(path, b"synthetic compiler or library")

    def metadata_query(self, command, **kwargs):
        if command == ["/usr/bin/xcrun", "--no-cache", "--sdk", "macosx", "--show-sdk-path"]:
            return Mock(stdout=str(self.sdk))
        if command == ["/usr/bin/xcrun", "--no-cache", "--find", "clang"]:
            return Mock(stdout=str(self.apple_clang))
        raise AssertionError("No actual build or runtime command is allowed: " + str(command))

    def assert_no_build_commands(self):
        for call in self.command.call_args_list:
            argv = call.args[0]
            self.assertIn(argv, (["/usr/bin/xcrun", "--no-cache", "--sdk", "macosx", "--show-sdk-path"],
                                 ["/usr/bin/xcrun", "--no-cache", "--find", "clang"]))

    @staticmethod
    def file(path, contents):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(contents)
        path.chmod(0o755)

    def arguments(self, **changes):
        values = dict(build=False, input_lab=self.lab, output_dir=self.output, host_stage=self.host,
                      workers=2, resume=False, resume_from="wine", seed_wine_cache=False,
                      generator_python=self.generator, metal_toolchain=self.metal)
        values.update(changes)
        return argparse.Namespace(**values)

    def owned(self, **changes):
        build = native.Build(self.arguments(build=True, resume=True, **changes))
        for directory in (build.root / "logs", build.source, build.build, build.stage / "host"):
            directory.mkdir(parents=True, exist_ok=True)
        self.file(build.source / "fixture.c", b"reviewed source fixture")
        self.file(build.stage / "host/library.dylib", b"reviewed host fixture")
        for phase, relatives in native.PHASE_ARTIFACTS.items():
            for relative in relatives:
                path = build.root / relative
                if relative in ("stage/wine", "stage/dxmt"):
                    self.file(path / "product", (phase + " stage fixture").encode())
                else:
                    self.file(path, (phase + " binary fixture").encode())
        build.state.update(state="failed", sourceCandidates=[],
            steps=[{"name": name, "state": "passed"} for name in
                   ("wine-install", "portable-loader-link", "fex-build", "dxmt-install")],
            snapshotSeal=seal_paths(build.root, ["sources", "stage/host"]),
            compileInputSeals=build.compile_inputs(),
            phaseSeals={phase: seal_paths(build.root, relatives) for phase, relatives in native.PHASE_ARTIFACTS.items()})
        native.save(build.root / "build-state.json", build.state)
        return build

    def resume(self, build):
        with OutputLock(build.root) as build.lock:
            build.snapshot()

    def test_default_main_prints_plan_without_creating_outputs_or_executing(self):
        before = sorted(path.relative_to(self.workspace).as_posix() for path in self.workspace.rglob("*"))
        argv = [str(SCRIPT), "--input-lab", str(self.lab), "--output-dir", str(self.output),
                "--host-stage", str(self.host), "--metal-toolchain", str(self.metal)]
        stream = io.StringIO()
        with patch.object(sys, "argv", argv), redirect_stdout(stream):
            native.main()
        report = json.loads(stream.getvalue())
        self.assertFalse(report["executed"])
        self.assertFalse(report["launchesRuntime"])
        self.assertFalse(report["launchesSteamOrGames"])
        self.assertFalse(report["downloads"])
        self.assertFalse(self.output.exists())
        self.assertEqual(before, sorted(path.relative_to(self.workspace).as_posix() for path in self.workspace.rglob("*")))
        self.command.assert_not_called()

    def test_extended_graphics_inputs_are_sealed_in_the_isolated_snapshot(self):
        source = self.lab / "external/vkd3d"
        self.file(source / "aarch64-windows/dxgi.dll", b"fixture")
        build = self.owned(vkd3d_stage=source, dxmt_x86=True, resume_from="package")
        build.snapshot_graphics()
        build.state["snapshotSeal"] = seal_paths(build.root, build.snapshot_inputs())
        build.state["steps"] = [{"name": name, "state": "passed"} for name in
                                ("wine-install", "portable-loader-link", "fex-arm64ec-build",
                                 "fex-wow64-build", "dxmt-install", "dxmt-x86-install")]
        native.save(build.root / "build-state.json", build.state)
        (source / "aarch64-windows/dxgi.dll").write_bytes(b"later input")
        build.verify_snapshot()
        (build.stage / "vkd3d/aarch64-windows/dxgi.dll").write_bytes(b"edited copy")
        with self.assertRaisesRegex(ValueError, "changed"):
            self.resume(build)
        self.assert_no_build_commands()

    def test_resume_requires_both_fex_variants_when_separate(self):
        build = self.owned(resume_from="package")
        build.state["steps"].append({"name": "fex-arm64ec-build", "state": "passed"})
        native.save(build.root / "build-state.json", build.state)
        with self.assertRaisesRegex(ValueError, "earlier completed"):
            self.resume(build)
        self.assert_no_build_commands()

    def test_fresh_build_refuses_existing_output_without_overwriting_it(self):
        self.output.mkdir()
        marker = self.output / "preserve"
        marker.write_bytes(b"existing unrelated output")
        build = native.Build(self.arguments(build=True))
        with self.assertRaisesRegex(ValueError, "existing snapshots"):
            build.execute()
        self.assertEqual(marker.read_bytes(), b"existing unrelated output")
        self.assertFalse((self.output / "build-state.json").exists())
        self.command.assert_not_called()

    def test_output_alias_and_old_work_tree_are_rejected(self):
        old = self.workspace / "old-inputs"
        old.mkdir()
        self.output.symlink_to(old, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "symlink"):
            native.Build(self.arguments(build=True))
        with self.assertRaisesRegex(ValueError, "outside work"):
            native.Build(self.arguments(output_dir=self.workspace / "work/new-build"))
        self.assertEqual(list(old.iterdir()), [])

    def test_unsealed_resume_preserves_history_and_does_not_start_commands(self):
        build = self.owned()
        build.state.pop("snapshotSeal")
        native.save(build.root / "build-state.json", build.state)
        before = (build.root / "build-state.json").read_bytes()
        with self.assertRaisesRegex(ValueError, "fully sealed"):
            self.resume(build)
        self.assertEqual((build.root / "build-state.json").read_bytes(), before)
        self.assert_no_build_commands()

    def test_sealed_resume_accepts_exact_snapshot_and_phase_outputs(self):
        build = self.owned(resume_from="package")
        self.resume(build)
        state = json.loads((build.root / "build-state.json").read_text())
        self.assertEqual(state["state"], "running")
        self.assertIn("resumedAtUTC", state)
        self.assert_no_build_commands()

    def test_resume_rejects_source_host_and_compiler_tampering(self):
        for field in ("source", "host", "compiler"):
            with self.subTest(field=field):
                self.output = self.workspace / ("output-" + field)
                build = self.owned(resume_from="package")
                before = (build.root / "build-state.json").read_bytes()
                target = {"source": build.source / "fixture.c", "host": build.stage / "host/library.dylib",
                          "compiler": build.mingw / "clang"}[field]
                previous = target.read_bytes()
                target.write_bytes(b"changed after snapshot sealing")
                with self.assertRaisesRegex(ValueError, "changed"):
                    self.resume(build)
                self.assertEqual((build.root / "build-state.json").read_bytes(), before)
                target.write_bytes(previous)
        self.assert_no_build_commands()

    def test_selective_resume_rejects_changed_or_missing_prior_phase_artifact(self):
        build = self.owned(resume_from="fex")
        (build.stage / "wine/product").write_bytes(b"changed Wine product")
        with self.assertRaisesRegex(ValueError, "changed"):
            self.resume(build)
        self.output = self.workspace / "missing-artifact"
        build = self.owned(resume_from="package")
        (build.root / native.PHASE_ARTIFACTS["fex"][0]).unlink()
        with self.assertRaises(FileNotFoundError):
            self.resume(build)
        self.assert_no_build_commands()

    def test_selective_resume_requires_complete_phase_artifact_set(self):
        build = self.owned(resume_from="fex")
        build.state["phaseSeals"]["wine"]["artifacts"].pop(native.PHASE_ARTIFACTS["wine"][0])
        native.save(build.root / "build-state.json", build.state)
        with self.assertRaisesRegex(ValueError, "complete artifact seal"):
            self.resume(build)
        self.assert_no_build_commands()

    def test_latest_failed_phase_is_not_hidden_by_an_earlier_pass(self):
        build = self.owned(resume_from="fex")
        build.state["steps"].append({"name": "wine-install", "state": "failed"})
        native.save(build.root / "build-state.json", build.state)
        with self.assertRaisesRegex(ValueError, "earlier completed"):
            self.resume(build)
        self.assert_no_build_commands()

    def test_cancellation_records_stop_releases_lock_and_skips_package(self):
        build = native.Build(self.arguments(build=True))
        def snapshot():
            build.root.mkdir()
            build.owns_output = True
            build.record()
        with patch.object(build, "snapshot", side_effect=snapshot), \
                patch.object(build, "compile", side_effect=KeyboardInterrupt), \
                patch.object(build, "package") as package:
            with self.assertRaises(KeyboardInterrupt):
                build.execute()
        state = json.loads((build.root / "build-state.json").read_text())
        self.assertEqual(state["state"], "cancelled")
        self.assertIsNone(state["activePhase"])
        self.assertIn("finishedAtUTC", state)
        package.assert_not_called()
        with OutputLock(build.root) as lock:
            self.assertTrue(lock.check())
        self.assert_no_build_commands()

    def test_compile_recipe_cleans_objects_and_uses_only_mocked_build_tools(self):
        build = self.owned(resume_from="wine")
        calls = []
        def run(name, command, **kwargs):
            calls.append((name, list(map(str, command))))
        self.command.reset_mock()
        with OutputLock(build.root) as build.lock, patch.object(build, "run", side_effect=run):
            build.compile()
        names = [name for name, argv in calls]
        self.assertLess(names.index("wine-clean"), names.index("wine-build-all"))
        self.assertIn("fex-arm64ec-build", names)
        self.assertIn("fex-wow64-build", names)
        self.assertIn("dxmt-install", names)
        self.assertNotIn("launch", names)
        self.assertTrue(all("steam.exe" not in " ".join(argv) and "cs2.exe" not in " ".join(argv) for name, argv in calls))
        self.assertTrue((build.root / "metal-xcrun.py").is_file())
        self.command.assert_called_once()

    def test_configure_selects_the_staged_vulkan_soname(self):
        build = self.owned()
        versioned = build.stage / "host/lib/libvulkan.1.dylib"
        alias = versioned.with_name("libvulkan.dylib")
        for loader, expected in ((None, None), (alias, alias.name), (versioned, versioned.name)):
            with self.subTest(soname=expected):
                if loader:
                    self.file(loader, macho_bytes())
                with patch.object(build, "run", side_effect=RuntimeError("stop after configure")) as run:
                    with self.assertRaisesRegex(RuntimeError, "stop after configure"):
                        build.compile()
                self.assertEqual(run.call_args.args[0], "wine-configure")
                self.assertIn("--with-vulkan" if loader else "--without-vulkan", run.call_args.args[1])
                self.assertEqual(run.call_args.kwargs["environment"].get("ac_cv_lib_soname_vulkan"), expected)


if __name__ == "__main__":
    unittest.main()

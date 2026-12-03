"""Optional native candidates: disposable files and mocked commands only."""
import hashlib
import json
from pathlib import Path
from unittest.mock import patch
import unittest

from build_snapshot import OutputLock, seal_paths
import test_build_native_provider as recipe_tests

native = recipe_tests.native
RUNTIME_PATCHES = native.RUNTIME_PATCHES
WORKSPACE = native.WORKSPACE


def digest(data):
    return hashlib.sha256(data).hexdigest()


class NativeModeCandidateTests(unittest.TestCase):
    setUp = recipe_tests.NativeBuildRecipeTests.setUp
    file = staticmethod(recipe_tests.NativeBuildRecipeTests.file)
    arguments = recipe_tests.NativeBuildRecipeTests.arguments
    metadata_query = recipe_tests.NativeBuildRecipeTests.metadata_query
    assert_no_build_commands = recipe_tests.NativeBuildRecipeTests.assert_no_build_commands
    owned = recipe_tests.NativeBuildRecipeTests.owned
    resume = recipe_tests.NativeBuildRecipeTests.resume

    def fixture(self, alternate_x18=False):
        recipe = self.workspace / "recipe"
        self.stack.enter_context(patch.object(native, "RECIPE", recipe))
        pins, originals, results = {}, {}, {}
        for index, name in enumerate(("wine-native-4k-process-candidate", "wine-portable-x18-restore-candidate")):
            relative = f"wine-11.18/file{index}.c"
            before, after = f"base {index}".encode(), f"patched {index}".encode()
            patch_bytes = f"immutable synthetic patch {index}".encode()
            patch_relative = f"recipe/patches/{name}.patch"
            metadata = {"patch": patch_relative, "patch_sha256": digest(patch_bytes),
                        "base_source_sha256": {relative: digest(before)},
                        "patched_source_sha256": {relative: digest(after)}}
            if alternate_x18 and name == "wine-portable-x18-restore-candidate":
                before, after = b"alternate x18 base", b"alternate x18 result"
                metadata["alternate_source_images"] = {"base_source_sha256": {relative: digest(before)},
                                                       "patched_source_sha256": {relative: digest(after)}}
            metadata_bytes = json.dumps(metadata).encode()
            self.file(recipe / "patches" / (name + ".json"), metadata_bytes)
            self.file(self.workspace / patch_relative, patch_bytes)
            pins[name] = {"metadataSHA256": digest(metadata_bytes), "patchSHA256": digest(patch_bytes)}
            originals[relative], results[relative] = before, after
        self.stack.enter_context(patch.object(native, "NATIVE_MODE_CANDIDATES", pins))
        for header in ("spawn.h", "mach/task_info.h", "os/arch/arm64.h"):
            self.file(self.sdk / "usr/include" / header, b"synthetic public SDK header")
        build = native.Build(self.arguments(build=True, native_mode_candidates=True))
        build.root.mkdir()
        build.source.mkdir()
        for relative, before in originals.items():
            self.file(build.source / relative, before)
        self.file(build.source / "FEX/preserve.cpp", b"FEX stays unchanged")
        frozen = build.freeze_native_candidates()
        return build, frozen, originals, results

    def apply(self, build, frozen, results):
        calls = []
        def apply(name, command, **kwargs):
            calls.append((name, command, kwargs))
            metadata = frozen[name.removeprefix("apply-")][0]
            for relative in metadata["patched_source_sha256"]:
                (build.source / relative).write_bytes(results[relative])
        with patch.object(build, "run", side_effect=apply):
            build.apply_candidates(frozen)
        return calls

    def sealed(self):
        build, frozen, _, results = self.fixture()
        self.apply(build, frozen, results)
        self.file(build.stage / "host/library.dylib", b"host fixture")
        build.state.update(state="failed", steps=[],
            snapshotSeal=seal_paths(build.root, ("sources", "stage/host", "candidate-inputs")),
            compileInputSeals=build.compile_inputs())
        native.save(build.root / "build-state.json", build.state)
        return build

    def test_opt_in_plan_is_passive_and_default_shape_is_unchanged(self):
        baseline = native.plan(self.arguments())
        self.assertNotIn("nativeModeCandidates", baseline)
        self.assertNotIn("selectedCandidates", baseline)
        report = native.plan(self.arguments(native_mode_candidates=True))
        self.assertFalse(report["executed"])
        self.assertFalse(report["launchesRuntime"])
        self.assertFalse(report["runtimeAccepted"])
        self.assertEqual(report["selectedCandidates"], list(native.NATIVE_MODE_CANDIDATES))
        self.assertEqual(report["nativeStrategy"]["compileMinimumOS"], "14.0")
        self.assertEqual(report["nativeStrategy"]["runtimeCapabilityFloor"], "UNVERIFIED")
        self.assertFalse(self.output.exists())
        self.command.assert_not_called()

    def test_alternate_x18_build_records_exact_base_and_result(self):
        build, frozen, originals, results = self.fixture(alternate_x18=True)
        self.apply(build, frozen, results)
        build.verify_native_candidates()
        relative = "wine-11.18/file1.c"
        evidence = build.state["sourceCandidates"][-1]
        self.assertEqual(evidence["baseSourceSHA256"], {relative: digest(originals[relative])})
        self.assertEqual(evidence["patchedSourceSHA256"], {relative: digest(results[relative])})

    def test_exact_candidates_apply_only_from_private_copies_and_bind_source_images(self):
        build, frozen, originals, results = self.fixture()
        calls = self.apply(build, frozen, results)
        self.assertEqual([name for name, _, _ in calls], ["apply-" + name for name in native.NATIVE_MODE_CANDIDATES])
        for _, argv, kwargs in calls:
            self.assertIn("--fuzz=0", argv)
            self.assertEqual(Path(argv[-1]).parent, build.root / "candidate-inputs")
            self.assertEqual(kwargs["cwd"], build.source)
        for relative in originals:
            self.assertEqual((build.source / relative).read_bytes(), results[relative])
        self.assertEqual((build.source / "FEX/preserve.cpp").read_bytes(), b"FEX stays unchanged")
        build.verify_native_candidates()
        for entry in build.state["sourceCandidates"]:
            self.assertIn("metadataSHA256", entry)
            self.assertIn("baseSourceSHA256", entry)
            self.assertIn("patchedSourceSHA256", entry)
        self.command.assert_not_called()

    def test_reviewed_metadata_pin_mismatch_refuses_before_any_patch(self):
        build, _, _, _ = self.fixture()
        name = next(iter(native.NATIVE_MODE_CANDIDATES))
        (native.RECIPE / "patches" / (name + ".json")).write_bytes(b"changed review metadata")
        with self.assertRaisesRegex(ValueError, "frozen reviewed identity"):
            build.native_candidate(name)
        self.command.assert_not_called()

    def test_wrong_source_base_prevents_patch_application(self):
        build, frozen, originals, _ = self.fixture()
        (build.source / next(iter(originals))).write_bytes(b"wrong base")
        with patch.object(build, "run") as run, self.assertRaisesRegex(ValueError, "pinned base"):
            build.apply_candidates(frozen)
        run.assert_not_called()

    def test_unexpected_patched_image_does_not_record_a_successful_candidate(self):
        build, frozen, _, _ = self.fixture()
        with patch.object(build, "run"), self.assertRaisesRegex(ValueError, "reviewed image"):
            build.apply_candidates(frozen)
        self.assertEqual(build.state["sourceCandidates"], [])

    def test_source_symlink_refuses_even_when_target_has_correct_hash(self):
        build, frozen, originals, _ = self.fixture()
        relative = next(iter(originals))
        target = build.root / "outside-copy.c"
        target.write_bytes(originals[relative])
        source = build.source / relative
        source.unlink()
        source.symlink_to(target)
        with patch.object(build, "run") as run, self.assertRaisesRegex(ValueError, "symlinks"):
            build.apply_candidates(frozen)
        run.assert_not_called()

    def test_native_resume_accepts_exact_sealed_inputs(self):
        build = self.sealed()
        resumed = native.Build(self.arguments(build=True, resume=True, native_mode_candidates=True))
        self.resume(resumed)
        self.assertEqual(json.loads((build.root / "build-state.json").read_text())["state"], "running")
        self.assert_no_build_commands()

    def test_resume_cannot_switch_native_selection_off(self):
        build = self.sealed()
        before = (build.root / "build-state.json").read_bytes()
        resumed = native.Build(self.arguments(build=True, resume=True))
        with self.assertRaisesRegex(ValueError, "selection differs"):
            self.resume(resumed)
        self.assertEqual((build.root / "build-state.json").read_bytes(), before)
        self.assert_no_build_commands()

    def test_resume_reordered_evidence_is_rejected_without_overwriting_receipt(self):
        build = self.sealed()
        build.state["sourceCandidates"].reverse()
        native.save(build.root / "build-state.json", build.state)
        before = (build.root / "build-state.json").read_bytes()
        resumed = native.Build(self.arguments(build=True, resume=True, native_mode_candidates=True))
        with self.assertRaisesRegex(ValueError, "order or selection"):
            self.resume(resumed)
        self.assertEqual((build.root / "build-state.json").read_bytes(), before)
        self.assert_no_build_commands()

    def test_frozen_input_tampering_cannot_be_hidden_by_resealing_snapshot(self):
        build = self.sealed()
        name = next(iter(native.NATIVE_MODE_CANDIDATES))
        target = build.root / "candidate-inputs" / (name + ".patch")
        target.chmod(0o644)
        target.write_bytes(b"changed private patch")
        build.state["snapshotSeal"] = seal_paths(build.root, ("sources", "stage/host", "candidate-inputs"))
        native.save(build.root / "build-state.json", build.state)
        with self.assertRaisesRegex(ValueError, "frozen reviewed identity"):
            self.resume(native.Build(self.arguments(build=True, resume=True, native_mode_candidates=True)))
        self.assert_no_build_commands()

    def test_resume_authenticates_metadata_before_following_redirected_patch_path(self):
        build = self.sealed()
        name = next(iter(native.NATIVE_MODE_CANDIDATES))
        public = native.RECIPE / "patches" / (name + ".json")
        data = json.loads(public.read_text())
        data["patch"] = "/must-not-read-this-external-file"
        public.write_text(json.dumps(data))
        before = (build.root / "build-state.json").read_bytes()
        with self.assertRaisesRegex(ValueError, "frozen reviewed identity"):
            self.resume(native.Build(self.arguments(build=True, resume=True, native_mode_candidates=True)))
        self.assertEqual((build.root / "build-state.json").read_bytes(), before)
        self.assert_no_build_commands()

    def test_portable_x18_keeps_the_standard_loader_and_excludes_4k_candidate(self):
        args = self.arguments(portable_x18=True)
        report = native.plan(args)
        self.assertEqual(report["selectedCandidates"],
                         [*native.PATCHES, "wine-portable-x18-restore-candidate"])
        self.assertNotIn("nativeStrategy", report)
        ordinary = native.Build(self.arguments())
        selected = native.Build(args)
        wine = self.output / "wine"
        self.assertEqual(selected.portable_loader_command(str(self.sdk), wine),
                         ordinary.portable_loader_command(str(self.sdk), wine))
        self.command.assert_not_called()

    def test_default_build_freezes_runtime_patch_inputs_and_4k_uses_its_lmdb_preimage(self):
        with patch.object(native, "RUNTIME_PATCHES", RUNTIME_PATCHES):
            build = native.Build(self.arguments())
            alternative = native.Build(self.arguments(native_mode_candidates=True))
        with patch.object(native, "RUNTIME_PATCHES", RUNTIME_PATCHES), patch.object(native, "WORKSPACE", WORKSPACE):
            build.root.mkdir()
            frozen = build.freeze_native_candidates()
            self.assertEqual(list(frozen), list(RUNTIME_PATCHES))
            self.assertEqual(build.specification["runtimePatches"], list(RUNTIME_PATCHES))
            for name, (metadata, path) in frozen.items():
                self.assertEqual(path.parent, build.root / "candidate-inputs")
                self.assertEqual(digest(path.read_bytes()), RUNTIME_PATCHES[name]["patchSHA256"])
                self.assertTrue(all(file.split("/")[0] == metadata["patch_directory"]
                                    for file in metadata["base_source_sha256"]))
            name = "wine-lmdb-sec-reserve"
            absolute = "wine-11.18/dlls/ntdll/unix/virtual.c"
            previous, _, _, _ = alternative.native_candidate("wine-native-4k-process-candidate")
            current, _, _, _ = alternative.native_candidate(name, frozen=True)
            self.assertEqual(current["base_source_sha256"][absolute], previous["patched_source_sha256"][absolute])
            self.assertNotEqual(current["base_source_sha256"], frozen[name][0]["base_source_sha256"])

    def test_layout_relink_is_optional_and_keeps_explicit_compile_floor(self):
        ordinary = native.Build(self.arguments()).portable_loader_command(str(self.sdk), self.output / "wine")
        selected = native.Build(self.arguments(native_mode_candidates=True)).portable_loader_command(
            str(self.sdk), self.output / "wine")
        self.assertNotIn("-Wl,-x86_64_layout_emulation", ordinary)
        self.assertIn("-Wl,-x86_64_layout_emulation", selected)
        self.assertEqual([value for value in selected if value != "-Wl,-x86_64_layout_emulation"], ordinary)
        self.assertIn("-mmacosx-version-min=14.0", selected)
        self.assertTrue(any("-pagezero_size,0x100000000" in value for value in selected if isinstance(value, str)))
        self.command.assert_not_called()


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Build an isolated experimental native provider; never start the runtime.

Default invocation prints the plan. --build snapshots existing pinned inputs,
applies reviewed candidates only to its own copies, compiles and installs Wine,
FEX and DXMT, then prepares a relocatable local provider. No downloads, account
files, prefixes, Steam, games, runtime probes or publication are involved.
"""
import sys
sys.dont_write_bytecode = True

import argparse
from datetime import datetime, timezone
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import tempfile
import time

from native_support import signal_handlers
from process_group import run_bounded
from build_snapshot import OutputLock, seal_paths, tree_digest, verify_seals

WORKSPACE = Path(__file__).resolve().parents[3]
RECIPE = Path(__file__).resolve().parent
PACKAGE_SPEC = importlib.util.spec_from_file_location("native_package", RECIPE / "prepare-native-provider.py")
package = importlib.util.module_from_spec(PACKAGE_SPEC)
PACKAGE_SPEC.loader.exec_module(package)
WINE_SHA = "7b3fff76fa5178f6ce0141b2c776afa2a822f101"
FEX_SHA = "177542e673b1f7d2179307c176ac8dd696784bed"
DXMT_SHA = "589adb780354b461645b29999cefaf533594ee99"
FEX_SUBMODULES = {
    "External/fmt": "c07e2aa4b130b4fd359a1c6455a5201b17af01fa",
    "External/range-v3": "ca1388fb9da8e69314dda222dc7b139ca84e092f",
    "External/rpmalloc": "09142d726429416bfa7b459151515fe3ab7622dd",
    "External/unordered_dense": "3234af2c03549bc85656bfd3a86993bf1cd8aef1",
    "External/xxhash": "e626a72bc2321cd320e953a0ccf1584cad60f363",
    "Source/Common/cpp-optparse": "9f94388a339fcbb0bc95c17768eb786c85988f6e",
}
DXMT_SUBMODULES = {
    "include/native/directx": "9df86f2341616ef1888ae59919feaa6d4fad693d",
}
PATCHES = ("dxmt-cross-process-top-level-candidate", "wine-image-identity-candidate",
           "wine-portable-layout-candidate")
NATIVE_MODE_CANDIDATES = {
    "wine-native-4k-process-candidate": {
        "metadataSHA256": "927bd0bdd43bedcead482712d27d1f318fec92ac9adeb487634a1b643fd34903",
        "patchSHA256": "aa2dc748541fda959054e5c769304023596a10c79f5941d074b38e7db0a93e7c"},
    "wine-portable-x18-restore-candidate": {
        "metadataSHA256": "009751c5bce3abce0044143a9d1468460d9c7f28ff6f2b708c260b2d5a8dff2b",
        "patchSHA256": "d0571d2993fcc92f97d942949c4cd81c520cf7da9524f46bf06cf7dd4c1db73d"},
}
RUNTIME_PATCHES = {
    "wine-lmdb-sec-reserve": {
        "patchSHA256": "6d4b4c5d7e2cb684727c6f2f1d48269f73daa650ff30402527b440acdb3fb6b6",
        "metadataSHA256": "d3c451ae3cd368995a966961ad6a97dc6995a675c39e20a5955922c418ef9b9a",
    },
    "wine-vulkan-kosmickrisp-poe2": {
        "patchSHA256": "96e979239470d2a93baebb116577bc9b8056a62e7026e202855e0af2819d3d6f",
        "metadataSHA256": "03e7f692a68f7b12b7d239839d2cc791b1003f842b1fe0831d684f6acf2baec4",
    },
    "dxmt-frame-telemetry": {
        "patchSHA256": "f0b3998c8d17c45d8a13d97fb33d2fcafa566b396935dd702d6a6d0018b61347",
        "metadataSHA256": "4a239dcc139ead77de935bb776ecc9f711b92bae63feb11cf7c94cc66dbb8fc9",
    },
    "fex-skip-noop-fpcr-write": {
        "patchSHA256": "5fe8b82e968cdfde54d9b3202c9e14d9ade93037a440d82105485a6cdbdb4fd4",
        "metadataSHA256": "0efeeb247659bc3d6eef967dc83445ef13f45812195c93f328726d931f4eca9c",
    },
}


def additional_candidates(args):
    if getattr(args, "native_mode_candidates", False):
        return tuple(NATIVE_MODE_CANDIDATES)
    if getattr(args, "portable_x18", False):
        return ("wine-portable-x18-restore-candidate",)
    return ()


def candidate_names(args):
    return PATCHES + additional_candidates(args) + tuple(RUNTIME_PATCHES)


def candidate_source_images(metadata, base):
    alternate = metadata.get("alternate_source_images")
    if alternate and alternate["base_source_sha256"] == base:
        return alternate
    return metadata


def native_strategy():
    return {"targetStrategy": "macOS28", "compileMinimumOS": "14.0",
            "runtimeCapabilityFloor": "UNVERIFIED", "runtimeOS28": "UNVERIFIED",
            "runtimeAccepted": False, "fourKBHardwareProtectionVerified": False,
            "allNativeChildrenCovered": False, "appleProductionEligibilityVerified": False,
            "layoutEmulationRequested": True, "pagezeroRequestBytes": 0x100000000,
            "layoutRuntimeEligibilityVerified": False}


def pinned_bytes(path, expected):
    """Bounded ordinary-file reads; the immutable hash authorizes the exact bytes."""
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        before = os.fstat(descriptor)
        if not stat.S_ISREG(before.st_mode) or before.st_size > 5 * 1024 * 1024:
            raise ValueError("Candidate input must be a bounded ordinary file")
        data = bytearray()
        while len(data) <= 5 * 1024 * 1024:
            chunk = os.read(descriptor, 1024 * 1024)
            if not chunk:
                break
            data.extend(chunk)
        after = os.fstat(descriptor)
        if len(data) != before.st_size or (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) != (
                after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
            raise ValueError("Candidate input changed while reading")
        if hashlib.sha256(data).hexdigest() != expected:
            raise ValueError("Candidate input differs from its frozen reviewed identity")
        return bytes(data)
    finally:
        os.close(descriptor)
PHASE_ARTIFACTS = {
    "wine": ("stage/wine", "build/wine-arm64/loader/wine-16k-standard",
             "build/wine-arm64/tools/winebuild/winebuild",
             "build/wine-arm64/libs/winecrt0/aarch64-windows/libwinecrt0.a",
             "build/wine-arm64/dlls/ntdll/aarch64-windows/libntdll.a",
             "build/wine-arm64/dlls/dbghelp/aarch64-windows/libdbghelp.a"),
    "fex": ("build/fex-arm64ec/Bin/libarm64ecfex.dll", "build/fex-wow64/Bin/libwow64fex.dll"),
    "dxmt": ("stage/dxmt",),
}


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def save(path, value):
    descriptor, name = tempfile.mkstemp(prefix="." + path.name + "-", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w") as stream:
            stream.write(json.dumps(value, indent=2) + "\n")
        Path(name).replace(path)
    finally:
        Path(name).unlink(missing_ok=True)


def output_path(path):
    path = Path(os.path.abspath(path.expanduser()))
    for ancestor in (path, *path.parents):
        if ancestor.is_symlink():
            raise ValueError("Native build output may not traverse symlinks")
    if not path.is_relative_to(WORKSPACE) or path == WORKSPACE or path.is_relative_to(WORKSPACE / "work"):
        raise ValueError("Native build output must be a dedicated workspace directory outside work")
    return path


def plan(args):
    lab = args.input_lab.expanduser()
    output = output_path(args.output_dir)
    host = (args.host_stage or lab / "stage/host").expanduser()
    notices = getattr(args, "notice_materials", None)
    graphics = getattr(args, "vkd3d_stage", None)
    report = {"recipe": "build-native-provider", "output": str(output), "inputLab": str(lab),
            "hostStage": str(host),
            "vkd3dStage": str(graphics.expanduser().absolute()) if graphics else None,
            "dxmtX86": getattr(args, "dxmt_x86", False),
            "noticeMaterials": str(notices.expanduser()) if notices else None,
            "executed": args.build, "experimental": True, "runtimeAccepted": False,
            "launchesRuntime": False, "launchesSteamOrGames": False, "downloads": False,
            "publishes": False, "workers": args.workers,
            "phases": ["snapshot pinned source and optional Wine object cache", "apply reviewed source candidates",
                       "configure/build/install Wine", "relink portable loader", "configure/build FEX",
                       "configure/build/install DXMT", "relocate and ad-hoc sign native images",
                       "inspect/assemble experimental provider"]}
    if RUNTIME_PATCHES:
        report["runtimePatches"] = list(RUNTIME_PATCHES)
    if getattr(args, "native_mode_candidates", False):
        report.update(nativeModeCandidates=True, selectedCandidates=list(candidate_names(args)),
                      nativeStrategy=native_strategy())
    if getattr(args, "portable_x18", False):
        report.update(selectedCandidates=list(candidate_names(args)))
    return report


def metal_toolchain(requested):
    """Use an existing compiler component without installing or registering it."""
    if requested:
        candidates = [requested.expanduser().resolve()]
    else:
        directory = Path.home() / "Library/Developer/DVTDownloads/MetalToolchain/mounts"
        candidates = sorted(path.resolve() for path in directory.glob("*/Metal.xctoolchain"))
    usable = [path for path in candidates if all(
        (path / "usr/bin" / name).is_file() and os.access(path / "usr/bin" / name, os.X_OK)
        for name in ("metal", "metallib"))]
    if len(usable) != 1:
        raise ValueError("Select one existing Metal compiler component with --metal-toolchain")
    return usable[0]


class Build:
    def __init__(self, args):
        self.args, self.specification = args, plan(args)
        self.native_mode = getattr(args, "native_mode_candidates", False)
        self.additional_candidates = additional_candidates(args)
        self.reviewed_candidates = {name: NATIVE_MODE_CANDIDATES[name] for name in self.additional_candidates}
        self.reviewed_candidates.update(RUNTIME_PATCHES)
        self.root = Path(self.specification["output"])
        self.owns_output = False
        self.lock = None
        self.lab = args.input_lab.expanduser()
        self.host_input = Path(self.specification["hostStage"])
        self.graphics_input = Path(self.specification["vkd3dStage"]) if self.specification["vkd3dStage"] else None
        self.dxmt_x86 = self.specification["dxmtX86"]
        self.notice_materials = Path(self.specification["noticeMaterials"]) if self.specification["noticeMaterials"] else None
        self.tools = (getattr(args, "build_tools", None) or WORKSPACE / "work/gamebridge-metal-lab/build-tools").expanduser().resolve()
        self.mingw = self.lab / "toolchains/llvm-mingw-20260908-ucrt-macos-universal/bin"
        self.source, self.build, self.stage = (self.root / name for name in ("sources", "build", "stage"))
        self.state = dict(self.specification, state="running", activePhase=None, steps=[],
                          startedAtUTC=datetime.now(timezone.utc).isoformat())
        self.environment = {key: value for key, value in os.environ.items()
                            if key in ("HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE")}
        self.environment.update(GAMEBRIDGE_SAFE_MODE="1", PYTHONDONTWRITEBYTECODE="1", GIT_TERMINAL_PROMPT="0",
            GIT_OPTIONAL_LOCKS="0",
            TMPDIR=str(self.root / "tmp"), CLANG_MODULE_CACHE_PATH=str(self.root / "modules"),
            PATH=os.pathsep.join((str(self.mingw), str(self.tools / "bin"),
                                str(Path(sys.executable).parent), "/usr/bin", "/bin", "/usr/sbin", "/sbin")))

    def record(self):
        self.lock.check()
        save(self.root / "build-state.json", self.state)

    def compile_inputs(self):
        metal = metal_toolchain(self.args.metal_toolchain)
        def xcrun(*arguments):
            return Path(run_bounded(["/usr/bin/xcrun", "--no-cache", *arguments], timeout=30,
                capture_output=True, text=True, check=True, env=self.environment).stdout.strip()).resolve(strict=True)
        sdk = xcrun("--sdk", "macosx", "--show-sdk-path")
        selected = {
            "mingw": self.mingw.parent.resolve(), "llvm15": (self.lab / "stage/llvm15").resolve(),
            "metal": metal, "cmake": (self.tools / "lib/python3.9/site-packages/cmake/data/bin/cmake").resolve(),
            "ninja": (self.tools / "bin/ninja").resolve(),
            "meson": (self.tools / "lib/python3.9/site-packages/mesonbuild").resolve(),
            "python": Path(sys.executable).resolve(), "generatorPython": self.args.generator_python.resolve(),
            "appleClang": xcrun("--find", "clang"), "sdkSettings": sdk / "SDKSettings.json",
        }
        if self.notice_materials:
            selected["noticeMaterials"] = self.notice_materials.resolve(strict=True)
        if self.native_mode:
            selected.update(sdkSpawnHeader=sdk / "usr/include/spawn.h",
                            sdkTaskInfoHeader=sdk / "usr/include/mach/task_info.h",
                            sdkArm64Header=sdk / "usr/include/os/arch/arm64.h")
        return {name: {"path": str(path), "sha256": tree_digest(path)} for name, path in selected.items()}

    def snapshot_inputs(self):
        paths = ["sources", "stage/host"]
        if self.reviewed_candidates:
            paths.append("candidate-inputs")
        if self.graphics_input:
            paths.append("stage/vkd3d")
        return paths

    def snapshot_graphics(self):
        if not self.graphics_input:
            return
        source = self.graphics_input
        if source.is_symlink() or not source.is_dir():
            raise ValueError("Select a local VKD3D stage directory")
        # The package recipe accepts staged Windows DLLs and data. Do not
        # dereference symlinks while creating the immutable input snapshot.
        before = tree_digest(source)
        dest = self.stage / "vkd3d"
        shutil.copytree(source, dest, symlinks=True, ignore=shutil.ignore_patterns(".git", "__pycache__"))
        if tree_digest(dest) != before or tree_digest(source) != before:
            raise ValueError("VKD3D stage changed while copying it")

    def verify_snapshot(self):
        sealed = self.state.get("snapshotSeal")
        expected = set(self.snapshot_inputs())
        if not isinstance(sealed, dict) or set(sealed.get("artifacts", {})) != expected:
            raise ValueError("Resume requires a fully sealed snapshot; choose a new native build directory")
        verify_seals(self.root, sealed)
        if self.reviewed_candidates:
            self.verify_native_candidates()
        if self.compile_inputs() != self.state.get("compileInputSeals"):
            raise ValueError("Compiler or library inputs changed; choose a new native snapshot")

    def native_candidate(self, name, frozen=False):
        pins = self.reviewed_candidates[name]
        metadata_name = name + ("-candidate.json" if name in RUNTIME_PATCHES and not frozen else ".json")
        metadata_path = (self.root / "candidate-inputs" if frozen else RECIPE / "patches") / metadata_name
        metadata_bytes = pinned_bytes(metadata_path, pins["metadataSHA256"])
        metadata = json.loads(metadata_bytes)
        patch_relative = Path(metadata["patch"])
        if patch_relative.is_absolute() or ".." in patch_relative.parts:
            raise ValueError("Candidate patch path escapes the workspace")
        patch = self.root / "candidate-inputs" / (name + ".patch") if frozen else WORKSPACE / patch_relative
        patch_bytes = pinned_bytes(patch, pins["patchSHA256"])
        if metadata.get("patch_sha256") != pins["patchSHA256"]:
            raise ValueError("Candidate metadata and patch identities differ")
        if self.native_mode and "native_4k_source_images" in metadata:
            metadata.update(metadata["native_4k_source_images"])
        source_directory = metadata.get("patch_directory", "wine-11.18")
        if source_directory not in ("wine-11.18", "FEX", "dxmt"):
            raise ValueError("Candidate patch directory is outside the known source trees")
        bases, patched = metadata["base_source_sha256"], metadata["patched_source_sha256"]
        if not bases or set(bases) != set(patched):
            raise ValueError("Candidate source image maps differ")
        alternate = metadata.get("alternate_source_images")
        if alternate and (set(alternate["base_source_sha256"]) != set(bases)
                          or set(alternate["patched_source_sha256"]) != set(bases)):
            raise ValueError("Alternate candidate source image maps differ")
        for relative in bases:
            path = Path(relative)
            if path.is_absolute() or ".." in path.parts or path.parts[0] != source_directory:
                raise ValueError("Candidate source path escapes its private source tree")
        return metadata, patch, metadata_bytes, patch_bytes

    def freeze_native_candidates(self):
        directory = self.root / "candidate-inputs"
        directory.mkdir()
        frozen = {}
        for name in self.reviewed_candidates:
            metadata, _, metadata_bytes, patch_bytes = self.native_candidate(name)
            for suffix, data in ((".json", metadata_bytes), (".patch", patch_bytes)):
                path = directory / (name + suffix)
                with path.open("xb") as stream:
                    stream.write(data)
                path.chmod(0o444)
            frozen[name] = (metadata, directory / (name + ".patch"))
        return frozen

    def candidate_source_hash(self, relative):
        path = self.source / relative
        for ancestor in (path, *path.parents):
            if ancestor == self.source:
                break
            if ancestor.is_symlink():
                raise ValueError("Candidate source may not traverse symlinks")
        if not stat.S_ISREG(path.lstat().st_mode):
            raise ValueError("Candidate source must be an ordinary file")
        return sha256(path)

    def apply_candidates(self, frozen=None):
        self.state["sourceCandidates"] = []
        for name in candidate_names(self.args):
            reviewed = name in self.reviewed_candidates
            if reviewed:
                metadata, patch = frozen[name]
                hash_source = self.candidate_source_hash
            else:
                metadata = json.loads((RECIPE / "patches" / (name + ".json")).read_text())
                patch = WORKSPACE / metadata["patch"]
                hash_source = lambda relative: sha256(self.source / relative)
            if sha256(patch) != metadata["patch_sha256"]:
                raise ValueError("Candidate patch differs from its reviewed identity")
            bases = metadata["base_source_sha256"]
            current = {relative: hash_source(relative) for relative in bases}
            source_images = candidate_source_images(metadata, current)
            if name not in RUNTIME_PATCHES or current != source_images["patched_source_sha256"]:
                for relative, expected in source_images["base_source_sha256"].items():
                    if current[relative] != expected:
                        raise ValueError("Candidate source differs from its pinned base: " + relative)
                cwd = self.source / metadata.get("patch_directory", ".")
                self.run("apply-" + name, ["/usr/bin/patch", "--batch", "--forward", "--fuzz=0", "-p1", "-i", patch], cwd=cwd)
            evidence = {"name": name, "patchSHA256": metadata["patch_sha256"]}
            if reviewed:
                for relative, expected in source_images["patched_source_sha256"].items():
                    if hash_source(relative) != expected:
                        raise ValueError("Candidate patched source differs from its reviewed image: " + relative)
                evidence.update(metadataSHA256=self.reviewed_candidates[name]["metadataSHA256"],
                                baseSourceSHA256=source_images["base_source_sha256"],
                                patchedSourceSHA256=source_images["patched_source_sha256"])
            self.state["sourceCandidates"].append(evidence)

    def verify_native_candidates(self):
        candidates = self.state.get("sourceCandidates", [])
        if [item.get("name") for item in candidates] != list(candidate_names(self.args)):
            raise ValueError("Resume source candidate order or selection differs")
        final_images = {}
        for name, pins in self.reviewed_candidates.items():
            metadata, _, _, _ = self.native_candidate(name, frozen=True)
            self.native_candidate(name)  # Public approved inputs must still match the frozen review.
            recorded = candidates[list(candidate_names(self.args)).index(name)]
            source_images = candidate_source_images(metadata, recorded.get("baseSourceSHA256"))
            expected = {"name": name, **pins,
                        "baseSourceSHA256": source_images["base_source_sha256"],
                        "patchedSourceSHA256": source_images["patched_source_sha256"]}
            if recorded != expected:
                raise ValueError("Resume native candidate evidence differs from its frozen identity")
            final_images.update(source_images["patched_source_sha256"])
        for relative, digest in final_images.items():
            if self.candidate_source_hash(relative) != digest:
                raise ValueError("Resume native candidate source image changed")

    def seal_phase(self, name):
        self.state.setdefault("phaseSeals", {})[name] = seal_paths(self.root, PHASE_ARTIFACTS[name])
        self.record()

    def verify_phase(self, name):
        sealed = self.state.get("phaseSeals", {}).get(name)
        if not isinstance(sealed, dict) or set(sealed.get("artifacts", {})) != set(PHASE_ARTIFACTS[name]):
            raise ValueError("Earlier phase has no complete artifact seal; rebuild in a new native snapshot")
        verify_seals(self.root, sealed)

    def run(self, name, command, *, cwd=None, environment=None, timeout=600):
        self.lock.check()
        output_path(Path(cwd or self.root))
        output_path(self.root / "logs")
        attempt = sum(step["name"] == name for step in self.state["steps"]) + 1
        log = self.root / "logs" / (name + f".attempt-{attempt}.log")
        step = {"name": name, "argv": list(map(str, command)), "cwd": str(cwd or self.root),
                "log": str(log), "state": "running"}
        self.state["activePhase"] = name
        self.state["steps"].append(step)
        self.record()
        print(f"[native build] {name}: {log}", flush=True)
        started = time.monotonic()
        try:
            with log.open("w") as stream:
                run_bounded(step["argv"], cwd=cwd or self.root, env=environment or self.environment,
                            stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT,
                            timeout=timeout, termination_grace=3, check=True)
            step.update(state="passed", exitCode=0)
        except BaseException as error:
            step.update(state="cancelled" if isinstance(error, (SystemExit, KeyboardInterrupt)) else "failed",
                        error=str(error), exitCode=130 if isinstance(error, KeyboardInterrupt) else (
                            error.code if isinstance(error, SystemExit) and isinstance(error.code, int) else (
                                124 if isinstance(error, subprocess.TimeoutExpired) else getattr(error, "returncode", 1))))
            raise
        finally:
            step["seconds"] = round(time.monotonic() - started, 3)
            self.record()

    def snapshot(self):
        if self.args.resume:
            previous = json.loads((self.root / "build-state.json").read_text())
            if previous.get("recipe") != "build-native-provider" or previous.get("state") not in ("failed", "cancelled"):
                raise ValueError("Resume requires a stopped snapshot created by this recipe")
            if (previous.get("inputLab") != str(self.lab) or previous.get("output") != str(self.root)
                    or previous.get("hostStage") != str(self.host_input)
                    or previous.get("vkd3dStage") != self.specification["vkd3dStage"]
                    or previous.get("dxmtX86", False) != self.dxmt_x86
                    or previous.get("noticeMaterials") != (str(self.notice_materials) if self.notice_materials else None)):
                raise ValueError("Resume input/output paths differ from the saved snapshot")
            if bool(previous.get("nativeModeCandidates", False)) != self.native_mode:
                raise ValueError("Resume native candidate selection differs; choose a new snapshot")
            if self.native_mode and (previous.get("selectedCandidates") != list(candidate_names(self.args))
                                     or previous.get("nativeStrategy") != native_strategy()):
                raise ValueError("Resume native candidate strategy differs; choose a new snapshot")
            expected = {name: json.loads((RECIPE / "patches" / (name + ".json")).read_text())["patch_sha256"]
                        for name in PATCHES}
            if self.additional_candidates:
                if previous.get("selectedCandidates") != list(candidate_names(self.args)):
                    raise ValueError("Resume source candidate selection differs; choose a new snapshot")
            for name, pins in self.reviewed_candidates.items():
                self.native_candidate(name)  # Authenticate metadata before following its artifact path.
                expected[name] = pins["patchSHA256"]
            actual = {item["name"]: item["patchSHA256"] for item in previous.get("sourceCandidates", [])}
            if expected != actual:
                raise ValueError("Resume source candidate identities differ; choose a new snapshot")
            for name in PATCHES:
                data = json.loads((RECIPE / "patches" / (name + ".json")).read_text())
                if sha256(WORKSPACE / data["patch"]) != expected[name]:
                    raise ValueError("Resume candidate artifact was changed after review")
            latest = {step["name"]: step["state"] for step in previous["steps"]}
            wine_steps = ("wine-install", "portable-loader-link")
            fex_steps = ("fex-arm64ec-build", "fex-wow64-build")
            if not any(step in latest for step in fex_steps):
                fex_steps = ("fex-build",)  # earlier single-step receipts
            dxmt_steps = ("dxmt-install", "dxmt-x86-install") if self.dxmt_x86 else ("dxmt-install",)
            required = {"wine": (), "fex": wine_steps, "dxmt": wine_steps + fex_steps,
                        "package": wine_steps + fex_steps + dxmt_steps}[self.args.resume_from]
            if any(latest.get(name) != "passed" for name in required):
                raise ValueError("Resume phase requires earlier completed build/install steps")
            self.state = previous
            self.verify_snapshot()
            for phase in ("wine", "fex", "dxmt")[:("wine", "fex", "dxmt", "package").index(self.args.resume_from)]:
                self.verify_phase(phase)
            self.owns_output = True
            self.state = dict(previous, state="running", activePhase=None, resumedAtUTC=datetime.now(timezone.utc).isoformat())
            self.state.pop("error", None)
            self.state.pop("finishedAtUTC", None)
            self.record()
            return
        if self.root.exists():
            raise ValueError("Choose a new native build directory; existing snapshots are preserved")
        if any(self.root.is_relative_to(path.resolve()) for path in (self.lab, self.tools, self.host_input, self.graphics_input) if path):
            raise ValueError("Build output may not overlap read-only input trees")
        self.root.parent.mkdir(parents=True, exist_ok=True)
        self.root.mkdir()
        self.owns_output = True
        for directory in (self.root / "logs", self.root / "tmp", self.root / "modules",
                          self.source, self.build, self.stage):
            directory.mkdir(parents=True, exist_ok=True)
        self.record()
        frozen = self.freeze_native_candidates() if self.reviewed_candidates else None
        self.state["inputRevisions"] = {}
        git = "/usr/bin/git"
        for name, revision in (("wine-11.18", WINE_SHA), ("FEX", FEX_SHA), ("dxmt", DXMT_SHA)):
            original = self.lab / "sources" / name
            actual = run_bounded([git, "-C", str(original), "rev-parse", "HEAD"], timeout=30,
                                 capture_output=True, text=True, check=True, env=self.environment).stdout.strip()
            if revision and actual != revision:
                raise ValueError(f"{name} source revision differs from its pin")
            diff = run_bounded([git, "-C", str(original), "diff", "--no-ext-diff", "--no-textconv", "HEAD"], timeout=30,
                               capture_output=True, check=True, env=self.environment).stdout
            (self.root / "logs" / (name + "-baseline.patch")).write_bytes(diff)
            self.state["inputRevisions"][name] = {"commit": actual, "localDiffSHA256": hashlib.sha256(diff).hexdigest()}
            submodules = run_bounded([git, "-C", str(original), "submodule", "status", "--recursive"], timeout=30,
                                    capture_output=True, text=True, check=True, env=self.environment).stdout
            self.state["inputRevisions"][name]["submoduleStatus"] = submodules.splitlines()
            initialized = {}
            for line in submodules.splitlines():
                if line.startswith(("+", "U")):
                    raise ValueError("Initialized submodule differs from its pinned gitlink: " + name)
                if line.startswith(" "):
                    revision, relative = line[1:].split()[:2]
                    initialized[relative] = revision
            required = {"FEX": FEX_SUBMODULES, "dxmt": DXMT_SUBMODULES}.get(name, {})
            if any(initialized.get(path) != pin for path, pin in required.items()):
                raise ValueError(f"An enabled {name} dependency is missing or differs from its source pin")
            print(f"[native build] snapshot {name}", flush=True)
            baseline = tree_digest(original)
            shutil.copytree(original, self.source / name, symlinks=True,
                            ignore=shutil.ignore_patterns(".git", "__pycache__"))
            # Source symlinks must remain inside this copied source snapshot.
            for current, dirs, files in os.walk(self.source / name, followlinks=False):
                for entry in (*dirs, *files):
                    path = Path(current) / entry
                    if path.is_symlink() and not path.resolve().is_relative_to(self.source / name):
                        raise ValueError("Copied source link escapes its isolated snapshot")
            if tree_digest(original) != baseline or tree_digest(self.source / name) != baseline:
                raise ValueError("Source changed during snapshot copying: " + name)
            self.state["inputRevisions"][name]["baselineTreeSHA256"] = baseline
        shutil.copytree(self.host_input, self.stage / "host", symlinks=False)
        self.snapshot_graphics()
        if self.args.seed_wine_cache:
            destination = self.build / "wine-arm64"
            self.run("seed-wine-cache", ["/bin/cp", "-cR", "-P", self.lab / "build/wine-arm64", destination], timeout=600)
            for current, dirs, files in os.walk(destination, followlinks=False):
                for entry in (*dirs, *files):
                    path = Path(current) / entry
                    if not path.is_symlink():
                        continue
                    target = os.readlink(path)
                    if target.startswith("/"):
                        if "/sources/wine-11.18/" in target:
                            replacement = self.source / "wine-11.18" / target.split("/sources/wine-11.18/", 1)[1]
                        elif "/build/wine-arm64/" in target:
                            replacement = destination / target.split("/build/wine-arm64/", 1)[1]
                        else:
                            raise ValueError("Cached Wine symlink points to an unknown external tree")
                        path.unlink()
                        path.symlink_to(os.path.relpath(replacement, path.parent))
                    if not path.resolve().is_relative_to(self.root):
                        raise ValueError("Cached Wine link escapes isolated output")
        self.apply_candidates(frozen)
        if self.reviewed_candidates:
            self.verify_native_candidates()
        self.state["snapshotSeal"] = seal_paths(self.root, self.snapshot_inputs())
        self.state["compileInputSeals"] = self.compile_inputs()
        self.record()

    def compile(self):
        start = self.args.resume_from if self.args.resume else "wine"
        if start == "package":
            return
        sdk = run_bounded(["/usr/bin/xcrun", "--no-cache", "--sdk", "macosx", "--show-sdk-path"],
                          timeout=30, capture_output=True, text=True, check=True, env=self.environment).stdout.strip()
        if any(character.isspace() for character in str(self.root)) or any(character.isspace() for character in sdk):
            raise ValueError("Wine build/SDK paths must be space-free")
        self.state["sdk"] = sdk
        flags = f"-O2 -arch arm64 -isysroot {sdk} -mmacosx-version-min=14.0 -ffile-prefix-map={self.root}=gamebridge-native"
        host = self.stage / "host"
        # A new SDK may expose pipe2 even when the deployment target predates it.
        # Select Wine's portable pipe + close-on-exec path at configure time.
        environment = dict(self.environment, CC="/usr/bin/clang", CXX="/usr/bin/clang++", SDKROOT=sdk, ac_cv_func_pipe2="no",
            CFLAGS=flags, CXXFLAGS=flags, OBJCFLAGS=flags,
            LDFLAGS=f"-arch arm64 -isysroot {sdk} -mmacosx-version-min=14.0", MACOSX_DEPLOYMENT_TARGET="14.0",
            GNUTLS_CFLAGS=f"-I{host}/include", GNUTLS_LIBS=f"-L{host}/lib -lgnutls",
            FREETYPE_CFLAGS=f"-I{host}/include/freetype2", FREETYPE_LIBS=f"-L{host}/lib -lfreetype")
        wine = self.build / "wine-arm64"
        wine.mkdir(exist_ok=True)
        if start == "wine":
            vulkan = next((host / "lib" / name for name in package.VULKAN_LOADERS
                           if (host / "lib" / name).is_file()), None)
            if vulkan:
                package.native_image(vulkan)
                # Wine uses dlopen, so the staged loader need not have a linker alias.
                environment["ac_cv_lib_soname_vulkan"] = vulkan.name
            self.run("wine-configure", [self.source / "wine-11.18/configure", "--enable-archs=arm64ec,aarch64,i386",
                "--with-mingw=clang", "--without-x", "--disable-tests",
                "--with-vulkan" if vulkan else "--without-vulkan", f"--prefix={self.stage / 'wine'}"],
                cwd=wine, environment=environment)
            # Cached objects are useful as a configure/bootstrap seed, but cannot
            # establish compiler/flag provenance for the final provider.
            self.run("wine-clean", ["/usr/bin/make", "clean"], cwd=wine, environment=environment)
            self.run("wine-build-all", ["/usr/bin/make", f"-j{self.args.workers}"], cwd=wine,
                     environment=environment, timeout=4 * 3600)
            self.run("wine-install", ["/usr/bin/make", "install-lib"], cwd=wine, environment=environment)
            self.run("portable-loader-link", self.portable_loader_command(sdk, wine), cwd=wine)
            if self.native_mode:
                self.run("portable-loader-static-layout", ["/usr/bin/otool", "-hv", "-l",
                    wine / "loader/wine-16k-standard"], timeout=30)
            self.seal_phase("wine")
        cmake = self.tools / "lib/python3.9/site-packages/cmake/data/bin/cmake"
        ninja = self.tools / "bin/ninja"
        fex_source = self.source / "FEX"
        if start in ("wine", "fex"):
            for variant, triple, target in (
                ("arm64ec", "arm64ec-w64-mingw32", "arm64ecfex"),
                ("wow64", "aarch64-w64-mingw32", "wow64fex"),
            ):
                fex_build = self.build / f"fex-{variant}"
                self.run(f"fex-{variant}-configure", [cmake, "-S", fex_source, "-B", fex_build, "-G", "Ninja",
                    "-DCMAKE_BUILD_TYPE=Release", f"-DCMAKE_MAKE_PROGRAM={ninja}",
                    f"-DCMAKE_TOOLCHAIN_FILE={fex_source / 'Data/CMake/toolchain_mingw.cmake'}",
                    f"-DMINGW_TRIPLE={triple}", "-DTUNE_CPU=none", "-DENABLE_LTO=OFF",
                    "-DBUILD_TESTING=OFF", "-DBUILD_FEXCONFIG=OFF", "-DBUILD_THUNKS=OFF",
                    "-DENABLE_JEMALLOC_GLIBC_ALLOC=OFF", "-DENABLE_CCACHE=OFF", "-DENABLE_OFFLINE_TELEMETRY=OFF",
                    f"-DPython_EXECUTABLE={self.args.generator_python}", f"-DOVERRIDE_HASH={FEX_SHA}",
                    "-DOVERRIDE_VERSION=GameBridge-pinned", "-DCMAKE_SHARED_LINKER_FLAGS=-Wl,--section-alignment=16384"], timeout=600)
                self.run(f"fex-{variant}-build", [cmake, "--build", fex_build, "--target", target, "--parallel", str(self.args.workers)], timeout=3600)
            self.seal_phase("fex")
        cross = self.root / "dxmt-cross.txt"
        metal = metal_toolchain(self.args.metal_toolchain)
        self.state["metalToolchain"] = {"path": str(metal), "binaries": {
            name: sha256(metal / "usr/bin" / name) for name in ("metal", "metallib")}}
        # Meson's generators expect xcrun's argument shape. Resolve only these
        # two existing shader compilers; never download a component or dispatch
        # arbitrary programs through this wrapper.
        metal_driver = self.root / "metal-xcrun.py"
        metal_driver.write_text("import os, sys\n" +
            "if len(sys.argv) < 4 or sys.argv[1:3] != ['-sdk', 'macosx'] or sys.argv[3] not in ('metal', 'metallib'):\n" +
            "    sys.exit('Only local macOS Metal compilation is supported')\n" +
            f"binary = os.path.join({str(metal / 'usr/bin')!r}, sys.argv[3])\n" +
            "arguments = sys.argv[4:]\n" +
            "if sys.argv[3] == 'metal':\n" +
            f"    arguments += [{'-fmodules-cache-path=' + str(self.root / 'modules/metal')!r}]\n" +
            "    if not any(argument.startswith(('--target=', '-target')) for argument in arguments):\n" +
            "        arguments += ['--target=air64-apple-macos14.0']\n" +
            "os.execv(binary, [binary, *arguments])\n")
        metal_command = f"xcrun = {[sys.executable, str(metal_driver)]!r}\n"
        def write_cross(path, triple, family, cpu):
            binaries = [("c", "clang"), ("cpp", "clang++"), ("ar", "ar"), ("strip", "strip"), ("windres", "windres")]
            path.write_text("[binaries]\n" + "\n".join(
                f"{key} = '{self.mingw / (triple + '-w64-mingw32-' + value)}'" for key, value in binaries) +
                "\n" + metal_command + "[built-in options]\nc_link_args = ['-Wl,--section-alignment=16384', '-static']\n"
                "cpp_link_args = ['-Wl,--section-alignment=16384', '-static']\n"
                "[properties]\nneeds_exe_wrapper = true\n[host_machine]\nsystem = 'windows'\n"
                f"cpu_family = '{family}'\ncpu = '{cpu}'\nendian = 'little'\n")
        write_cross(cross, "arm64ec", "aarch64", "aarch64")
        native = self.root / "dxmt-native.txt"
        native.write_text("[binaries]\nc = '/usr/bin/clang'\ncpp = '/usr/bin/clang++'\n" + metal_command +
            "[built-in options]\n" + "\n".join(f"{name} = {arguments!r}" for name, arguments in (
                ("c_args", ["-arch", "arm64", "-isysroot", sdk, "-mmacosx-version-min=14.0"]),
                ("cpp_args", ["-arch", "arm64", "-isysroot", sdk, "-mmacosx-version-min=14.0"]),
                ("c_link_args", ["-arch", "arm64", "-isysroot", sdk, "-mmacosx-version-min=14.0"]),
                ("cpp_link_args", ["-arch", "arm64", "-isysroot", sdk, "-mmacosx-version-min=14.0"]))) + "\n")
        meson_environment = dict(self.environment, SDKROOT=sdk, MACOSX_DEPLOYMENT_TARGET="14.0",
            PYTHONPATH=str(self.tools / "lib/python3.9/site-packages"), CFLAGS="", CXXFLAGS="", OBJCFLAGS="", LDFLAGS="")
        meson = [sys.executable, "-m", "mesonbuild.mesonmain"]
        variants = [("dxmt", "dxmt-arm64ec", cross)]
        if self.dxmt_x86:
            cross32 = self.root / "dxmt-x86-cross.txt"
            write_cross(cross32, "i686", "x86", "i686")
            variants.append(("dxmt-x86", "dxmt-i686", cross32))
        for name, build_folder, cross_file in variants:
            dxmt = self.build / build_folder
            self.run(name + "-configure", [*meson, "setup", *(["--wipe"] if dxmt.exists() else []),
                dxmt, self.source / "dxmt", f"--cross-file={cross_file}", f"--native-file={native}",
                "--buildtype=release", f"--prefix={self.stage / 'dxmt'}", f"-Dnative_llvm_path={self.lab / 'stage/llvm15'}",
                f"-Dwine_build_path={wine}", "-Dwine_builtin_dll=true", "-Dpage_size=16384"], environment=meson_environment)
            self.run(name + "-build", [ninja, "-C", dxmt, f"-j{self.args.workers}"], environment=meson_environment, timeout=3600)
            self.run(name + "-install", [*meson, "install", "-C", dxmt, "--no-rebuild"], environment=meson_environment)
        if self.dxmt_x86 and not all((self.stage / "dxmt/i386-windows" / dll).is_file() for dll in package.DXMT_DLLS):
            raise ValueError("DXMT build did not produce all required 32-bit DLLs")
        self.seal_phase("dxmt")

    def portable_loader_command(self, sdk, wine):
        command = ["/usr/bin/clang", "-arch", "arm64", "-isysroot", sdk,
                   "-mmacosx-version-min=14.0", "-o", wine / "loader/wine-16k-standard", "loader/main.o"]
        if self.native_mode:
            command.append("-Wl,-x86_64_layout_emulation")
        return [*command, "-Wl,-segalign,0x4000,-pagezero_size,0x100000000,-sectcreate,__TEXT,__info_plist,loader/wine_info.plist"]

    def package(self):
        self.verify_snapshot()
        for phase in PHASE_ARTIFACTS:
            self.verify_phase(phase)
        # Relocation and signing mutate bytes. Keep the verified compiler/install
        # products pristine so an interrupted package can start from them again.
        package_stage = Path(tempfile.mkdtemp(prefix="package-stage-", dir=self.root))
        for name in ("wine", "dxmt", "host"):
            shutil.copytree(self.stage / name, package_stage / name, symlinks=True)
        graphics = None
        if self.graphics_input:
            graphics = package_stage / "vkd3d"
            shutil.copytree(self.stage / "vkd3d", graphics, symlinks=True)
            if tree_digest(graphics) != self.state["snapshotSeal"]["artifacts"]["stage/vkd3d"]:
                raise ValueError("VKD3D input changed during packaging")
        loader = package_stage / "wine-16k-standard"
        shutil.copyfile(self.build / "wine-arm64/loader/wine-16k-standard", loader)
        loader.chmod(0o755)
        self.state["packagingStage"] = str(package_stage)
        self.record()
        images = {}
        for directory in (package_stage / "wine", package_stage / "dxmt", package_stage / "host"):
            for path in directory.rglob("*"):
                if path.is_file() and not path.is_symlink():
                    parsed = package.parse_macho(path)
                    if parsed is not None:
                        images[path] = parsed["slices"][0]
        by_name = {}
        for path in images:
            by_name.setdefault(path.name, []).append(path)
        # Shared-library version aliases are safe input file links, but their
        # load-command basenames may differ from the canonical staged filename.
        for directory in (package_stage / "wine", package_stage / "dxmt", package_stage / "host"):
            for path in directory.rglob("*"):
                if path.is_symlink() and path.is_file():
                    target = path.resolve()
                    if not target.is_relative_to(directory.resolve()):
                        raise ValueError("Staged image alias escapes its own input tree")
                    if target in images:
                        by_name.setdefault(path.name, []).append(target)
        for index, (path, image) in enumerate(images.items()):
            command = ["/usr/bin/install_name_tool"]
            if image["install_id"]:
                command += ["-id", "@loader_path/" + path.name]
            for dependency in image["dependencies"]:
                if package.system_path(dependency):
                    continue
                matches = list(dict.fromkeys(by_name.get(Path(dependency).name, [])))
                if len(matches) != 1:
                    raise ValueError("Non-system dependency has no unique staged image: " + dependency)
                command += ["-change", dependency, "@loader_path/" + os.path.relpath(matches[0], path.parent)]
            keep_host_rpath = path == package_stage / package.WIN32U_UNIXLIB and any(
                (package_stage / "host/lib" / name).is_file() for name in package.VULKAN_LOADERS)
            for rpath in image["rpaths"]:
                if not keep_host_rpath or rpath != package.VULKAN_HOST_RPATH:
                    command += ["-delete_rpath", rpath]
            if keep_host_rpath and package.VULKAN_HOST_RPATH not in image["rpaths"]:
                command += ["-add_rpath", package.VULKAN_HOST_RPATH]
            if len(command) > 1:
                self.run(f"relocate-{index}", [*command, path], timeout=30)
            self.run(f"sign-{index}", ["/usr/bin/codesign", "--force", "--sign", "-", path], timeout=30)
        # The regular portable loader is packaged at bin/wine; no runtime is invoked.
        self.run("sign-portable-loader", ["/usr/bin/codesign", "--force", "--sign", "-", loader], timeout=30)
        license_paths = []
        for name, license in (("Wine", self.source / "wine-11.18/LICENSE"),
                              ("FEX", self.source / "FEX/LICENSE"), ("DXMT", self.source / "dxmt/LICENSE")):
            destination = package_stage / "host/share/licenses" / (name + "-LICENSE")
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(license, destination)
            license_paths.append("host/share/licenses/" + destination.name)
        if self.notice_materials:
            report = json.loads((self.notice_materials / "source-materials.json").read_text())
            if report.get("kind") != "gamebridge-native-source-materials":
                raise ValueError("Expected inventoried native source/notice materials")
            for folder in ("Notices", "NoticeSources"):
                original = self.notice_materials / folder
                destination = package_stage / "host/share/licenses" / folder
                shutil.copytree(original, destination, symlinks=False)
                license_paths += ["host/share/licenses/" + path.relative_to(destination.parent).as_posix()
                                  for path in sorted(destination.rglob("*")) if path.is_file()]
            self.state["sourceClosureEstablished"] = False
            self.state["noticeMaterialsReportSHA256"] = sha256(self.notice_materials / "source-materials.json")
        version = "0.3.0-native.20261012"
        if self.native_mode:
            version = "0.3.1-native.4k-x18.20261012"
        elif self.additional_candidates:
            version = "0.3.1-native.x18.20261012"
        if self.dxmt_x86:
            version += ".dxmt32"
        if graphics:
            version += ".vk-" + self.state["snapshotSeal"]["artifacts"]["stage/vkd3d"][:12]
        arguments = argparse.Namespace(wine_stage=package_stage / "wine", portable_loader=loader, vkd3d_stage=graphics,
            fex_dll=self.build / "fex-arm64ec/Bin/libarm64ecfex.dll", dxmt_stage=package_stage / "dxmt",
            host_stage=package_stage / "host", output=self.root / "provider",
            wow64_fex_dll=self.build / "fex-wow64/Bin/libwow64fex.dll",
            version=version + ".wow64",
            archive=True, shipping=False, export=False)
        self.state["activePhase"] = "provider-inspection"
        self.record()
        inspected = package.inspect_inputs(arguments)
        if graphics and "vkd3d-d3d12-metal" not in inspected["manifest"]["graphicsCapabilities"]:
            raise ValueError("The VKD3D stage requires a host stage with KosmicKrisp and Wine Vulkan support")
        inspected["manifest"]["licenseRelativePaths"] = license_paths
        if self.reviewed_candidates:
            evidence = {"sourceCandidates": self.state["sourceCandidates"]}
            if self.native_mode:
                evidence["strategy"] = native_strategy()
            inspected["manifest"]["nativeCandidateBuild"] = evidence
            inspected["receipt"]["nativeCandidateBuild"] = evidence
        inspected["manifest_bytes"] = (json.dumps(inspected["manifest"], indent=2, sort_keys=True) + "\n").encode()
        self.state["activePhase"] = "provider-assembly"
        self.record()
        self.state["provider"] = package.prepare_package(inspected, archive=True)
        self.state["providerMinimumOS"] = inspected["manifest"]["minOS"]
        self.record()

    def execute(self):
        def stop(signum, frame):
            if signum == signal.SIGINT:
                raise KeyboardInterrupt
            raise SystemExit(128 + signum)
        with OutputLock(self.root) as self.lock, signal_handlers(stop):
            try:
                self.snapshot()
                self.compile()
                self.package()
                self.state["state"] = "built-experimental"
            except BaseException as error:
                self.state.update(state="cancelled" if isinstance(error, (KeyboardInterrupt, SystemExit)) else "failed", error=str(error))
                raise
            finally:
                if self.owns_output:
                    self.state.update(activePhase=None, finishedAtUTC=datetime.now(timezone.utc).isoformat())
                    self.record()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", action="store_true")
    parser.add_argument("--resume", action="store_true", help="Reconfigure/rebuild a stopped recipe-owned snapshot; never skip completed checks")
    parser.add_argument("--resume-from", choices=("wine", "fex", "dxmt", "package"), default="wine",
                        help="First phase to repeat; requires verified earlier steps in the same stopped snapshot")
    parser.add_argument("--input-lab", type=Path, default=WORKSPACE / "work/gamebridge-wine-fex")
    parser.add_argument("--dxmt-x86", action="store_true", help="Also build DXMT for 32-bit Windows/WoW64")
    parser.add_argument("--vkd3d-stage", type=Path, help="Local VKD3D-Proton and DXVK stage for a Vulkan-enabled provider")
    parser.add_argument("--host-stage", type=Path, help="Verified existing host libraries; copied into the isolated build")
    parser.add_argument("--notice-materials", type=Path, help="Inventoried offline notices; copied into the private provider, without a source-closure claim")
    parser.add_argument("--output-dir", type=Path, default=WORKSPACE / "GameBridge/.build-artifacts/native-provider-build")
    parser.add_argument("--workers", type=int, choices=range(1, 9), default=4)
    parser.add_argument("--seed-wine-cache", action="store_true", help="Clone and reconfigure the existing object cache only inside the new output")
    candidates = parser.add_mutually_exclusive_group()
    candidates.add_argument("--native-mode-candidates", action="store_true",
                        help="Append frozen reviewed 4KB-process/x18 candidates only in a new private snapshot; runtime remains unverified")
    candidates.add_argument("--portable-x18", action="store_true",
                            help="Append the reviewed portable x18 restore candidate")
    parser.add_argument("--build-tools", type=Path, help="Existing CMake, Ninja and Meson tool prefix")
    parser.add_argument("--metal-toolchain", type=Path, help="Existing Metal.xctoolchain component; no installation or download")
    parser.add_argument("--generator-python", type=Path,
        default=Path.home() / ".cache/codex-runtimes/codex-primary-runtime/dependencies/python/bin/python3.12")
    args = parser.parse_args()
    if not args.build:
        print(json.dumps(plan(args), indent=2))
        return
    Build(args).execute()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("Native compilation cancelled; owned compiler groups cleaned up.", file=sys.stderr)
        sys.exit(130)
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)

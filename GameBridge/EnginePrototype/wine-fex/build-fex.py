#!/usr/bin/env python3
"""Reproduce the pinned Windows ARM64EC FEX module; one compiler worker.

This does not build a Darwin Wine loader or install anything into a game prefix.
The LLVM-MinGW archive was downloaded from its official release and checked
against the SHA256 digest supplied by GitHub (toolchain-manifest.json).
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from process_group import run_bounded

FEX_SHA = "177542e673b1f7d2179307c176ac8dd696784bed"
SUBMODULES = ["External/rpmalloc", "External/unordered_dense", "External/xxhash",
              "External/fmt", "External/range-v3", "Source/Common/cpp-optparse"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("phase", choices=["prepare", "configure", "build"])
    parser.add_argument("--align16k", action="store_true",
                        help="Separate sections on 16 KB boundaries to match Apple Silicon host pages")
    args = parser.parse_args()
    workspace = Path(__file__).resolve().parents[3]
    lab = (workspace / "work/gamebridge-wine-fex").resolve()
    if not lab.is_relative_to(Path.home() / "Library/Application Support/GameBridge/Development"):
        raise SystemExit("Build output must remain outside iCloud in GameBridge Development")
    source = lab / "sources/FEX"
    variant = "fex-16k" if args.align16k else "fex"
    build = lab / ("build/fex-arm64ec-16k" if args.align16k else "build/fex-arm64ec")
    tools = workspace / "work/gamebridge-metal-lab/build-tools"
    cmake = tools / "lib/python3.9/site-packages/cmake/data/bin/cmake"
    ninja = tools / "bin/ninja"
    mingw = lab / "toolchains/llvm-mingw-20260908-ucrt-macos-universal/bin"
    git = Path.home() / ".cache/codex-runtimes/codex-primary-runtime/dependencies/bin/fallback/git"
    env = os.environ.copy()
    env.update(PATH=os.pathsep.join([str(mingw), str(git.parent),
                                    str(Path(sys.executable).parent), env.get("PATH", "")]),
               GIT_TERMINAL_PROMPT="0", CMAKE_BUILD_PARALLEL_LEVEL="1")
    if subprocess.check_output([str(git), "-C", str(source), "rev-parse", "HEAD"],
                               text=True).strip() != FEX_SHA:
        raise SystemExit("FEX checkout is not the pinned revision")
    status = subprocess.check_output(
        [str(git), "-C", str(source), "status", "--porcelain", "--untracked-files=normal"],
        text=True, timeout=30)
    source_diff = subprocess.check_output([str(git), "-C", str(source), "diff", "HEAD"], timeout=30)
    if any(line.startswith("??") for line in status.splitlines()):
        raise SystemExit("Untracked FEX sources must be recorded before building")
    (lab / "logs").mkdir(parents=True, exist_ok=True)
    result = {"phase": args.phase, "variant": variant, "source_sha": FEX_SHA, "workers": 1,
              "source_status": status.splitlines(),
              "source_diff_sha256": hashlib.sha256(source_diff).hexdigest(),
              "phase_passed": False, "wine_fex_runtime_verified": False,
              "cs2_verified": False}
    result["tools"] = {}
    for name, path in {"script": Path(__file__), "helper": Path(__file__).with_name("process_group.py"), "cmake": cmake, "ninja": ninja,
                       "compiler": mingw / "clang"}.items():
        with path.open("rb") as stream:
            result["tools"][name] = {"path": str(path.resolve()),
                                     "sha256": hashlib.file_digest(stream, "sha256").hexdigest()}
    if args.phase != "prepare":
        submodules = subprocess.check_output(
            [str(git), "-C", str(source), "submodule", "status", "--", *SUBMODULES],
            text=True, timeout=30).splitlines()
        if any(not line.startswith(" ") for line in submodules):
            raise SystemExit("Required FEX submodule is missing or differs from its pin")
        result["submodules"] = submodules
    if args.phase == "prepare":
        command = [str(git), "-C", str(source), "-c", "credential.helper=",
                   "submodule", "update", "--init", "--depth=1", "--jobs=1", "--", *SUBMODULES]
        timeout = 600
    elif args.phase == "configure":
        command = [str(cmake), "-S", str(source), "-B", str(build), "-G", "Ninja",
                   "-DCMAKE_BUILD_TYPE=Release", f"-DCMAKE_MAKE_PROGRAM={ninja}",
                   f"-DCMAKE_TOOLCHAIN_FILE={source / 'Data/CMake/toolchain_mingw.cmake'}",
                   "-DMINGW_TRIPLE=arm64ec-w64-mingw32", "-DTUNE_CPU=none",
                   "-DENABLE_LTO=OFF", "-DBUILD_TESTING=OFF", "-DBUILD_FEXCONFIG=OFF",
                   "-DBUILD_THUNKS=OFF", "-DENABLE_JEMALLOC_GLIBC_ALLOC=OFF",
                   "-DENABLE_CCACHE=OFF", "-DENABLE_OFFLINE_TELEMETRY=OFF",
                   f"-DPython_EXECUTABLE={sys.executable}",
                   f"-DGIT_EXECUTABLE={git}",
                   f"-DCMAKE_INSTALL_PREFIX={lab / 'stage/fex-arm64ec'}",
                   "-DCMAKE_INSTALL_LIBDIR=lib/wine/aarch64-windows"]
        if args.align16k:
            # A 4 KB layout places code and relocated data in one 16 KB host page.
            command.append("-DCMAKE_SHARED_LINKER_FLAGS=-Wl,--section-alignment=16384")
        timeout = 180
    else:
        command = [str(cmake), "--build", str(build), "--target", "arm64ecfex", "--parallel", "1"]
        timeout = 3600
    result["command"] = command
    log_path = lab / "logs" / (variant + "-" + args.phase + ".log")
    result["log"] = str(log_path)
    patch_path = lab / "logs" / (variant + "-" + args.phase + "-source.patch")
    patch_path.write_bytes(source_diff)
    result["source_patch"] = str(patch_path)
    print(f"FEX {args.phase} ({variant}); one worker; log: {log_path}", flush=True)
    start = time.monotonic()
    with log_path.open("w") as log:
        try:
            completed = run_bounded(command, env=env, stdout=log,
                                       stderr=subprocess.STDOUT, timeout=timeout)
            result["returncode"] = completed.returncode
        except (OSError, subprocess.TimeoutExpired) as error:
            result.update(returncode=1, error=str(error))
    result["seconds"] = round(time.monotonic() - start, 3)
    result["phase_passed"] = result["returncode"] == 0
    final_diff = subprocess.check_output([str(git), "-C", str(source), "diff", "HEAD"], timeout=30)
    result["inputs_unchanged"] = final_diff == source_diff
    if not result["inputs_unchanged"]:
        result.update(phase_passed=False, returncode=1, error="FEX source changed during build")
    if result["phase_passed"] and args.phase == "prepare":
        result["submodules"] = subprocess.check_output(
            [str(git), "-C", str(source), "submodule", "status", "--", *SUBMODULES],
            text=True).splitlines()
        (lab / "source-manifest.json").write_text(json.dumps(result, indent=2) + "\n")
    if result["phase_passed"] and args.phase == "build":
        dll = build / "Bin/libarm64ecfex.dll"
        if dll.exists():
            data = dll.read_bytes()
            result["artifact"] = {"path": str(dll), "bytes": len(data),
                                  "sha256": hashlib.sha256(data).hexdigest()}
            pe = int.from_bytes(data[0x3c:0x40], "little")
            inspection = subprocess.run([str(mingw / "llvm-readobj"), "--file-headers", "--coff-exports", str(dll)],
                                        capture_output=True, text=True, timeout=30, check=True)
            required = set(re.findall(r"^  (\w+)",
                (source / "Source/Windows/ARM64EC/libarm64ecfex.def").read_text(), re.M))
            actual = set(re.findall(r"^  Name: (\w+)", inspection.stdout, re.M))
            # LLVM resolves ARM64EC metadata even when the PE compatibility
            # machine field uses AMD64. Do not accept AMD64 alone as evidence.
            machine = int.from_bytes(data[pe+4:pe+6], "little")
            if (data[:2] != b"MZ" or data[pe:pe+4] != b"PE\0\0" or
                machine not in (0xA641, 0x8664) or
                "Format: COFF-ARM64EC\n" not in inspection.stdout or not required <= actual or
                (args.align16k and "SectionAlignment: 16384\n" not in inspection.stdout)):
                result.update(phase_passed=False, returncode=1,
                              error="FEX DLL architecture or exports do not match ARM64EC requirements")
            else:
                result["artifact"].update(machine="ARM64EC", pe_compatibility_machine=hex(machine),
                                           exports=sorted(actual))
        else:
            result.update(phase_passed=False, returncode=1, error="Expected DLL is missing")
    (lab / (variant + "-" + args.phase + "-result.json")).write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2), flush=True)
    return result["returncode"]


if __name__ == "__main__":
    sys.exit(main())

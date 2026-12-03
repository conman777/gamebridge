#!/usr/bin/env python3
"""Build LLVM 15 libraries for arm64 macOS, as needed by DXMT's shader converter.

DXMT (Direct3D 11/10 -> Metal) converts DXBC shaders to Apple's AIR, which is
LLVM bitcode, and links LLVM statically on the native side. Only libraries are
built: no tools, no code-generation targets. Source is the pinned
llvmorg-15.0.7 tree already in the Metal lab; the install goes to
work/gamebridge-wine-fex/stage/llvm15.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
from process_group import run_bounded


def publish_stage(installed_stage, stage):
    stage.parent.mkdir(parents=True, exist_ok=True)
    candidate = Path(tempfile.mkdtemp(prefix=f".{stage.name}-publish-", dir=stage.parent))
    previous = candidate.with_name(candidate.name + "-previous")
    try:
        shutil.copytree(installed_stage, candidate, dirs_exist_ok=True)
        if stage.exists() or stage.is_symlink():
            stage.rename(previous)
        try:
            candidate.rename(stage)
        except OSError:
            if previous.exists() or previous.is_symlink():
                previous.rename(stage)
            raise
        if previous.is_symlink():
            try:
                previous.unlink()
            except OSError:
                pass
        else:
            shutil.rmtree(previous, ignore_errors=True)
    finally:
        # If rollback itself fails, keep the previous directory for recovery.
        shutil.rmtree(candidate, ignore_errors=True)


def main():
    root = Path(__file__).resolve().parents[3]
    lab = root / "work/gamebridge-wine-fex"
    source = root / "work/gamebridge-metal-lab/sources/llvm-project-15.0.7/llvm"
    tools = root / "work/gamebridge-metal-lab/build-tools"
    cmake = tools / "lib/python3.9/site-packages/cmake/data/bin/cmake"
    ninja = tools / "bin/ninja"
    # Keep the object tree out of the "Application Support" path.
    build = Path.home() / "Library/Caches/GameBridge/llvm15-arm64-build"
    stage = lab / "stage/llvm15"
    logs = lab / "logs"
    for directory in (build, logs):
        directory.mkdir(parents=True, exist_ok=True)
    sdk = subprocess.check_output(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    env = {k: v for k, v in os.environ.items() if k in ("HOME", "USER", "TMPDIR", "LANG")}
    env.update(PATH=f"{tools / 'bin'}:/usr/bin:/bin:/usr/sbin:/sbin", SDKROOT=sdk)
    configure = [str(cmake), "-S", str(source), "-B", str(build), "-G", "Ninja",
                 f"-DCMAKE_MAKE_PROGRAM={ninja}", "-DCMAKE_BUILD_TYPE=Release",
                 f"-DCMAKE_INSTALL_PREFIX={stage}", "-DCMAKE_OSX_ARCHITECTURES=arm64",
                 f"-DCMAKE_OSX_SYSROOT={sdk}", "-DCMAKE_OSX_DEPLOYMENT_TARGET=14.0",
                 "-DCMAKE_C_COMPILER=/usr/bin/clang", "-DCMAKE_CXX_COMPILER=/usr/bin/clang++",
                 "-DLLVM_TARGETS_TO_BUILD=", "-DLLVM_ENABLE_PROJECTS=", "-DLLVM_ENABLE_ASSERTIONS=OFF",
                 "-DLLVM_ENABLE_RTTI=OFF", "-DLLVM_BUILD_TOOLS=OFF", "-DLLVM_INCLUDE_TESTS=OFF",
                 "-DLLVM_INCLUDE_BENCHMARKS=OFF", "-DLLVM_INCLUDE_EXAMPLES=OFF", "-DLLVM_INCLUDE_DOCS=OFF",
                 "-DLLVM_ENABLE_ZLIB=ON", "-DLLVM_ENABLE_ZSTD=OFF", "-DLLVM_ENABLE_LIBXML2=ON",
                 "-DLLVM_ENABLE_TERMINFO=ON"]
    result = {"source": str(source), "stage": str(stage), "steps": [], "complete": False}
    exit_status = 1
    try:
        # CMake's install honors DESTDIR without changing its configured prefix.
        # Validate fresh products before publishing over the previous stage.
        with tempfile.TemporaryDirectory(prefix="llvm15-install-", dir=build.parent) as destination:
            installed_stage = Path(destination) / stage.relative_to(stage.anchor)
            for name, command, timeout in (("configure", configure, 900),
                                           ("build", [str(ninja), "-C", str(build), "-j8"], 4 * 3600),
                                           ("install", [str(ninja), "-C", str(build), "install"], 1800)):
                log_path = logs / f"llvm15-{name}.log"
                start = time.monotonic()
                step = {"step": name}
                try:
                    with log_path.open("w") as log:
                        step_env = dict(env, DESTDIR=destination) if name == "install" else env
                        status = run_bounded(command, env=step_env, stdout=log, stderr=subprocess.STDOUT,
                                             timeout=timeout).returncode
                except subprocess.TimeoutExpired:
                    status = 124
                    step.update(timed_out=True, error=f"timed out after {timeout} seconds")
                except OSError as error:
                    status = 1
                    step["error"] = str(error)
                step.update(exit=status, seconds=round(time.monotonic() - start, 1))
                result["steps"].append(step)
                print(f"llvm15 {name}: exit {status} ({step['seconds']}s) log {log_path}", flush=True)
                if status:
                    result["error"] = f"{name} failed: {step.get('error', f'exit {status}')}"
                    exit_status = status if status > 0 else 1
                    break
            else:
                core = installed_stage / "lib/libLLVMCore.a"
                if not core.is_file():
                    result["error"] = "install did not produce lib/libLLVMCore.a"
                else:
                    result["arch"] = subprocess.check_output(["/usr/bin/lipo", "-archs", str(core)], text=True).strip()
                    if result["arch"] != "arm64":
                        result["error"] = f"expected arm64 LLVM libraries, got {result['arch']}"
                    else:
                        publish_stage(installed_stage, stage)
                        result["complete"] = True
                        exit_status = 0
    except (OSError, subprocess.CalledProcessError) as error:
        exit_status = 1
        result["complete"] = False
        result["error"] = str(error)
    (lab / "llvm15-build-result.json").write_text(json.dumps(result, indent=2) + "\n")
    return exit_status


if __name__ == "__main__":
    sys.exit(main())

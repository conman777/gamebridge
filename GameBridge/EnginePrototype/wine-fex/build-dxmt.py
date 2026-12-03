#!/usr/bin/env python3
"""Build DXMT (Direct3D 11/10 -> Metal) for the native ARM64 Wine engine.

One Meson cross build produces both halves: the Windows DLLs (d3d11, dxgi,
d3d10core, winemetal) as ARM64EC with llvm-mingw, and winemetal.so for arm64
macOS, linked against this engine's Wine build and the arm64 LLVM 15 from
build-llvm.py. Output installs to work/gamebridge-wine-fex/stage/dxmt in Wine's
builtin layout (aarch64-windows, aarch64-unix).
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
    source = lab / "sources/dxmt"
    llvm = lab / "stage/llvm15"
    wine_build = lab / "build/wine-arm64"
    mingw = lab / "toolchains/llvm-mingw-20260908-ucrt-macos-universal/bin"
    tools = root / "work/gamebridge-metal-lab/build-tools/bin"
    build = Path.home() / "Library/Caches/GameBridge/dxmt-arm64ec-build"
    stage = lab / "stage/dxmt"
    logs = lab / "logs"
    if not (llvm / "lib/libLLVMCore.a").exists():
        raise SystemExit("Build LLVM first (build-llvm.py)")
    logs.mkdir(parents=True, exist_ok=True)
    build.parent.mkdir(parents=True, exist_ok=True)

    cross = build.parent / "dxmt-arm64ec-cross.txt"
    cross.write_text(f"""[binaries]
c = '{mingw}/arm64ec-w64-mingw32-clang'
cpp = '{mingw}/arm64ec-w64-mingw32-clang++'
ar = '{mingw}/arm64ec-w64-mingw32-ar'
strip = '{mingw}/arm64ec-w64-mingw32-strip'
windres = '{mingw}/arm64ec-w64-mingw32-windres'

[built-in options]
# Separate sections on 16 KB boundaries: Apple silicon host pages are 16 KB.
# Link libc++/libunwind statically; llvm-mingw otherwise imports them as DLLs.
c_link_args = ['-Wl,--section-alignment=16384', '-static']
cpp_link_args = ['-Wl,--section-alignment=16384', '-static']

[properties]
needs_exe_wrapper = true

[host_machine]
system = 'windows'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
""")
    sdk = subprocess.check_output(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    env = {k: v for k, v in os.environ.items() if k in ("HOME", "USER", "TMPDIR", "LANG")}
    env.update(PATH=f"{tools}:{mingw}:/usr/bin:/bin:/usr/sbin:/sbin", SDKROOT=sdk)
    shutil.rmtree(build, ignore_errors=True)
    setup = [str(tools / "meson"), "setup", str(build), str(source), f"--cross-file={cross}",
             "--buildtype=release", f"--prefix={stage}", f"-Dnative_llvm_path={llvm}",
             f"-Dwine_build_path={wine_build}", "-Dwine_builtin_dll=true", "-Dpage_size=16384"]
    result = {"source": str(source), "stage": str(stage), "steps": [], "products": [], "complete": False}
    exit_status = 1
    try:
        # DESTDIR preserves the configured final prefix while making this install's
        # products independent of any previous successful build.
        with tempfile.TemporaryDirectory(prefix="dxmt-install-", dir=build.parent) as destination:
            installed_stage = Path(destination) / stage.relative_to(stage.anchor)
            for name, command, timeout in (("setup", setup, 600),
                                           ("build", [str(tools / "ninja"), "-C", str(build), "-j8"], 3 * 3600),
                                           ("install", [str(tools / "meson"), "install", "-C", str(build)], 600)):
                log_path = logs / f"dxmt-{name}.log"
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
                print(f"dxmt {name}: exit {status} ({step['seconds']}s) log {log_path}", flush=True)
                if status:
                    result["error"] = f"{name} failed: {step.get('error', f'exit {status}')}"
                    exit_status = status if status > 0 else 1
                    break
            else:
                expected = ("aarch64-unix/winemetal.so", *(
                    f"aarch64-windows/{name}.dll" for name in ("d3d11", "dxgi", "d3d10core", "winemetal")))
                missing = [name for name in expected if not (installed_stage / name).is_file()]
                so = installed_stage / "aarch64-unix/winemetal.so"
                if missing:
                    result["error"] = f"install did not produce {', '.join(missing)}"
                else:
                    # The unix libraries live in separate Wine build directories.
                    # Postprocess only the newly installed winemetal.so.
                    for directory in (wine_build / "dlls/winemac.drv", wine_build / "dlls/ntdll", wine_build / "dlls/win32u"):
                        subprocess.run(["/usr/bin/install_name_tool", "-add_rpath", str(directory), str(so)],
                                       check=True, capture_output=True)
                    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(so)], check=True, capture_output=True)
                    products = sorted(str(p.relative_to(installed_stage)) for p in installed_stage.rglob("*")
                                      if p.suffix in (".dll", ".so"))
                    publish_stage(installed_stage, stage)
                    result.update(products=products, complete=True)
                    exit_status = 0
    except (OSError, subprocess.CalledProcessError) as error:
        exit_status = 1
        result["complete"] = False
        result["error"] = str(error)
    (lab / "dxmt-build-result.json").write_text(json.dumps(result, indent=2) + "\n")
    print("\n".join(result["products"]))
    return exit_status


if __name__ == "__main__":
    sys.exit(main())

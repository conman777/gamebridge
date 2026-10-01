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
import time
from process_group import run_bounded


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
    result = {"source": str(source), "stage": str(stage), "steps": []}
    for name, command, timeout in (("setup", setup, 600),
                                   ("build", [str(tools / "ninja"), "-C", str(build), "-j8"], 3 * 3600),
                                   ("install", [str(tools / "meson"), "install", "-C", str(build)], 600)):
        log_path = logs / f"dxmt-{name}.log"
        start = time.monotonic()
        with log_path.open("w") as log:
            status = run_bounded(command, env=env, stdout=log, stderr=subprocess.STDOUT, timeout=timeout).returncode
        result["steps"].append({"step": name, "exit": status, "seconds": round(time.monotonic() - start, 1)})
        print(f"dxmt {name}: exit {status} ({result['steps'][-1]['seconds']}s) log {log_path}", flush=True)
        if status:
            break
    so = stage / "aarch64-unix/winemetal.so"
    if so.exists():
        # winemetal.so expects Wine's unix libraries beside it (an installed Wine). In this
        # engine's build tree they live in separate directories, so add them to its rpath
        # (win32u.so is needed indirectly, by winemac.so).
        for directory in (wine_build / "dlls/winemac.drv", wine_build / "dlls/ntdll", wine_build / "dlls/win32u"):
            subprocess.run(["/usr/bin/install_name_tool", "-add_rpath", str(directory), str(so)],
                           check=True, capture_output=True)
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(so)], check=True, capture_output=True)
    products = sorted(str(p.relative_to(stage)) for p in stage.rglob("*") if p.suffix in (".dll", ".so"))
    result["products"] = products
    (lab / "dxmt-build-result.json").write_text(json.dumps(result, indent=2) + "\n")
    print("\n".join(products))
    return 0 if any(p.endswith("winemetal.so") for p in products) else 1


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Build the native host boundary from clean Wine 11.18, one worker at a time."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time
from process_group import run_bounded

WINE_SHA = "7b3fff76fa5178f6ce0141b2c776afa2a822f101"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("phase", choices=["configure", "build-host", "build-pe-core", "build-support", "build-all", "version"])
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[3]
    # Preserve the no-space workspace symlink spelling for Autoconf/Make;
    # resolve only when checking that outputs physically stay outside iCloud.
    lab = root / "work/gamebridge-wine-fex"
    if not lab.resolve().is_relative_to(Path.home() / "Library/Application Support/GameBridge/Development"):
        raise SystemExit("Wine outputs must stay in local GameBridge Development")
    source = lab / "sources/wine-11.18"
    build = lab / "build/wine-arm64"
    build.mkdir(parents=True, exist_ok=True)
    git = Path.home() / ".cache/codex-runtimes/codex-primary-runtime/dependencies/bin/fallback/git"
    if subprocess.check_output([str(git), "-C", str(source), "rev-parse", "HEAD"], text=True).strip() != WINE_SHA:
        raise SystemExit("Wine revision differs from the pinned source")
    source_status = subprocess.check_output(
        [str(git), "-C", str(source), "status", "--porcelain", "--untracked-files=normal"],
        text=True, timeout=30)
    source_diff = subprocess.check_output([str(git), "-C", str(source), "diff", "HEAD"], timeout=30)
    if any(line.startswith("??") for line in source_status.splitlines()):
        raise SystemExit("Untracked Wine source files must be recorded before building")
    sdk_check = subprocess.run(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path"],
                               capture_output=True, text=True, timeout=30, check=True)
    sdk = sdk_check.stdout.strip()
    if any(c.isspace() for c in sdk):
        raise SystemExit("SDK path with whitespace requires a compiler wrapper")
    toolchain = lab / "toolchains/llvm-mingw-20260908-ucrt-macos-universal/bin"
    build_tools = root / "work/gamebridge-metal-lab/build-tools/bin"
    env = os.environ.copy()
    env.update(PATH=os.pathsep.join([str(toolchain), str(build_tools), str(git.parent),
                                    str(Path(sys.executable).parent), env.get("PATH", "")]),
               CC="/usr/bin/clang", CXX="/usr/bin/clang++",
               CFLAGS=f'-O2 -arch arm64 -isysroot {sdk}',
               CXXFLAGS=f'-O2 -arch arm64 -isysroot {sdk}',
               OBJCFLAGS=f'-O2 -arch arm64 -isysroot {sdk}',
               LDFLAGS=f'-arch arm64 -isysroot {sdk}',
               SDKROOT=sdk, GIT_TERMINAL_PROMPT="0", MAKEFLAGS="-j1", PWD=str(build))
    if args.phase == "configure":
        # No pkg-config here; point configure at the libraries build-host-libs.py staged.
        host = lab / "stage/host"
        if (host / "lib/libgnutls.30.dylib").exists():
            env.update(GNUTLS_CFLAGS=f"-I{host}/include", GNUTLS_LIBS=f"-L{host}/lib -lgnutls")
        freetype = (host / "lib/libfreetype.6.dylib").exists()
        if freetype:
            env.update(FREETYPE_CFLAGS=f"-I{host}/include/freetype2", FREETYPE_LIBS=f"-L{host}/lib -lfreetype")
        command = [str(source / "configure"), "--enable-archs=arm64ec,aarch64",
                   "--with-mingw=clang", "--without-x", "--disable-tests",
                   *([] if freetype else ["--without-freetype"]),
                   f"--prefix={lab / 'stage/wine-arm64'}"]
        timeout = 300
    elif args.phase == "build-host":
        command = ["/usr/bin/make", "-j1", "loader/wine", "dlls/ntdll/ntdll.so", "server/wineserver"]
        timeout = 1800
    elif args.phase == "build-pe-core":
        command = ["/usr/bin/make", "-j1", "dlls/ntdll/all", "dlls/kernelbase/all", "dlls/kernel32/all"]
        timeout = 1800
    elif args.phase == "build-all":
        # Every DLL and program (wineboot, services, explorer) for a real prefix.
        # Parallel: the whole tree takes hours with one worker.
        command = ["/usr/bin/make", "-j8"]
        env["MAKEFLAGS"] = "-j8"
        timeout = 4 * 3600
    elif args.phase == "build-support":
        command = ["/usr/bin/make", "-j1", "nls/all", "dlls/apisetschema/all"]
        timeout = 300
    else:
        # An isolated empty path prevents any accidental use of an existing game prefix.
        env.update(WINEPREFIX=str(lab / "prefixes/host-entry-check"), WINEDEBUG="-all")
        command = [str(build / "loader/wine"), "--version"]
        timeout = 20
    log_path = lab / "logs" / ("wine-" + args.phase + ".log")
    log_path.parent.mkdir(parents=True, exist_ok=True)
    compiler = Path(subprocess.check_output(["/usr/bin/xcrun", "--find", "clang"], text=True).strip())
    with compiler.open("rb") as stream:
        compiler_hash = hashlib.file_digest(stream, "sha256").hexdigest()
    patch_path = lab / "logs" / ("wine-" + args.phase + "-source.patch")
    patch_path.write_bytes(source_diff)
    result = {"phase": args.phase, "source_sha": WINE_SHA, "sdk": sdk,
              "source_status": source_status.splitlines(),
              "source_diff_sha256": hashlib.sha256(source_diff).hexdigest(),
              "script_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
              "process_helper_sha256": hashlib.sha256(Path(__file__).with_name("process_group.py").read_bytes()).hexdigest(),
              "compiler_sha256": compiler_hash, "source_patch": str(patch_path),
              "command": command, "workers": 8 if args.phase == "build-all" else 1, "phase_passed": False,
              "scope": "isolated Wine build targets; runtime execution unverified; font support omitted",
              "windows_fixture_verified": False, "wine_fex_dxmt_verified": False}
    print(f"Wine {args.phase}; one worker; log: {log_path}", flush=True)
    start = time.monotonic()
    with log_path.open("w") as log:
        try:
            run = run_bounded(command, cwd=build, env=env, stdout=log,
                                 stderr=subprocess.STDOUT, timeout=timeout)
            result["returncode"] = run.returncode
        except (OSError, subprocess.TimeoutExpired) as error:
            result.update(returncode=1, error=str(error))
    result.update(seconds=round(time.monotonic() - start, 3),
                  phase_passed=result["returncode"] == 0, log=str(log_path))
    final_diff = subprocess.check_output([str(git), "-C", str(source), "diff", "HEAD"], timeout=30)
    result["inputs_unchanged"] = final_diff == source_diff
    if not result["inputs_unchanged"]:
        result.update(phase_passed=False, returncode=1, error="Wine source changed during build")
    (lab / ("wine-" + args.phase + "-result.json")).write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2), flush=True)
    return result["returncode"] if result["returncode"] >= 0 else 1


if __name__ == "__main__":
    sys.exit(main())

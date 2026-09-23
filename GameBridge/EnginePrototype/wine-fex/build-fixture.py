#!/usr/bin/env python3
"""Build the account-free Windows integration fixture, not the macOS engine.

This uses the existing standalone Zig Windows cross-compiler and Windows headers.
It does not invoke Xcode, use an Apple SDK, or launch any Wine runtime.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time

from process_group import run_bounded


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def main():
    source = Path(__file__).resolve().parent
    workspace = source.parents[2]
    lab = (workspace / "work/gamebridge-wine-fex").resolve()
    local_root = Path.home() / "Library/Application Support/GameBridge/Development"
    if not lab.is_relative_to(local_root):
        raise SystemExit("Refusing to put build output outside local GameBridge Development")
    zig = workspace / "work/gamebridge-toolchain/zig-aarch64-macos-0.16.0/zig"
    out = lab / "fixture"
    out.mkdir(parents=True, exist_ok=True)
    exe = out / "gamebridge-integration.exe"
    temporary = out / "gamebridge-integration.pending.exe"
    # A failed or interrupted rebuild must not leave an older executable that a
    # later runner can mistake for the current source.
    temporary.unlink(missing_ok=True)
    exe.unlink(missing_ok=True)
    env = os.environ.copy()
    env.update(ZIG_GLOBAL_CACHE_DIR=str(lab / "zig-global-cache"),
               ZIG_LOCAL_CACHE_DIR=str(lab / "zig-local-cache"))
    command = [str(zig), "cc", "-target", "x86_64-windows-gnu", "-O2",
               "-mcpu=baseline", "-ffreestanding", "-fno-stack-protector",
               "-fms-extensions", "-fexceptions",
               "-nostdlib", "-isystem",
               str(zig.parent / "lib/libc/include/any-windows-any"),
               "-Wall", "-Wextra", "-Werror", "-Wl,--entry,entry",
               "-Wl,--subsystem,console", str(source / "integration.c"),
               "-lkernel32", "-luser32", "-lgdi32", "-o", str(temporary)]
    script = Path(__file__).resolve()
    helper = script.with_name("process_group.py")
    result = {"command": command, "build_passed": False,
              "fixture_runtime_verified": False, "wine_fex_dxmt_verified": False,
              "runtime_provider": "UNVERIFIED",
              "sources": {p.name: sha256(p)
                          for p in (source / "integration.c", source / "shaders.h")},
              "build_scripts": {script.name: sha256(script), helper.name: sha256(helper)},
              "compiler": {"path": str(zig), "bytes": zig.stat().st_size,
                           "sha256": sha256(zig)}}
    start = time.monotonic()
    with (out / "build.log").open("w") as log:
        try:
            run = run_bounded(command, timeout=180, env=env, stdout=log,
                              stderr=subprocess.STDOUT)
            result["returncode"] = run.returncode
        except (OSError, subprocess.TimeoutExpired) as error:
            result["error"] = str(error)
            result["returncode"] = 1
    result["seconds"] = round(time.monotonic() - start, 3)
    if result["returncode"] == 0:
        data = temporary.read_bytes()
        pe = int.from_bytes(data[0x3c:0x40], "little")
        if data[:2] != b"MZ" or data[pe:pe+6] != b"PE\0\0\x64\x86":
            result["error"] = "Compiler did not produce an AMD64 Windows PE"
            result["returncode"] = 1
        else:
            temporary.replace(exe)
            result.update(build_passed=True, path=str(exe), bytes=len(data),
                          sha256=hashlib.sha256(data).hexdigest(), machine="AMD64")
    (out / "build-result.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2))
    return result["returncode"]


if __name__ == "__main__":
    sys.exit(main())

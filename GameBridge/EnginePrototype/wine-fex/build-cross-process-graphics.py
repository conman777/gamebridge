#!/usr/bin/env python3
"""Plan or explicitly compile the account-free foreign-HWND Windows fixture.

Default invocation and --dry-run only print a JSON plan. They never create
directories, write receipts, invoke a compiler, or launch a fixture/runtime.
--build requires a separately selected --output-dir and runs only a bounded
Windows cross-compilation. This recipe never starts Wine, Steam, or a game.
"""

import sys

# Dry runs must not create Python bytecode files, including imported modules.
sys.dont_write_bytecode = True

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import time


def sha256(path):
    result = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def positive_timeout(value):
    try:
        timeout = int(value)
    except ValueError as error:
        raise argparse.ArgumentTypeError("timeout must be an integer") from error
    if not 1 <= timeout <= 300:
        raise argparse.ArgumentTypeError("timeout must be between 1 and 300 seconds")
    return timeout


def paths_and_plan(args):
    script = Path(__file__).resolve()
    directory = script.parent
    workspace = directory.parents[2]
    source = directory / "cross-process-graphics.c"
    compiler = (args.compiler or workspace / "work/gamebridge-toolchain/zig-aarch64-macos-0.16.0/zig")
    compiler = compiler.expanduser().resolve()
    output = args.output_dir.expanduser().resolve() if args.output_dir else None
    output_text = str(output) if output is not None else "<explicit-output-dir>"
    pending = str(output / "gamebridge-cross-process-graphics.pending.exe") if output else (
        output_text + "/gamebridge-cross-process-graphics.pending.exe")
    command = [
        str(compiler), "cc", "-target", "x86_64-windows-gnu", "-O2",
        "-mcpu=baseline", "-ffreestanding", "-fno-stack-protector",
        "-fms-extensions", "-fexceptions", "-nostdlib", "-isystem",
        str(compiler.parent / "lib/libc/include/any-windows-any"),
        "-Wall", "-Wextra", "-Werror", "-Wl,--entry,entry",
        "-Wl,--subsystem,console", str(source), "-lkernel32", "-luser32",
        "-o", pending,
    ]
    plan = {
        "mode": "build" if args.build else "dry-run",
        "fixture": "cross-process-graphics",
        "source": str(source),
        "output_dir": str(output) if output else None,
        "explicit_output_dir_required_for_build": True,
        "command": command,
        "timeout_seconds": args.timeout,
        "build_passed": False,
        "compiler_verified": False,
        "runtime_launched": False,
        "fixture_runtime_verified": False,
        "displayed_pixels_verified": False,
        "runtime_provider": "UNVERIFIED",
        "cache_environment": {
            "ZIG_GLOBAL_CACHE_DIR": output_text + "/zig-global-cache",
            "ZIG_LOCAL_CACHE_DIR": output_text + "/zig-local-cache",
            "TMPDIR": output_text + "/tmp",
            "TMP": output_text + "/tmp",
            "TEMP": output_text + "/tmp",
        },
        "runtime_requirement": "A future authorized run must inspect displayed pixels separately.",
    }
    return script, workspace, source, compiler, output, plan


def validate_build(parser, args, workspace, source, compiler, output):
    if output is None:
        parser.error("--build requires an explicit --output-dir")
    # Never write into the default development lab or its work-tree aliases.
    supplied_output = Path(os.path.abspath(args.output_dir.expanduser()))
    work = workspace / "work"
    lab = (work / "gamebridge-wine-fex").resolve()
    if supplied_output.is_relative_to(work) or output.is_relative_to(work.resolve()) or output.is_relative_to(lab):
        parser.error("--output-dir must be outside the work tree and the development lab")
    if output.is_relative_to(source.parent) or source.parent.is_relative_to(output):
        parser.error("--output-dir must be a dedicated directory outside the fixture source directory")
    if not source.is_file():
        parser.error("the fixture source is missing")
    if not compiler.is_file() or not os.access(compiler, os.X_OK):
        parser.error("--compiler must name an executable Zig cross-compiler")
    if not (compiler.parent / "lib/libc/include/any-windows-any").is_dir():
        parser.error("the selected Zig installation lacks Windows headers")
    if output.exists() and not output.is_dir():
        parser.error("--output-dir must be a directory")
    for name in ("gamebridge-cross-process-graphics.exe",
                 "gamebridge-cross-process-graphics.pending.exe", "build.log", "build-result.json"):
        path = output / name
        if path.exists() or path.is_symlink():
            parser.error("--output-dir already has a fixture artifact; choose a fresh output directory")
    # Redirected caches and temporary files may not escape the selected output.
    for name in ("zig-global-cache", "zig-local-cache", "tmp"):
        path = output / name
        if path.is_symlink() or (path.exists() and not path.is_dir()):
            parser.error("cache/temp paths in --output-dir must be ordinary directories")


def verify_amd64_pe(path):
    data = path.read_bytes()
    if len(data) < 64 or data[:2] != b"MZ":
        raise ValueError("compiler output is not a Windows PE executable")
    offset = int.from_bytes(data[0x3C:0x40], "little")
    if offset < 64 or offset + 26 > len(data) or data[offset:offset + 6] != b"PE\0\0\x64\x86":
        raise ValueError("compiler output is not an AMD64 Windows PE executable")
    optional_size = int.from_bytes(data[offset + 20:offset + 22], "little")
    if optional_size < 2 or offset + 24 + optional_size > len(data) or data[offset + 24:offset + 26] != b"\x0b\x02":
        raise ValueError("compiler output lacks a valid PE32+ optional header")
    return data


def build(args, script, source, compiler, output, result):
    # This branch is reached only after explicit --build and path validation.
    from process_group import run_bounded

    pending = output / "gamebridge-cross-process-graphics.pending.exe"
    executable = output / "gamebridge-cross-process-graphics.exe"
    helper = script.with_name("process_group.py")
    result["sources"] = {source.name: sha256(source)}
    result["build_scripts"] = {path.name: sha256(path) for path in (script, helper)}
    result["compiler"] = {"path": str(compiler), "sha256": sha256(compiler)}
    result["compiler_identity_recorded"] = True
    output.mkdir(parents=True, exist_ok=True)
    for name in ("zig-global-cache", "zig-local-cache", "tmp"):
        (output / name).mkdir(exist_ok=True)
    environment = os.environ.copy()
    environment.update(result["cache_environment"])
    started = time.monotonic()
    try:
        with (output / "build.log").open("x") as log:
            completed = run_bounded(result["command"], timeout=args.timeout,
                                    cwd=output, env=environment, stdin=subprocess.DEVNULL,
                                    stdout=log, stderr=subprocess.STDOUT)
        result["returncode"] = completed.returncode
        if completed.returncode == 0:
            data = verify_amd64_pe(pending)
            pending.replace(executable)
            result.update(build_passed=True, compiler_verified=True, executable=str(executable),
                          bytes=len(data), sha256=hashlib.sha256(data).hexdigest(), machine="AMD64")
    except (OSError, subprocess.TimeoutExpired, ValueError) as error:
        result["error"] = str(error)
        result["returncode"] = 1
    except KeyboardInterrupt:
        result["error"] = "compilation interrupted; the compiler process group was stopped"
        result["returncode"] = 130
    finally:
        if not result["build_passed"]:
            pending.unlink(missing_ok=True)
        result["seconds"] = round(time.monotonic() - started, 3)
        with (output / "build-result.json").open("x") as receipt:
            receipt.write(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2))
    return result["returncode"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true", help="print the passive plan (the default)")
    mode.add_argument("--build", action="store_true", help="explicitly opt in to bounded cross-compilation only")
    parser.add_argument("--output-dir", type=Path, help="dedicated build output, required only with --build")
    parser.add_argument("--compiler", type=Path, help="Zig executable; never invoked during a dry run")
    parser.add_argument("--timeout", type=positive_timeout, default=180, help="compiler limit in seconds (1-300)")
    args = parser.parse_args()
    script, workspace, source, compiler, output, result = paths_and_plan(args)
    if not args.build:
        print(json.dumps(result, indent=2))
        return 0
    validate_build(parser, args, workspace, source, compiler, output)
    return build(args, script, source, compiler, output, result)


if __name__ == "__main__":
    sys.exit(main())

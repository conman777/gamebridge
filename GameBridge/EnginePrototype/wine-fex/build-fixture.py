#!/usr/bin/env python3
"""Passively plan or explicitly cross-compile the combined Windows fixture.

--build uses an existing standalone Zig compiler and a fresh workspace output.
It snapshots integration.c/shaders.h, isolates temporary files and Zig caches,
checks source/tool identities before and after compilation, and verifies the
AMD64 PE32+ executable without executing it. No downloads, Wine, Steam, games,
provider modifications, prefixes, GUI, or runtime probes are involved.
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
import struct
import subprocess
import tempfile
import time

from native_support import signal_handlers
from process_group import run_bounded

SOURCE_DIR = Path(__file__).resolve().parent
WORKSPACE = SOURCE_DIR.parents[2]
SOURCES = ("integration.c", "shaders.h")
SCRIPT_NAMES = ("build-fixture.py", "process_group.py", "native_support.py", "prepare-native-provider.py")
HEADER_NAMES = ("windows.h", "d3d11.h", "dxgi.h")
MAX_INPUT_BYTES = 512 * 1024 * 1024
MAX_FIXTURE_BYTES = 64 * 1024 * 1024


def identity(path, *, maximum=MAX_INPUT_BYTES, allow_empty=False):
    path = Path(path)
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    digest = hashlib.sha256()
    try:
        before = os.fstat(descriptor)
        if not stat.S_ISREG(before.st_mode) or not (0 if allow_empty else 1) <= before.st_size <= maximum:
            raise ValueError("Build input must be a bounded nonempty regular file: " + str(path))
        with os.fdopen(descriptor, "rb", closefd=False) as stream:
            remaining = maximum + 1
            while remaining:
                block = stream.read(min(1024 * 1024, remaining))
                if not block:
                    break
                digest.update(block)
                remaining -= len(block)
            if remaining == 0:
                raise ValueError("Build input grew beyond its byte limit")
        after = os.fstat(descriptor)
        attributes = ("st_dev", "st_ino", "st_size", "st_mtime_ns", "st_ctime_ns")
        if any(getattr(before, key) != getattr(after, key) for key in attributes):
            raise ValueError("Build input changed while it was being hashed: " + str(path))
        return {"path": str(path), "resolved_path": str(path.resolve()), "bytes": after.st_size,
                "sha256": digest.hexdigest(), "device": after.st_dev, "inode": after.st_ino,
                "mtime_ns": after.st_mtime_ns, "ctime_ns": after.st_ctime_ns}
    finally:
        os.close(descriptor)


def sha256(path):
    """Streaming digest compatible with the system Python 3.9 interpreter."""
    return identity(path, allow_empty=True)["sha256"]


def save(path, result):
    descriptor, name = tempfile.mkstemp(prefix="." + path.name + "-", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w") as stream:
            stream.write(json.dumps(result, indent=2) + "\n")
        Path(name).replace(path)
    finally:
        Path(name).unlink(missing_ok=True)


def output_path(requested):
    path = Path(os.path.abspath(requested.expanduser()))
    allowed = WORKSPACE / "GameBridge/.build-artifacts"
    if path == allowed or not path.is_relative_to(allowed):
        raise ValueError("Fixture output must be a dedicated workspace .build-artifacts directory")
    if any(ancestor.is_symlink() for ancestor in (path, *path.parents)):
        raise ValueError("Fixture output must not traverse a symlink")
    return path


def plan(args):
    output = output_path(args.output_dir)
    compiler = Path(os.path.abspath(args.compiler.expanduser()))
    return {"recipe": "build-fixture", "schema_version": 1, "fixture": "native-combined",
            "executed": args.build, "output": str(output), "compiler_path": str(compiler),
            "source_paths": {name: str(SOURCE_DIR / name) for name in SOURCES},
            "target": "x86_64-windows-gnu", "runtime_launched": False,
            "launchesSteamOrGames": False, "downloads": False, "publishes": False,
            "phases": ["snapshot source files and hash source/tool inputs", "cross-compile only",
                       "verify AMD64 PE32+ and input stability", "write pinned local receipt"]}


def pe_identity(path):
    """Reuse the bounded passive PE parser, then require a file-backed code entry."""
    current = identity(path, maximum=MAX_FIXTURE_BYTES)
    specification = importlib.util.spec_from_file_location(
        "gamebridge_fixture_pe_inspector", SOURCE_DIR / "prepare-native-provider.py")
    inspector = importlib.util.module_from_spec(specification)
    specification.loader.exec_module(inspector)
    parsed = inspector.pe_identity(path, require_dll=False)
    if parsed["machine"] != 0x8664 or parsed["arm64ec"] or parsed["dll"] or parsed["resource_only"]:
        raise ValueError("Compiler did not produce an ordinary AMD64 executable PE32+ image")
    with path.open("rb") as stream:
        dos = stream.read(64)
        pe = struct.unpack_from("<I", dos, 0x3C)[0]
        stream.seek(pe)
        coff = stream.read(24)
        section_count = struct.unpack_from("<H", coff, 6)[0]
        optional_size = struct.unpack_from("<H", coff, 20)[0]
        optional = stream.read(optional_size)
        entry = struct.unpack_from("<I", optional, 16)[0]
        subsystem = struct.unpack_from("<H", optional, 68)[0]
        sections = stream.read(section_count * 40)
        code = []
        for index in range(section_count):
            _, _, address, raw_size, raw_offset, _, _, _, _, flags = struct.unpack_from("<8sIIIIIIHHI", sections, index * 40)
            if address <= entry < address + raw_size and flags & 0x20000020 == 0x20000020:
                code.append(raw_offset + entry - address)
        if entry == 0 or len(code) != 1 or code[0] >= current["bytes"] or subsystem != 3:
            raise ValueError("Fixture requires a file-backed executable entry point and console subsystem")
    if identity(path, maximum=MAX_FIXTURE_BYTES) != current:
        raise ValueError("Fixture changed during PE inspection")
    return {"machine": "AMD64", "format": "PE32+", "entry_rva": entry,
            "subsystem": "console", "section_count": section_count}


class FixtureBuild:
    def __init__(self, args):
        self.args = args
        self.specification = plan(args)
        self.root = Path(self.specification["output"])
        self.compiler = Path(self.specification["compiler_path"])
        self.headers = self.compiler.parent / "lib/libc/include/any-windows-any"
        self.owns_output = False
        self.executable = self.root / "gamebridge-integration.exe"
        self.pending = self.root / "gamebridge-integration.pending.exe"
        self.receipt = self.root / "build-result.json"
        self.log = self.root / "build.log"
        self.result = dict(self.specification, state="running", build_passed=False,
            fixture_runtime_verified=False, wine_fex_dxmt_verified=False, runtime_provider="UNVERIFIED",
            inputs_stable=False, started_at_utc=datetime.now(timezone.utc).isoformat())
        self.environment = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C",
            "TMPDIR": str(self.root / "tmp"), "ZIG_GLOBAL_CACHE_DIR": str(self.root / "zig-global-cache"),
            "ZIG_LOCAL_CACHE_DIR": str(self.root / "zig-local-cache"),
            "CLANG_MODULE_CACHE_PATH": str(self.root / "modules"),
            "GAMEBRIDGE_SAFE_MODE": "1", "PYTHONDONTWRITEBYTECODE": "1"}

    def inputs(self):
        values = {"source:" + name: identity(SOURCE_DIR / name, maximum=8 * 1024 * 1024) for name in SOURCES}
        values.update({"script:" + name: identity(SOURCE_DIR / name, maximum=8 * 1024 * 1024) for name in SCRIPT_NAMES})
        values["tool:zig"] = identity(self.compiler)
        values.update({"header:" + name: identity(self.headers / name, maximum=8 * 1024 * 1024) for name in HEADER_NAMES})
        return values

    def snapshot(self):
        if self.root.exists():
            raise ValueError("Choose a fresh fixture output; existing files and receipts are preserved")
        if self.compiler.name != "zig" or not os.access(self.compiler, os.X_OK):
            raise ValueError("Select an existing executable standalone Zig compiler with --compiler")
        input_roots = (SOURCE_DIR.resolve(), self.compiler.parent.resolve())
        if any(self.root.is_relative_to(path) or path.is_relative_to(self.root) for path in input_roots):
            raise ValueError("Fixture output may not overlap read-only source or compiler inputs")
        self.root.parent.mkdir(parents=True, exist_ok=True)
        self.root.mkdir()
        self.owns_output = True
        for name in ("sources", "tmp", "zig-global-cache", "zig-local-cache", "modules"):
            (self.root / name).mkdir()
        save(self.receipt, self.result)
        before = self.inputs()
        self.result.update(input_identities_before=before,
            sources={name: before["source:" + name]["sha256"] for name in SOURCES},
            build_scripts={name: before["script:" + name]["sha256"] for name in SCRIPT_NAMES},
            compiler=before["tool:zig"])
        self.result["source_snapshots"] = {}
        for name in SOURCES:
            destination = self.root / "sources" / name
            shutil.copyfile(SOURCE_DIR / name, destination)
            copied = identity(destination, maximum=8 * 1024 * 1024)
            if copied["sha256"] != before["source:" + name]["sha256"]:
                raise ValueError("Fixture source changed while it was being snapshotted")
            destination.chmod(0o444)
            self.result["source_snapshots"][name] = {"path": str(destination), "sha256": copied["sha256"]}
        save(self.receipt, self.result)

    def compile(self):
        command = [str(self.compiler), "cc", "-target", "x86_64-windows-gnu", "-O2",
            "-mcpu=baseline", "-ffreestanding", "-fno-stack-protector", "-fms-extensions", "-fexceptions",
            "-nostdlib", "-isystem", str(self.headers), "-Wall", "-Wextra", "-Werror",
            "-Wl,--entry,entry", "-Wl,--subsystem,console", str(self.root / "sources/integration.c"),
            "-lkernel32", "-luser32", "-lgdi32", "-o", str(self.pending)]
        self.result.update(command=command, log=str(self.log), build_environment=self.environment)
        save(self.receipt, self.result)
        print("[fixture build] compiler log: " + str(self.log), flush=True)
        with self.log.open("w") as stream:
            completed = run_bounded(command, cwd=self.root, env=self.environment,
                stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT,
                timeout=self.args.timeout, termination_grace=3, check=True)
        self.result["returncode"] = completed.returncode

    def verify(self):
        after = self.inputs()
        self.result["input_identities_after"] = after
        if self.result["input_identities_before"] != after:
            raise ValueError("Fixture source or tool inputs changed during compilation")
        for name in SOURCES:
            if sha256(self.root / "sources" / name) != self.result["sources"][name]:
                raise ValueError("Compiler changed its private fixture source snapshot")
        self.result["inputs_stable"] = True
        self.result["pe_identity"] = pe_identity(self.pending)
        artifact = identity(self.pending, maximum=MAX_FIXTURE_BYTES)
        # Hard-link publication is atomic and refuses an unexpected existing file.
        os.link(self.pending, self.executable)
        self.pending.unlink()
        published = identity(self.executable, maximum=MAX_FIXTURE_BYTES)
        if published["sha256"] != artifact["sha256"] or published["bytes"] != artifact["bytes"]:
            raise ValueError("Fixture changed during local publication")
        self.result.update(build_passed=True, state="built", path=str(self.executable), executable=str(self.executable),
            bytes=published["bytes"], sha256=published["sha256"], machine="AMD64", format="PE32+",
            log_sha256=sha256(self.log))

    def execute(self):
        def stop(signum, frame):
            if signum == signal.SIGINT:
                raise KeyboardInterrupt
            raise SystemExit(128 + signum)
        started = time.monotonic()
        with signal_handlers(stop):
            try:
                self.snapshot()
                self.compile()
                self.verify()
            except BaseException as error:
                cancelled = isinstance(error, (KeyboardInterrupt, SystemExit))
                code = 130 if isinstance(error, KeyboardInterrupt) else (
                    error.code if isinstance(error, SystemExit) and isinstance(error.code, int)
                    else getattr(error, "returncode", 1))
                self.result.update(build_passed=False, state="cancelled" if cancelled else "failed",
                                   error=str(error), returncode=code)
                raise
            finally:
                if self.owns_output:
                    self.result.update(seconds=round(time.monotonic() - started, 3),
                                       finished_at_utc=datetime.now(timezone.utc).isoformat())
                    save(self.receipt, self.result)


def positive_timeout(value):
    try:
        number = int(value)
    except ValueError as error:
        raise argparse.ArgumentTypeError("timeout must be a whole number of seconds") from error
    if not 1 <= number <= 3600:
        raise argparse.ArgumentTypeError("timeout must be between 1 and 3600 seconds")
    return number


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", action="store_true", help="Explicitly cross-compile only; never execute the fixture")
    parser.add_argument("--compiler", type=Path,
        default=WORKSPACE / "work/gamebridge-toolchain/zig-aarch64-macos-0.16.0/zig",
        help="Existing standalone Zig executable; no installation or download")
    parser.add_argument("--output-dir", type=Path,
        default=WORKSPACE / "GameBridge/.build-artifacts/verification/native-combined-fixture")
    parser.add_argument("--timeout", type=positive_timeout, default=300)
    args = parser.parse_args(argv)
    if not args.build:
        print(json.dumps(plan(args), indent=2))
        return 0
    build = FixtureBuild(args)
    build.execute()
    print(json.dumps(build.result, indent=2))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("Fixture compilation cancelled; owned compiler groups cleaned up.", file=sys.stderr)
        sys.exit(130)
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)

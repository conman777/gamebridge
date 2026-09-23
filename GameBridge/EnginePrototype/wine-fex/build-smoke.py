#!/usr/bin/env python3
"""Build minimal real Windows console fixtures, one compiler at a time."""
import hashlib
import json
from pathlib import Path
import subprocess
import struct
from process_group import run_bounded

here = Path(__file__).resolve().parent
root = here.parents[2]
lab = root / "work/gamebridge-wine-fex"
assert lab.resolve().is_relative_to(Path.home() / "Library/Application Support/GameBridge/Development")
out = lab / "fixture/smoke"
out.mkdir(parents=True, exist_ok=True)
tools = lab / "toolchains/llvm-mingw-20260908-ucrt-macos-universal/bin"
def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()
report = {"source_sha256": digest(here / "smoke.c"), "runtime_verified": False, "variants": []}
for name, arch, machine, extra in [
    ("x86_64", "x86_64", 0x8664, []),
    ("aarch64", "aarch64", 0xaa64, []),
    ("aarch64-hostpages", "aarch64", 0xaa64, ["-Wl,--section-alignment,16384"]),
    ("aarch64-mixed", "aarch64", 0xaa64, []),
]:
    compiler = tools / (arch + "-w64-mingw32-clang")
    pending = out / (name + ".pending.exe")
    executable = out / (name + ".exe")
    command = [str(compiler), "-O2", "-nostdlib", "-fno-stack-protector",
        "-Wall", "-Wextra", "-Werror", "-Wl,--entry,entry", "-Wl,--subsystem,console",
        *extra, str(here / "smoke.c"), "-lkernel32", "-o", str(pending)]
    item = {"name": name, "arch": arch, "command": command, "compiler_sha256": digest(compiler)}
    with (out / (name + ".log")).open("w") as log:
        run = run_bounded(command, stdout=log, stderr=subprocess.STDOUT, timeout=60)
    item["exit"] = run.returncode
    if run.returncode:
        print((out / (name + ".log")).read_text())
        raise SystemExit(run.returncode)
    data = bytearray(pending.read_bytes())
    offset = int.from_bytes(data[0x3c:0x40], "little")
    assert data[:2] == b"MZ" and data[offset:offset+4] == b"PE\0\0"
    assert int.from_bytes(data[offset+4:offset+6], "little") == machine
    if name == "aarch64-mixed":
        # Deliberately valid PE layout with writable .rdata sharing a host page
        # with .text. Only this owned negative fixture's section flags change.
        count = struct.unpack_from("<H", data, offset + 6)[0]
        optional_size = struct.unpack_from("<H", data, offset + 20)[0]
        sections = offset + 24 + optional_size
        found = False
        for i in range(count):
            section = sections + i * 40
            if data[section:section+8].rstrip(b"\0") == b".rdata":
                flags = struct.unpack_from("<I", data, section + 36)[0]
                struct.pack_into("<I", data, section + 36, flags | 0x80000000)
                found = True
        assert found
        pending.write_bytes(data)
        item["intentional_negative_layout"] = ".rdata is writable and shares a 16KB host page with .text"
    pending.replace(executable)
    item.update(path=str(executable), sha256=digest(executable), bytes=len(data))
    report["variants"].append(item)
    print(name + " fixture built; execution unverified", flush=True)
(out / "build-result.json").write_text(json.dumps(report, indent=2) + "\n")

#!/usr/bin/env python3
"""Stage only vendor files listed in an existing Steam installation manifest.

Never imports account data, login files, appcache, userdata, or configuration.
Every listed file is checked against the manifest's size and CRC before cloning.
"""
import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path, PureWindowsPath
import zlib

parser = argparse.ArgumentParser()
parser.add_argument("source_steam", type=Path)
parser.add_argument("data_directory", type=Path)
args = parser.parse_args()
source = args.source_steam.resolve()
root = args.data_directory.resolve()
destination = root / "imports/steam-client-staging"
if destination.exists():
    raise SystemExit("Staging directory already exists; refusing to overwrite it.")
manifest = source / "package/steam_client_win64.installed"
allowed_directories = {"bin", "clientui", "controller_base", "friends", "graphics", "public", "resource", "steam", "steamui", "tenfoot"}
records = []
directories = []
for line in manifest.read_text().splitlines():
    if "," not in line:
        continue
    name, _, details = line.rpartition(",")
    size, timestamp, crc = map(int, details.split(";"))
    path = PureWindowsPath(name)
    if path.is_absolute() or path.drive or ".." in path.parts:
        raise SystemExit("Unsafe path in installation manifest.")
    if len(path.parts) > 1 and path.parts[0] not in allowed_directories:
        raise SystemExit(f"Unexpected vendor directory: {path.parts[0]}")
    if path.parts[0].lower() in {"config", "userdata", "appcache", "logs"} or path.name.lower().startswith("ssfn"):
        raise SystemExit("Private data must not be imported.")
    relative = Path(*path.parts)
    if size < 0:
        if not (source / relative).is_dir() or (source / relative).is_symlink():
            raise SystemExit(f"Source directory mismatch: {relative}")
        directories.append(relative)
        continue
    original = source / relative
    if original.is_symlink() or not original.is_file() or original.stat().st_size != size:
        raise SystemExit(f"Source size/type mismatch: {relative}")
    checksum = 0
    with original.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            checksum = zlib.crc32(chunk, checksum)
    if checksum != crc:
        raise SystemExit(f"Source checksum mismatch: {relative}")
    records.append((relative, size))

clone = ctypes.CDLL(None, use_errno=True).clonefile
clone.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int]
clone.restype = ctypes.c_int
destination.mkdir(parents=True)
for relative in directories:
    (destination / relative).mkdir(parents=True, exist_ok=True)
for relative, size in records:
    target = destination / relative
    target.parent.mkdir(parents=True, exist_ok=True)
    if clone(os.fsencode(source / relative), os.fsencode(target), 0) != 0:
        raise OSError(ctypes.get_errno(), str(relative))
package = destination / "package"
package.mkdir()
for name in ["steam_client_win64.installed", "steam_client_win64.manifest"]:
    (package / name).write_bytes((source / "package" / name).read_bytes())
report = {"files": len(records), "bytes": sum(size for _, size in records),
          "all_source_sizes_and_crcs_verified": True, "account_data_imported": False,
          "steam_exe_sha256": hashlib.sha256((destination / "steam.exe").read_bytes()).hexdigest()}
(root / "steam-client-import.json").write_text(json.dumps(report, indent=2) + "\n")
print(json.dumps(report, indent=2))

#!/usr/bin/env python3
"""Install our verified 64-bit builtin DXVK test result into the owned runtime.

Does not read or change any Steam, game, prefix-registry, or account files.
Preserves Wine's DXGI and existing running processes. Replacements use rename,
so libraries already mapped by running processes are never overwritten in place.
"""
from pathlib import Path
import hashlib
import json
import os
import shutil
import tempfile

base = Path(__file__).resolve().parents[2]
probe = base / "work/gamebridge-d3d11-probe"
data = base / "work/gamebridge-data"
target = data / "runtimes/wine-staging-11.17/Wine Staging.app/Contents/Resources/wine/lib/wine/x86_64-windows"
source = probe / "builtin-package/dxvk-macOS-async-v1.10.3-20230507-repack-builtin/x86_64-windows"
backup = data / "graphics/backups/wine-staging-11.17"
manifest = data / "graphics/dxvk-runtime-install.json"

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def replace_copy(src, dst):
    fd, temporary = tempfile.mkstemp(prefix=".gamebridge-", dir=dst.parent)
    os.close(fd)
    try:
        shutil.copy2(src, temporary)
        os.replace(temporary, dst)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)

assert sha(probe / "dxvk-macos-builtin.tar.gz") == "810b1e5caf8ce975b784fae866a130ad23fa0ea233b0e5609cbc4a45f3ef6f00"
results = json.loads((probe / "builtin-test/verification.json").read_text())
assert len(results) == 2 and all(item["exit_code"] == 0 for item in results)
assert "shader_pixel_rgba=127,64,64,255 pass=1" in results[1]["stdout"]
records = json.loads((probe / "builtin-install.json").read_text())
assert {item["file"] for item in records} == {"d3d11.dll", "d3d10core.dll"}
backup.mkdir(parents=True, exist_ok=True)
for item in records:
    name = item["file"]
    assert sha(source / name) == item["replacement_sha256"]
    assert sha(target / name) in (item["original_sha256"], item["replacement_sha256"]), "Unexpected runtime modification"
    if (backup / name).exists():
        assert sha(backup / name) == item["original_sha256"], "Unexpected backup"
    else:
        assert sha(target / name) == item["original_sha256"], "Original backup missing"
        shutil.copy2(target / name, backup / name)

changed = []
try:
    for item in records:
        name = item["file"]
        if sha(target / name) == item["replacement_sha256"]:
            continue
        replace_copy(source / name, target / name)
        changed.append(name)
        assert sha(target / name) == item["replacement_sha256"]
    manifest.write_text(json.dumps({"component": "DXVK-macOS builtin", "version": "1.10.3-20230507-repack",
        "source": "https://github.com/Gcenx/DXVK-macOS/releases/tag/v1.10.3-20230507-repack",
        "scope": "64-bit Wine runtime DLLs only", "backup": str(backup), "files": records}, indent=2) + "\n")
except BaseException:
    for name in reversed(changed):
        replace_copy(backup / name, target / name)
    raise
print("Installed verified builtin DirectX 11 layer in GameBridge's runtime; originals backed up.")

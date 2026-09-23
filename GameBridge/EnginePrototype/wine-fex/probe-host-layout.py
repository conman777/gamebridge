#!/usr/bin/env python3
"""Compare native loader layouts without changing Wine source or game prefixes.

--version exits before Windows virtual-memory initialization; success here is
only native loader/ntdll entry evidence, never a Windows runtime pass.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
from process_group import run_bounded


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def main():
    root = Path(__file__).resolve().parents[3]
    lab = root / "work/gamebridge-wine-fex"
    if not lab.resolve().is_relative_to(Path.home() / "Library/Application Support/GameBridge/Development"):
        raise SystemExit("Expected local development storage")
    build = lab / "build/wine-arm64"
    output = lab / "host-layout-probe"
    output.mkdir(exist_ok=True)
    sdk = subprocess.check_output(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    env = os.environ.copy()
    # These launch arguments must never inherit a game prefix or skip the
    # --version handler. No Windows initialization is intended in this probe.
    for name in ("WINELOADERNOEXEC", "WINEDLLPATH", "WINELOADER", "WINESERVER"):
        env.pop(name, None)
    env.update(WINEPREFIX=str(lab / "prefixes/host-layout-check"), WINEDEBUG="-all")
    results = {"script_sha256": digest(Path(__file__)),
               "object_sha256": digest(build / "loader/main.o"),
               "ntdll_sha256": digest(build / "dlls/ntdll/ntdll.so"),
               "windows_runtime_verified": False, "variants": []}
    variants = [("upstream", None), ("16k-low", "0x4000"), ("16k-standard", "0x100000000")]
    for name, pagezero in variants:
        exe = build / "loader" / ("wine" if name == "upstream" else "wine-" + name)
        item = {"name": name, "executable": str(exe)}
        if pagezero:
            command = ["/usr/bin/clang", "-arch", "arm64", "-isysroot", sdk,
                       "-o", str(exe), "loader/main.o",
                       f"-Wl,-segalign,0x4000,-pagezero_size,{pagezero},-sectcreate,__TEXT,__info_plist,loader/wine_info.plist"]
            with (output / (name + "-link.log")).open("w") as log:
                linked = run_bounded(command, cwd=build, stdout=log, stderr=subprocess.STDOUT, timeout=30)
            item.update(link_command=command, link_returncode=linked.returncode)
            if linked.returncode:
                results["variants"].append(item)
                continue
        item["sha256"] = digest(exe)
        for tool, args in (("file", ["/usr/bin/file", str(exe)]),
                           ("layout", ["/usr/bin/otool", "-l", str(exe)])):
            info = run_bounded(args, capture_output=True, text=True, timeout=10, check=True)
            (output / (name + "-" + tool + ".txt")).write_text(info.stdout)
        run = run_bounded([str(exe), "--version"], cwd=build, env=env,
                          capture_output=True, text=True, timeout=15)
        item.update(returncode=run.returncode, stdout=run.stdout, stderr=run.stderr,
                    native_entry_passed=run.returncode == 0 and "wine-11.18" in run.stdout.lower())
        results["variants"].append(item)
        (output / "result.json").write_text(json.dumps(results, indent=2) + "\n")
        print(json.dumps(item), flush=True)
    (output / "result.json").write_text(json.dumps(results, indent=2) + "\n")
    return 0 if any(v.get("native_entry_passed") for v in results["variants"]) else 1


if __name__ == "__main__":
    sys.exit(main())

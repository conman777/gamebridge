#!/usr/bin/env python3
"""Build the Rosetta engine's DXMT Unix bridge (winemetal.so), optionally with frame statistics.

--variant baseline rebuilds the shipped bridge from the lab source, to check the
build reproduces it. --variant frame-stats applies frame-stats.patch, which adds
opt-in presentation timing (GAMEBRIDGE_FRAME_STATS=<file>; off when unset).
Output goes to work/gamebridge-metal-lab/builds/<variant>; nothing is installed.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess

root = Path(__file__).resolve().parents[2]
lab = root / "work/gamebridge-metal-lab"
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--variant", choices=("baseline", "frame-stats"), default="frame-stats")
args = parser.parse_args()

source = lab / "sources/dxmt-v0.80"
native = lab / "builds/dxmt-native"
runtime = lab / "runtime/Wine Metal Lab.app/Contents/Resources/wine/lib/wine/x86_64-unix"
output = lab / "builds" / args.variant
sdk = "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
env = dict(os.environ, SDKROOT=sdk, DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer")
shutil.rmtree(output, ignore_errors=True)
output.mkdir(parents=True)

unit = source / "src/winemetal/unix/winemetal_unix.c"
if args.variant == "frame-stats":
    patched = output / "winemetal_unix.c"
    shutil.copy2(unit, patched)
    subprocess.run(["/usr/bin/patch", "--quiet", "--forward", str(patched),
                    str(Path(__file__).with_name("frame-stats.patch"))], check=True)
    unit = patched

compile_flags = ["clang", "-arch", "x86_64", "-O2", "-fblocks", "-x", "objective-c", "-isysroot", sdk,
                 "-I" + str(source / "include"), "-I" + str(source / "libs"),
                 "-I" + str(source / "src/winemetal/unix"), "-I" + str(source / "src/airconv"), "-c"]
commands = [compile_flags + [str(unit), "-o", str(output / "winemetal_unix.o")],
            compile_flags + [str(source / "src/winemetal/unix/cache.c"), "-o", str(output / "cache.o")]]
libs = re.findall(r"'-l(LLVM[^']+)'", (source / "src/airconv/meson.build").read_text())
llvm = [str(lab / "llvm/lib" / f"lib{name}.a") for name in libs]
missing = [lib for lib in llvm if not Path(lib).is_file()]
if missing:
    raise SystemExit("Missing LLVM archives: " + ", ".join(missing))
link = ["clang++", "-arch", "x86_64", "-dynamiclib", "-isysroot", sdk,
        "-Wl,-install_name,@rpath/winemetal.so", "-Wl,-rpath,@loader_path",
        str(output / "winemetal_unix.o"), str(output / "cache.o"),
        str(native / "src/airconv/darwin/libairconv.a"),
        str(native / "libs/DXBCParser/libDXBCParserNative.a"), *llvm,
        str(runtime / "winemac.so"), str(runtime / "ntdll.so"),
        "-lz", "-lcurses", "-lxml2", "-lsqlite3"]
for framework in ("CoreFoundation", "Metal", "MetalFX", "Foundation", "CoreGraphics", "QuartzCore", "ColorSync", "Cocoa"):
    link += ["-framework", framework]
commands.append(link + ["-o", str(output / "winemetal.so")])

with (output / "build.log").open("w") as log:
    for command in commands:
        subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
built = output / "winemetal.so"
digest = hashlib.sha256(built.read_bytes()).hexdigest()
shipped = hashlib.sha256((runtime / "winemetal.so").read_bytes()).hexdigest()
(output / "build-result.json").write_text(json.dumps(
    {"variant": args.variant, "sha256": digest, "shipped_sha256": shipped,
     "matches_shipped": digest == shipped, "commands": commands}, indent=2) + "\n")
print(f"{built}\nsha256 {digest}\nshipped {shipped} ({'identical' if digest == shipped else 'differs'})")

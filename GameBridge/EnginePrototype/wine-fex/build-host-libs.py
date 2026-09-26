#!/usr/bin/env python3
"""Build the native macOS libraries Wine loads at run time on the ARM64 engine.

Wine dlopens these by name; without them whole feature areas are missing
(GnuTLS: Schannel/HTTPS; FreeType: every font). Sources are checksum-verified
release archives in work/gamebridge-wine-fex/downloads/host; everything
installs under work/gamebridge-wine-fex/stage/host and nothing is installed
system-wide. The dylibs keep absolute install names.

Add a library by adding an entry to LIBRARIES (in dependency order).
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time
from process_group import run_bounded

# sha256 from the release servers, cross-checked with Homebrew's formulas.
LIBRARIES = [
    {"name": "gmp-6.3.0", "archive": "gmp-6.3.0.tar.xz",
     "sha256": "a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898",
     "configure": ["--disable-cxx"], "product": "libgmp.10.dylib"},
    {"name": "nettle-4.0", "archive": "nettle-4.0.tar.gz",
     "sha256": "3addbc00da01846b232fb3bc453538ea5468da43033f21bb345cb1e9073f5094",
     "configure": ["--disable-documentation", "--disable-openssl",
                   "--with-lib-path={stage}/lib", "--with-include-path={stage}/include"],
     "product": "libhogweed.7.dylib"},
    {"name": "gnutls-3.8.13", "archive": "gnutls-3.8.13.tar.xz",
     "sha256": "ffed8ec1bf09c2426d4f14aae377de4753b53e537d685e604e99a8b16ca9c97e",
     "configure": ["--disable-doc", "--disable-manpages", "--disable-tests", "--disable-tools",
                   "--disable-cxx", "--without-p11-kit", "--with-included-libtasn1",
                   "--with-included-unistring", "--without-idn", "--without-brotli",
                   "--without-zstd", "--without-tpm", "--without-tpm2", "--disable-nls"],
     "env": {"NETTLE_CFLAGS": "-I{stage}/include", "NETTLE_LIBS": "-L{stage}/lib -lnettle",
             "HOGWEED_CFLAGS": "-I{stage}/include", "HOGWEED_LIBS": "-L{stage}/lib -lhogweed",
             "GMP_CFLAGS": "-I{stage}/include", "GMP_LIBS": "-L{stage}/lib -lgmp"},
     "product": "libgnutls.30.dylib"},
    {"name": "freetype-2.14.3", "archive": "freetype-2.14.3.tar.xz",
     "sha256": "36bc4f1cc413335368ee656c42afca65c5a3987e8768cc28cf11ba775e785a5f",
     # macOS provides zlib and bzip2; PNG/HarfBuzz/Brotli are not needed by Wine.
     "configure": ["--with-zlib=yes", "--with-bzip2=yes", "--without-png", "--without-harfbuzz",
                   "--without-brotli"],
     "product": "libfreetype.6.dylib"},
]


def main():
    root = Path(__file__).resolve().parents[3]
    lab = root / "work/gamebridge-wine-fex"
    downloads = lab / "downloads/host"
    # libtool breaks on the physical work path (it resolves to "Application Support"),
    # so compile in a space-free cache directory; only the install goes to the stage.
    sources = Path.home() / "Library/Caches/GameBridge/host-libs-build"
    if " " in str(sources.resolve()):
        raise SystemExit("Host library build directory must not contain spaces")
    stage = lab / "stage/host"
    logs = lab / "logs"
    for directory in (sources, stage, logs):
        directory.mkdir(parents=True, exist_ok=True)
    for lib in LIBRARIES:
        if hashlib.sha256((downloads / lib["archive"]).read_bytes()).hexdigest() != lib["sha256"]:
            raise SystemExit(f"{lib['archive']} does not match its published checksum")

    sdk = subprocess.check_output(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    flags = f"-O2 -arch arm64 -isysroot {sdk} -mmacosx-version-min=14.0"
    # This Mac has no pkg-config and some configure scripts require one. The stand-in
    # reports a version and finds no packages; locations are passed explicitly.
    stub = stage / "bin/pkg-config"
    stub.parent.mkdir(parents=True, exist_ok=True)
    stub.write_text('#!/bin/sh\ncase "$1" in --version) echo 0.29.2 ;; --atleast-pkgconfig-version*) exit 0 ;; *) exit 1 ;; esac\n')
    stub.chmod(0o755)
    env = {k: v for k, v in os.environ.items() if k in ("HOME", "USER", "TMPDIR", "LANG")}
    env.update(PATH="/usr/bin:/bin:/usr/sbin:/sbin", CC="/usr/bin/clang", CXX="/usr/bin/clang++",
               CFLAGS=flags, CXXFLAGS=flags, LDFLAGS=f"-arch arm64 -isysroot {sdk} -L{stage}/lib",
               CPPFLAGS=f"-I{stage}/include", MAKEFLAGS="-j8", PKG_CONFIG=str(stub))
    common = [f"--prefix={stage}", "--host=aarch64-apple-darwin", "--enable-shared", "--disable-static"]

    result = {"stage": str(stage), "sdk": sdk, "libraries": []}
    for lib in LIBRARIES:
        product = stage / "lib" / lib["product"]
        if product.exists():
            print(f"{lib['name']}: already built", flush=True)
            result["libraries"].append({"name": lib["name"], "exit": 0, "cached": True})
            continue
        src = sources / lib["name"]
        shutil.rmtree(src, ignore_errors=True)
        subprocess.run(["/usr/bin/tar", "-xf", str(downloads / lib["archive"]), "-C", str(sources)], check=True)
        step_env = dict(env, **{k: v.format(stage=stage) for k, v in lib.get("env", {}).items()})
        configure = [arg.format(stage=stage) for arg in lib["configure"]]
        log_path = logs / f"host-{lib['name']}.log"
        start = time.monotonic()
        status = 0
        with log_path.open("w") as log:
            for command in (["./configure", *common, *configure], ["/usr/bin/make", "-j8"], ["/usr/bin/make", "install"]):
                status = run_bounded(command, cwd=src, env=step_env, stdout=log,
                                     stderr=subprocess.STDOUT, timeout=3600).returncode
                if status:
                    break
        entry = {"name": lib["name"], "exit": status, "seconds": round(time.monotonic() - start, 1),
                 "log": str(log_path)}
        if product.exists():
            entry["install_name"] = subprocess.check_output(["/usr/bin/otool", "-D", str(product)],
                                                            text=True).splitlines()[-1]
        result["libraries"].append(entry)
        print(f"{lib['name']}: exit {status} ({entry['seconds']}s) log {log_path}", flush=True)
        if status or not product.exists():
            break
    ok = all((stage / "lib" / lib["product"]).exists() for lib in LIBRARIES)
    result["complete"] = ok
    (lab / "host-libs-build-result.json").write_text(json.dumps(result, indent=2) + "\n")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())

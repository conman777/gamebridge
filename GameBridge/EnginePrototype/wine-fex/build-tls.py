#!/usr/bin/env python3
"""Build GnuTLS (with GMP and Nettle) for the native ARM64 Wine engine.

Wine's Schannel and bcrypt load libgnutls at run time; without it there is no
HTTPS. Sources are the checksum-verified release archives in
work/gamebridge-wine-fex/downloads/tls; everything installs under
work/gamebridge-wine-fex/stage/tls and nothing is installed system-wide.
The dylibs keep absolute install names, so Wine can load them by path.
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

ARCHIVES = {  # sha256 from the release servers, cross-checked with Homebrew's formulas
    "gmp-6.3.0.tar.xz": "a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898",
    "nettle-4.0.tar.gz": "3addbc00da01846b232fb3bc453538ea5468da43033f21bb345cb1e9073f5094",
    "gnutls-3.8.13.tar.xz": "ffed8ec1bf09c2426d4f14aae377de4753b53e537d685e604e99a8b16ca9c97e",
}


def main():
    root = Path(__file__).resolve().parents[3]
    lab = root / "work/gamebridge-wine-fex"
    downloads = lab / "downloads/tls"
    # libtool breaks on the physical work path (it resolves to "Application Support"),
    # so compile in a space-free cache directory; only the install goes to the stage.
    sources = Path.home() / "Library/Caches/GameBridge/tls-build"
    if " " in str(sources.resolve()):
        raise SystemExit("TLS build directory must not contain spaces")
    stage = lab / "stage/tls"
    logs = lab / "logs"
    for directory in (sources, stage, logs):
        directory.mkdir(parents=True, exist_ok=True)
    for name, expected in ARCHIVES.items():
        if hashlib.sha256((downloads / name).read_bytes()).hexdigest() != expected:
            raise SystemExit(f"{name} does not match its published checksum")

    sdk = subprocess.check_output(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    flags = f"-O2 -arch arm64 -isysroot {sdk} -mmacosx-version-min=14.0"
    env = {k: v for k, v in os.environ.items() if k in ("HOME", "USER", "TMPDIR", "LANG")}
    env.update(PATH="/usr/bin:/bin:/usr/sbin:/sbin", CC="/usr/bin/clang", CXX="/usr/bin/clang++",
               CFLAGS=flags, CXXFLAGS=flags, LDFLAGS=f"-arch arm64 -isysroot {sdk} -L{stage}/lib",
               CPPFLAGS=f"-I{stage}/include", MAKEFLAGS="-j8")
    common = [f"--prefix={stage}", "--host=aarch64-apple-darwin", "--enable-shared", "--disable-static"]
    steps = [
        ("gmp-6.3.0", ["--disable-cxx"]),
        ("nettle-4.0", ["--disable-documentation", "--disable-openssl", f"--with-lib-path={stage}/lib",
                        f"--with-include-path={stage}/include"]),
        ("gnutls-3.8.13", ["--disable-doc", "--disable-manpages", "--disable-tests", "--disable-tools",
                           "--disable-cxx", "--without-p11-kit", "--with-included-libtasn1",
                           "--with-included-unistring", "--without-idn", "--without-brotli",
                           "--without-zstd", "--without-tpm", "--without-tpm2", "--disable-nls"]),
    ]
    gnutls_env = {"NETTLE_CFLAGS": f"-I{stage}/include", "NETTLE_LIBS": f"-L{stage}/lib -lnettle",
                  "HOGWEED_CFLAGS": f"-I{stage}/include", "HOGWEED_LIBS": f"-L{stage}/lib -lhogweed",
                  "GMP_CFLAGS": f"-I{stage}/include", "GMP_LIBS": f"-L{stage}/lib -lgmp"}
    # GnuTLS's configure requires a pkg-config program even when every library is
    # given explicitly. This stand-in reports a version and finds no packages.
    stub = stage / "bin/pkg-config"
    stub.parent.mkdir(parents=True, exist_ok=True)
    stub.write_text('#!/bin/sh\ncase "$1" in --version) echo 0.29.2 ;; --atleast-pkgconfig-version*) exit 0 ;; *) exit 1 ;; esac\n')
    stub.chmod(0o755)
    gnutls_env["PKG_CONFIG"] = str(stub)
    result = {"stage": str(stage), "sdk": sdk, "steps": []}
    built = {"gmp-6.3.0": "libgmp.10.dylib", "nettle-4.0": "libhogweed.7.dylib"}
    for name, extra in steps:
        if name in built and (stage / "lib" / built[name]).exists():
            print(f"{name}: already built", flush=True)
            continue
        archive = next(downloads / a for a in ARCHIVES if a.startswith(name))
        src = sources / name
        shutil.rmtree(src, ignore_errors=True)
        subprocess.run(["/usr/bin/tar", "-xf", str(archive), "-C", str(sources)], check=True)
        step_env = dict(env, **(gnutls_env if name.startswith("gnutls") else {}))
        log_path = logs / f"tls-{name}.log"
        start = time.monotonic()
        status = 0
        with log_path.open("w") as log:
            for command in (["./configure", *common, *extra], ["/usr/bin/make", "-j8"], ["/usr/bin/make", "install"]):
                status = run_bounded(command, cwd=src, env=step_env, stdout=log,
                                     stderr=subprocess.STDOUT, timeout=3600).returncode
                if status:
                    break
        result["steps"].append({"name": name, "exit": status, "seconds": round(time.monotonic() - start, 1),
                                "log": str(log_path)})
        print(f"{name}: exit {status} ({result['steps'][-1]['seconds']}s) log {log_path}", flush=True)
        if status:
            break
    lib = stage / "lib/libgnutls.30.dylib"
    result["libgnutls"] = str(lib) if lib.exists() else None
    if lib.exists():
        result["libgnutls_arch"] = subprocess.check_output(["/usr/bin/file", str(lib)], text=True).strip()
        result["libgnutls_install_name"] = subprocess.check_output(["/usr/bin/otool", "-D", str(lib)],
                                                                  text=True).splitlines()[-1]
    (lab / "tls-build-result.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps({k: result.get(k) for k in ("libgnutls", "libgnutls_install_name")}, indent=2))
    return 0 if lib.exists() else 1


if __name__ == "__main__":
    sys.exit(main())

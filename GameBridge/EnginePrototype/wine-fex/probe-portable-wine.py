#!/usr/bin/env python3
"""Exercise the isolated ordinary-ARM64 Wine host; never a game pass."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import struct
import sys
import time
import uuid

sys.dont_write_bytecode = True

from process_group import run_bounded
from native_support import lab_root, signal_handlers, stop_prefix, validate_lab, validate_prefix

def digest(path):
    result = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()

def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--probe", choices=["boundary", "usd"], default="boundary")
    parser.add_argument("--fixture", choices=["integration", "aarch64", "x86_64", "aarch64-hostpages", "aarch64-mixed"], default="aarch64")
    parser.add_argument("--trace", action="store_true", help="Trace module loading and exceptions in this isolated process")
    parser.add_argument("--dry-run", action="store_true", help="Print the diagnostic plan without compiling, processes or prefix changes")
    parser.add_argument("--program", type=Path, help="Diagnose startup of an existing executable; never reports a game pass")
    parser.add_argument("--fex", action="store_true", help="Install the verified local FEX build into this isolated prefix")
    parser.add_argument("--fex-16k", action="store_true", help="With --fex, use the 16 KB section-aligned FEX build")
    parser.add_argument("--fex-env", action="append", default=[], metavar="FEX_NAME=VALUE",
                        help="With --fex, pass an explicit FEX configuration variable (repeatable)")
    args = parser.parse_args(argv)
    if (args.fex_16k or args.fex_env) and not args.fex:
        parser.error("--fex-16k and --fex-env require --fex")
    fex_env = dict(item.split("=", 1) for item in args.fex_env if "=" in item)
    if len(fex_env) != len(args.fex_env) or not all(re.fullmatch(r"FEX_[A-Za-z0-9_]+", k) and "\0" not in v for k, v in fex_env.items()):
        parser.error("--fex-env takes FEX_NAME=VALUE")
    if args.program and (args.probe != "boundary" or args.fixture != "aarch64"):
        parser.error("--program must be used without --fixture or a non-boundary probe")
    lab = lab_root()
    try:
        validate_lab(lab)
        prefix = validate_prefix(lab, "gamebridge-portable")
    except (OSError, RuntimeError, ValueError) as error:
        parser.error(str(error))
    build = lab / "build/wine-arm64"
    label = "program" if args.program else args.fixture
    host = build / "loader/wine-16k-standard"
    server = build / "server/wineserver"
    ntdll = build / "dlls/ntdll/ntdll.so"
    if args.dry_run:
        fixture = (args.program.expanduser().resolve() if args.program else
                   lab / "fixture/gamebridge-integration.exe" if args.fixture == "integration" else
                   lab / "fixture/smoke" / (args.fixture + ".exe"))
        print(json.dumps({"dry_run": True, "runtime_readiness_verified": False,
                          "scope": "startup diagnostic; not combined engine acceptance",
                          "prefix": str(prefix), "probe": args.probe,
                          "command": [str(host), str(fixture), *(["--cpu-only"] if args.fixture == "integration" else [])],
                          "install_fex": args.fex, "fex_16k": args.fex_16k,
                          "graphics_skipped": args.fixture == "integration",
                          "preparation_includes_compiler_probe": args.fex}, indent=2))
        return 0
    out = lab / "portable-probe" / (time.strftime("%Y%m%d-%H%M%S") + "-" + args.probe + "-" + label + "-" + uuid.uuid4().hex[:8])
    out.mkdir(parents=True)
    program_machine = None
    if args.program:
        fixture = args.program.resolve(strict=True)
        with fixture.open("rb") as stream:
            if stream.read(2) != b"MZ":
                raise SystemExit("Program is not a Windows PE executable")
            stream.seek(0x3c)
            offset = struct.unpack("<I", stream.read(4))[0]
            stream.seek(offset)
            signature, program_machine = struct.unpack("<4sH", stream.read(6))
            if signature != b"PE\0\0":
                raise SystemExit("Program has no PE header")
        fixture_args = []
    elif args.fixture == "integration":
        fixture = lab / "fixture/gamebridge-integration.exe"
        receipt = json.loads((lab / "fixture/build-result.json").read_text())
        if not receipt.get("build_passed") or digest(fixture) != receipt.get("sha256"):
            raise SystemExit("Fixture differs from passing build receipt")
        fixture_args = ["--cpu-only"]
    else:
        fixture = lab / "fixture/smoke" / (args.fixture + ".exe")
        receipt = json.loads((lab / "fixture/smoke/build-result.json").read_text())
        variant = next(item for item in receipt["variants"] if item.get("name", item["arch"]) == args.fixture)
        if variant.get("exit") != 0 or digest(fixture) != variant["sha256"]:
            raise SystemExit("Smoke fixture differs from passing build receipt")
        fixture_args = []
    build_receipt = json.loads((lab / "wine-build-host-result.json").read_text())
    if not build_receipt.get("phase_passed"):
        raise SystemExit("Latest host build failed")
    pe_build_receipt = None
    if args.probe == "boundary":
        pe_build_receipt = json.loads((lab / "wine-build-pe-core-result.json").read_text())
        if not pe_build_receipt.get("phase_passed"):
            raise SystemExit("Latest Windows system-library build failed")
    validate_prefix(lab, prefix.name)
    prefix.mkdir(parents=True, exist_ok=True)
    fex_receipt = None
    result_cpu_id_regs = None
    if args.fex:
        fex_builds = {False: ("fex-build-result.json", "build/fex-arm64ec"),
                      True: ("fex-16k-build-result.json", "build/fex-arm64ec-16k")}
        receipt_name, build_dir = fex_builds[args.fex_16k]
        fex_receipt = json.loads((lab / receipt_name).read_text())
        fex_dll = lab / build_dir / "Bin/libarm64ecfex.dll"
        if not fex_receipt.get("phase_passed") or digest(fex_dll) != fex_receipt.get("artifact", {}).get("sha256"):
            raise SystemExit("FEX DLL differs from passing build receipt")
        target = prefix / "drive_c/windows/system32/libarm64ecfex.dll"
        target.parent.mkdir(parents=True, exist_ok=True)
        if target.is_symlink():
            known = {(lab / d / "Bin/libarm64ecfex.dll").resolve() for _, d in fex_builds.values()}
            if target.resolve() not in known:
                raise SystemExit("Unexpected FEX DLL symlink in isolated prefix")
            if target.resolve() != fex_dll.resolve():
                # Switch only between this lab's own verified FEX builds.
                target.unlink()
                target.symlink_to(fex_dll.resolve())
        elif target.exists():
            raise SystemExit("Refusing to replace an existing FEX DLL")
        else:
            target.symlink_to(fex_dll.resolve())
        # All runs are serial and clean this prefix's wineserver on exit. This
        # registry belongs exclusively to the disposable development runtime.
        registry = prefix / "system.reg"
        backup = registry.with_suffix(".reg.pre-fex")
        for path in (registry, backup):
            if path.is_symlink() or (path.exists() and not path.is_file()):
                raise SystemExit("Refusing a redirected or non-file registry path: " + str(path))
        contents = registry.read_text() if registry.exists() else "WINE REGISTRY Version 2\n\n#arch=win64\n"
        key = r"[Software\\Microsoft\\Wow64\\amd64]"
        value = '@="libarm64ecfex.dll"'
        if key not in contents:
            if registry.exists() and not backup.exists():
                backup.write_text(contents)
            registry.write_text(contents + "\n" + key + "\n" + value + "\n")
        else:
            section = contents.split(key, 1)[1].split("\n[", 1)[0]
            if value not in section:
                raise SystemExit("Isolated prefix already selects a different x64 translator")
        # FEX reads host ID registers from the processor key that wineboot normally
        # creates; this minimal prefix has no wineboot, and Wine's macOS source is a stub.
        helper = out / "cpu-id-regs"
        run_bounded(["/usr/bin/clang", "-Wall", "-Werror", "-O2", "-arch", "arm64",
                        str(Path(__file__).with_name("cpu-id-regs.c")), "-o", str(helper)], check=True, timeout=60)
        id_regs = dict(line.split() for line in run_bounded([str(helper)], check=True, capture_output=True,
                                                                text=True, timeout=10).stdout.splitlines())
        cpu_key = r"[Hardware\\Description\\System\\CentralProcessor\\0]"
        cpu_values = "".join('"CP %s"=hex(b):%s\n' % (reg.upper(), ",".join("%02x" % b for b in int(val, 16).to_bytes(8, "little")))
                             for reg, val in sorted(id_regs.items()))
        contents = registry.read_text()
        if cpu_key in contents:
            if cpu_values not in contents.split(cpu_key, 1)[1]:
                raise SystemExit("Isolated prefix has different processor ID registers")
        else:
            registry.write_text(contents + "\n" + cpu_key + "\n" + cpu_values)
        result_cpu_id_regs = id_regs
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(("WINE", "DXMT", "DXVK", "FEX", "DYLD", "Steam", "STEAM"))}
    env.update(WINEPREFIX=str(prefix), WINESERVER=str(server), WINELOADER=str(host),
               WINELOADERNOEXEC="1", WINE_GAMEBRIDGE_PORTABLE="1",
               WINE_GAMEBRIDGE_VM_DIAGNOSTICS="1",
               WINEDEBUG="-all,err+all", DYLD_PRINT_LIBRARIES="1",
               WINEDLLOVERRIDES="mscoree,mshtml=")  # no Mono/Gecko: a prefix update would wait on them
    env.update(fex_env)
    if args.trace:
        env["WINEDEBUG"] += ",trace+seh,trace+module"
    if args.probe != "boundary":
        env["WINE_GAMEBRIDGE_PROBE"] = args.probe
    command = [str(host), str(fixture), *fixture_args]
    pe_modules = [build / "dlls" / name / "aarch64-windows" / (name + ".dll")
                  for name in ("ntdll", "kernelbase", "kernel32", "apisetschema")]
    if args.probe == "boundary":
        validate_prefix(lab, prefix.name)
        system32 = prefix / "drive_c/windows/system32"
        system32.mkdir(parents=True, exist_ok=True)
        for module in pe_modules:
            target = system32 / module.name
            if target.is_symlink():
                if target.resolve() != module.resolve():
                    raise SystemExit("Unexpected system DLL symlink in isolated prefix: " + str(target))
            elif target.exists():
                raise SystemExit("Refusing to replace a system DLL in isolated prefix: " + str(target))
            else:
                target.symlink_to(module.resolve())
    result = {"scope": "isolated native Wine startup only", "probe": args.probe,
              "program_startup_only": bool(args.program), "program_machine": program_machine,
              "prefix_setup": "minimal real Wine system DLL links; full wineboot installation unverified",
              "fixture_arch": None if args.program else args.fixture, "windows_fixture_verified": False, "fex_verified": False,
              "steam": False, "cs2": False, "wrapper_reexec_skipped": True,
              "command": command, "prefix": str(prefix),
              "script_sha256": digest(__file__),
              "build_receipt": build_receipt,
              "pe_build_receipt": pe_build_receipt,
              "fex_build_receipt": fex_receipt, "fex_env": fex_env, "cpu_id_regs": result_cpu_id_regs,
              "binaries": {str(p): digest(p) for p in (host, server, ntdll, fixture)},
              "pe_modules": {str(p): digest(p) for p in pe_modules if p.is_file()}}
    log_path = out / "runtime.log"
    def interrupted(signum, frame):
        raise SystemExit(128 + signum)
    with signal_handlers(interrupted):
        with log_path.open("w") as log:
            try:
                run = run_bounded(command, cwd=fixture.parent if args.program else lab, env=env, stdout=log,
                                  stderr=subprocess.STDOUT, timeout=20)
                result["exit"] = run.returncode
            except subprocess.TimeoutExpired:
                result["exit"] = "timeout"
            except KeyboardInterrupt:
                result["exit"] = 130
            except SystemExit as error:
                result["exit"] = int(error.code) if isinstance(error.code, int) else 1
            except OSError as error:
                result.update(exit=1, error=str(error))
            finally:
                # Kill only this task's isolated wineserver, including daemonized children.
                with signal_handlers(signal.SIG_IGN):
                    cleanup = stop_prefix(server, prefix, run_bounded, kill_timeout=5, wait_timeout=10)
                result["server_cleanup"] = cleanup
                result["server_cleanup_exit"] = cleanup["kill_exit"]
    output = log_path.read_text(errors="replace")
    result.update(log=str(log_path), log_sha256=digest(log_path),
                  reserved="GAMEBRIDGE_USD_RESERVED" in output,
                  live_mapping="GAMEBRIDGE_USD_LIVE" in output,
                  canonical_reads_verified="GAMEBRIDGE_USD_PROBE_PASS" in output and result["exit"] == 0,
                  loaded_ntdll=any("dyld[" in line and "dlls/ntdll/ntdll.so" in line for line in output.splitlines()))
    result["fex_image_mapped"] = any("mapping PE file" in line and "libarm64ecfex.dll" in line for line in output.splitlines())
    result["windows_fixture_verified"] = (not args.program and args.probe == "boundary" and args.fixture != "integration"
        and result["exit"] == 0 and "GAMEBRIDGE_WINDOWS_ENTRY_PASS kernel32=real" in output)
    # An x64 fixture can only reach its success marker through the translator.
    result["fex_verified"] = bool(args.fex and args.fixture == "x86_64" and result["windows_fixture_verified"])
    result["writable_executable_overlap_rejected"] = (args.probe == "boundary"
        and args.fixture == "aarch64-mixed" and isinstance(result["exit"], int) and result["exit"] != 0
        and "portable image has writable/executable host-page overlap" in output
        and "GAMEBRIDGE_WINDOWS_ENTRY_PASS" not in output)
    (out / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    print("Report: " + str(out / "result.json"), flush=True)
    print(json.dumps({k: result[k] for k in ("exit", "reserved", "live_mapping", "canonical_reads_verified", "windows_fixture_verified", "loaded_ntdll", "server_cleanup_exit")}), flush=True)
    print("\n".join(line for line in output.splitlines() if not line.startswith("dyld["))[-7000:])
    return 0 if (result["server_cleanup"]["stopped"] and
                 (result["canonical_reads_verified"] or result["windows_fixture_verified"]
                  or result["writable_executable_overlap_rejected"])) else 1

if __name__ == "__main__":
    raise SystemExit(main())

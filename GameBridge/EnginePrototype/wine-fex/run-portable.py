#!/usr/bin/env python3
"""Run one command in a named, isolated prefix on the native ARM64 Wine/FEX engine.

Examples:
  run-portable.py --prefix full wineboot -i
  run-portable.py --prefix full --install-fex
  run-portable.py --prefix full --timeout 60 /path/to/program.exe

Prefixes live under work/gamebridge-wine-fex/prefixes/<name>; nothing here
touches the app's runtime, Steam's prefix or game files. The prefix's
wineserver is always stopped afterwards.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import re
import signal
import sys
import time
import uuid

sys.dont_write_bytecode = True

from process_group import run_bounded
from native_support import lab_root, positive_timeout, prefix_name, signal_handlers, stop_prefix, validate_lab, validate_prefix


def digest(path):
    result = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def environment_options(values, *, fex=False):
    environment = {}
    for item in values:
        if "=" not in item:
            raise ValueError("Environment options require NAME=VALUE")
        name, value = item.split("=", 1)
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name) or "\0" in value or name in environment:
            raise ValueError("Environment names must be valid, unique and values cannot contain NUL")
        if fex and not name.startswith("FEX_"):
            raise ValueError("--fex-env takes FEX_NAME=VALUE")
        if not fex and name.startswith(("WINE", "DYLD", "FEX")):
            raise ValueError("--env cannot set WINE*, DYLD* or FEX* variables")
        environment[name] = value
    return environment


def prepare_plan(args, lab):
    validate_lab(lab)
    prefix = validate_prefix(lab, args.prefix)
    build = lab / "build/wine-arm64"
    host = build / "loader/wine-16k-standard"
    server = build / "server/wineserver"
    extra_env = environment_options(args.env)
    fex_env = environment_options(args.fex_env, fex=True)
    environment = {key: value for key, value in os.environ.items()
                   if not key.startswith(("WINE", "DXMT", "DXVK", "FEX", "DYLD", "Steam", "STEAM"))}
    environment.update(WINEPREFIX=str(prefix), WINESERVER=str(server), WINELOADER=str(host),
                       WINELOADERNOEXEC="1", WINE_GAMEBRIDGE_PORTABLE="1", WINEDEBUG=args.winedebug,
                       **fex_env, **extra_env)
    host_libs = lab / "stage/host/lib"
    if host_libs.is_dir():
        environment["DYLD_FALLBACK_LIBRARY_PATH"] = f"{host_libs}:/usr/local/lib:/usr/lib"
    dll_paths = [path.expanduser().resolve() for path in args.dll_path]
    if dll_paths:
        environment["WINEDLLPATH"] = os.pathsep.join(str(path) for path in dll_paths)
    if args.dll_overrides is not None:
        environment["WINEDLLOVERRIDES"] = args.dll_overrides
    command = list(args.command)
    if command[:1] == ["--"]:
        command = command[1:]
    cwd = lab
    if command and Path(command[0]).is_file():
        program = Path(command[0]).resolve()
        command[0] = str(program)
        cwd = program.parent
    return {"lab": lab, "prefix": prefix, "host": host, "server": server, "cwd": cwd,
            "environment": environment, "extra_env": extra_env, "fex_env": fex_env,
            "dll_paths": dll_paths, "command": command}


def install_fex(plan):
    lab, prefix = plan["lab"], plan["prefix"]
    validate_prefix(lab, prefix.name)
    receipt = json.loads((lab / "fex-16k-build-result.json").read_text())
    dll = lab / "build/fex-arm64ec-16k/Bin/libarm64ecfex.dll"
    if not isinstance(receipt, dict) or not isinstance(receipt.get("artifact"), dict):
        raise ValueError("FEX requires a build receipt with an artifact identity")
    expected = receipt.get("artifact", {}).get("sha256")
    if not receipt.get("phase_passed") or digest(dll) != expected:
        raise ValueError("FEX DLL differs from its passing build receipt")
    system32 = prefix / "drive_c/windows/system32"
    if not system32.is_dir():
        raise ValueError("Run wineboot in this prefix first")
    target = system32 / "libarm64ecfex.dll"
    if target.is_symlink():
        if target.resolve() != dll.resolve():
            raise ValueError("Refusing to replace an unexpected FEX DLL symlink")
    elif target.exists():
        if not target.is_file() or digest(target) != expected:
            raise ValueError("Refusing to replace a non-matching libarm64ecfex.dll")
    else:
        target.symlink_to(dll.resolve())
    return expected


def link_addons(plan):
    links = []
    validate_prefix(plan["lab"], plan["prefix"].name)
    system32 = plan["prefix"] / "drive_c/windows/system32"
    for addon in (path / "aarch64-windows" for path in plan["dll_paths"]):
        for dll in sorted(addon.glob("*.dll")):
            target = system32 / dll.name
            if system32.is_dir() and not target.exists() and not target.is_symlink():
                target.symlink_to(dll.resolve())
                links.append(dll.name)
    return links


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--prefix", required=True, type=prefix_name, help="Prefix name under the lab's prefixes directory")
    parser.add_argument("--timeout", type=positive_timeout, default=120)
    parser.add_argument("--dry-run", action="store_true", help="Print the plan without processes, output directories or prefix changes")
    parser.add_argument("--install-fex", action="store_true",
                        help="Install the 16 KB FEX build as this prefix's x64 translator (after wineboot)")
    parser.add_argument("--winedebug", default="-all,err+all")
    parser.add_argument("--keep-server", action="store_true",
                        help="Leave the prefix's wineserver running, e.g. to inspect a program started by another run")
    parser.add_argument("--dll-overrides", default="mscoree,mshtml=",
                        help="WINEDLLOVERRIDES for this run. The default disables Mono/Gecko, which this "
                             "engine does not ship; otherwise an automatic prefix update waits on their "
                             "download dialog")
    parser.add_argument("--fex-env", action="append", default=[], metavar="FEX_NAME=VALUE")
    parser.add_argument("--dll-path", action="append", default=[], type=Path,
                        help="Add-on DLL directory searched before Wine's builtins (WINEDLLPATH), "
                             "e.g. work/gamebridge-wine-fex/stage/dxmt")
    parser.add_argument("--env", action="append", default=[], metavar="NAME=VALUE",
                        help="Extra environment for the program (not WINE*/DYLD*), e.g. SDL_RENDER_DRIVER=software")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args(argv)
    lab = lab_root()
    try:
        plan = prepare_plan(args, lab)
    except (OSError, RuntimeError, ValueError) as error:
        parser.error(str(error))
    if not args.install_fex and not plan["command"]:
        parser.error("give a command, --install-fex, or both")
    prefix, host, server, env = plan["prefix"], plan["host"], plan["server"], plan["environment"]
    if args.dry_run:
        print(json.dumps({"dry_run": True, "runtime_readiness_verified": False,
                          "prefix": str(prefix), "host": str(host), "server": str(server),
                          "command": [str(host), *plan["command"]] if plan["command"] else [],
                          "install_fex": args.install_fex, "dll_paths": [str(path) for path in plan["dll_paths"]],
                          "dll_overrides": args.dll_overrides, "timeout_seconds": args.timeout,
                          "keep_server": args.keep_server}, indent=2))
        return 0
    if not host.is_file() or not server.is_file():
        parser.error("Build the native host and wineserver before running a command")
    out = lab / "portable-runs" / (time.strftime("%Y%m%d-%H%M%S") + "-" + str(os.getpid()) + "-" + args.prefix + "-" + uuid.uuid4().hex[:8])
    out.mkdir(parents=True)
    result = {"engine": "native arm64 Wine + FEX (portable mode)", "prefix": str(prefix),
              "command": plan["command"], "fex_env": plan["fex_env"], "env": plan["extra_env"],
              "dll_path": [str(path) for path in plan["dll_paths"]], "addon_links": [],
              "dll_overrides": args.dll_overrides, "exit": 1}
    runtime_attempted = False
    status = 1
    def interrupted(signum, frame):
        raise SystemExit(128 + signum)
    with signal_handlers(interrupted):
        try:
            result["addon_links"] = link_addons(plan)
            if args.install_fex:
                result["fex_dll_sha256"] = install_fex(plan)
                runtime_attempted = True
                reg = run_bounded([str(host), "reg", "add", r"HKLM\Software\Microsoft\Wow64\amd64",
                                   "/ve", "/d", "libarm64ecfex.dll", "/f"],
                                  env=env, capture_output=True, text=True, timeout=60)
                result["fex_registry_exit"] = reg.returncode
                status = reg.returncode
            else:
                status = 0
            if status == 0 and plan["command"]:
                log_path = out / "runtime.log"
                result["log"] = str(log_path)
                with log_path.open("w") as log:
                    runtime_attempted = True
                    status = run_bounded([str(host), *plan["command"]], cwd=plan["cwd"], env=env,
                                         stdout=log, stderr=subprocess.STDOUT, timeout=args.timeout).returncode
            result["exit"] = status
        except subprocess.TimeoutExpired:
            status = 124
            result.update(exit=status, timed_out=True)
        except KeyboardInterrupt:
            status = 130
            result["exit"] = status
        except SystemExit as error:
            status = int(error.code) if isinstance(error.code, int) else 1
            result["exit"] = status
        except (OSError, RuntimeError, ValueError, KeyError) as error:
            status = 1
            result.update(exit=status, error=str(error))
        finally:
            # --keep-server is a successful-session option, never permission to
            # leave children running after failure or an interrupted registry call.
            if runtime_attempted and (not args.keep_server or status != 0):
                with signal_handlers(signal.SIG_IGN):
                    try:
                        cleanup = stop_prefix(server, prefix, run_bounded)
                        result["server_cleanup"] = cleanup
                        result["server_cleanup_exit"] = cleanup["kill_exit"]
                        if not cleanup["stopped"] and status == 0:
                            status = cleanup["wait_exit"] or cleanup["kill_exit"] or 1
                    except (OSError, subprocess.TimeoutExpired) as error:
                        result["cleanup_error"] = str(error)
                        if status == 0:
                            status = 1
    result["exit"] = status
    (out / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    print("Report: " + str(out / "result.json"))
    print(json.dumps({k: result.get(k) for k in ("exit", "fex_registry_exit", "server_cleanup_exit")}))
    if result.get("log"):
        print("\n".join(l for l in log_path.read_text(errors="replace").splitlines() if not l.startswith("dyld["))[-6000:])
    return status if status >= 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())

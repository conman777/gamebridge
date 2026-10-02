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
import time
from process_group import run_bounded


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--prefix", required=True, help="Prefix name under the lab's prefixes directory")
    parser.add_argument("--timeout", type=int, default=120)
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
    args = parser.parse_args()
    if not args.install_fex and not args.command:
        parser.error("give a command, --install-fex, or both")
    if not args.prefix.replace("-", "").isalnum():
        parser.error("prefix name must be alphanumeric")
    extra_env = dict(item.split("=", 1) for item in args.env if "=" in item)
    if len(extra_env) != len(args.env) or any(k.startswith(("WINE", "DYLD")) for k in extra_env):
        parser.error("--env takes NAME=VALUE and cannot set WINE* or DYLD* variables")
    fex_env = dict(item.split("=", 1) for item in args.fex_env if "=" in item)
    if len(fex_env) != len(args.fex_env) or not all(k.startswith("FEX_") for k in fex_env):
        parser.error("--fex-env takes FEX_NAME=VALUE")

    root = Path(__file__).resolve().parents[3]
    lab = root / "work/gamebridge-wine-fex"
    assert lab.resolve().is_relative_to(Path.home() / "Library/Application Support/GameBridge/Development")
    build = lab / "build/wine-arm64"
    host = build / "loader/wine-16k-standard"
    server = build / "server/wineserver"
    prefix = lab / "prefixes" / args.prefix
    out = lab / "portable-runs" / (time.strftime("%Y%m%d-%H%M%S") + "-" + str(os.getpid()) + "-" + args.prefix)
    out.mkdir(parents=True)

    env = {k: v for k, v in os.environ.items()
           if not k.startswith(("WINE", "DXMT", "DXVK", "FEX", "DYLD", "Steam", "STEAM"))}
    env.update(WINEPREFIX=str(prefix), WINESERVER=str(server), WINELOADER=str(host),
               WINELOADERNOEXEC="1", WINE_GAMEBRIDGE_PORTABLE="1", WINEDEBUG=args.winedebug, **fex_env, **extra_env)
    host_libs = lab / "stage/host/lib"
    if host_libs.is_dir():
        # Wine dlopens GnuTLS, FreeType etc. by bare name (build-host-libs.py stages them).
        env["DYLD_FALLBACK_LIBRARY_PATH"] = f"{host_libs}:/usr/local/lib:/usr/lib"
    addon_links = []
    if args.dll_path:
        env["WINEDLLPATH"] = ":".join(str(path.resolve()) for path in args.dll_path)
        # Outside prefix bootstrap Wine loads a builtin only when system32 has a file of
        # that name. Give add-on DLLs that Wine itself lacks (e.g. winemetal) an entry.
        system32 = prefix / "drive_c/windows/system32"
        for addon in (path / "aarch64-windows" for path in args.dll_path):
            for dll in sorted(addon.glob("*.dll")):
                target = system32 / dll.name
                if system32.is_dir() and not target.exists() and not target.is_symlink():
                    target.symlink_to(dll.resolve())
                    addon_links.append(dll.name)
    if args.dll_overrides is not None:
        env["WINEDLLOVERRIDES"] = args.dll_overrides

    result = {"engine": "native arm64 Wine + FEX (portable mode)", "prefix": str(prefix),
              "command": args.command, "fex_env": fex_env, "env": extra_env, "dll_path": [str(p) for p in args.dll_path], "addon_links": addon_links, "dll_overrides": args.dll_overrides}
    if args.install_fex:
        receipt = json.loads((lab / "fex-16k-build-result.json").read_text())
        dll = lab / "build/fex-arm64ec-16k/Bin/libarm64ecfex.dll"
        if not receipt.get("phase_passed") or digest(dll) != receipt["artifact"]["sha256"]:
            raise SystemExit("FEX DLL differs from its passing build receipt")
        system32 = prefix / "drive_c/windows/system32"
        if not system32.is_dir():
            raise SystemExit("Run wineboot in this prefix first")
        target = system32 / "libarm64ecfex.dll"
        if target.is_symlink() or not target.exists() or digest(target) != digest(dll):
            if target.exists() and not target.is_symlink():
                raise SystemExit("Refusing to replace a non-symlink libarm64ecfex.dll")
            target.unlink(missing_ok=True)
            target.symlink_to(dll.resolve())
        result["fex_dll_sha256"] = digest(dll)
        reg = run_bounded([str(host), "reg", "add", r"HKLM\Software\Microsoft\Wow64\amd64",
                           "/ve", "/d", "libarm64ecfex.dll", "/f"],
                          env=env, capture_output=True, text=True, timeout=60)
        result["fex_registry_exit"] = reg.returncode
        if reg.returncode:
            print(reg.stdout, reg.stderr)

    if args.command:
        program = Path(args.command[0])
        if program.is_file():
            program = program.resolve()
            args.command[0] = str(program)
        log_path = out / "runtime.log"
        with log_path.open("w") as log:
            try:
                run = run_bounded([str(host), *args.command],
                                  cwd=program.parent if program.is_file() else lab,
                                  env=env, stdout=log, stderr=subprocess.STDOUT, timeout=args.timeout)
                result["exit"] = run.returncode
            except subprocess.TimeoutExpired:
                result["exit"] = "timeout"
        result["log"] = str(log_path)

    if not args.keep_server:
        cleanup = run_bounded([str(server), "-k"], env=env, capture_output=True, timeout=10)
        result["server_cleanup_exit"] = cleanup.returncode
    (out / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    print("Report: " + str(out / "result.json"))
    print(json.dumps({k: result.get(k) for k in ("exit", "fex_registry_exit", "server_cleanup_exit")}))
    if args.command:
        print("\n".join(l for l in log_path.read_text(errors="replace").splitlines() if not l.startswith("dyld["))[-6000:])
    # Propagate failure to the shell: the program's own exit status, 124 for a timeout,
    # or 1 if FEX installation failed.
    if result.get("fex_registry_exit"):
        return 1
    status = result.get("exit", 0)
    return 124 if status == "timeout" else int(status)


if __name__ == "__main__":
    raise SystemExit(main())

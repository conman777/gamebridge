#!/usr/bin/env python3
"""Launch the existing Steam installation and CS2 in an isolated native Wine/FEX prefix.

Example:
  run-native-cs2.py --dry-run --steam-dir '/path/to/Steam' --prefix native-cs2
  run-native-cs2.py --steam-dir '/path/to/Steam' --prefix native-cs2 --timeout 180
  run-native-cs2.py --steam-dir '/path/to/Steam' --prefix native-cs2 --timeout 180 -- -novid -console

The short S: drive maps Steam's parent directory and launches
S:\\<Steam directory name>\\steam.exe, preserving Source 2's directory layout
and keeping Steam out of a drive root. This helper never replaces Steam/game
DLLs or reads account files or Steam settings. It initializes the isolated Wine prefix when needed
and installs FEX through run-portable.py's verified installation path.
--software-steam-browser disables GPU rendering only in Steam's CEF browser;
the game still uses DXMT. Sign-in pixels are not yet verified on this engine.
--dry-run validates installation paths and prints the planned launch as JSON
without creating a prefix, changing drive mappings or starting any process.
It does not verify the runtime, FEX receipts or DXMT artifacts.

--timeout bounds the Steam/game session, including a launch forwarded to an
existing client. At expiry or interruption the isolated runtime is stopped.
Bootstrap has separate bounded deadlines. Launch success is not verification
of rendering, gameplay, performance, Steam authentication or official servers.
"""

import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

# Passive plans also suppress bytecode writes by the shared helper imports.
sys.dont_write_bytecode = True

from process_group import run_bounded
from native_support import lab_root, positive_timeout, prefix_name, server_env, signal_handlers, stop_prefix, validate_lab, validate_prefix


DLL_OVERRIDES = "mscoree,mshtml=;d3d11,dxgi,d3d10core=b"
DEFAULT_GAME_ARGS = ("-novid", "-windowed", "-w", "1280", "-h", "720", "-console")
CS2_RELATIVE = "steamapps/common/Counter-Strike Global Offensive/game/bin/win64/cs2.exe"


def validate_paths(lab, name, steam_dir):
    validate_lab(lab)
    steam = steam_dir.expanduser().resolve(strict=True)
    if not steam.name:
        raise ValueError("Steam installation cannot be a filesystem root")
    for filename in ("steam.exe", CS2_RELATIVE):
        if not (steam / filename).is_file():
            raise ValueError(f"Steam directory is missing {filename}: {steam}")
    prefix = validate_prefix(lab, name)
    return prefix, steam


def map_steam_drive(prefix, steam, *, create=True):
    devices = prefix / "dosdevices"
    if devices.is_symlink() or (devices.exists() and not devices.is_dir()):
        raise ValueError(f"Refusing a symlink or non-directory dosdevices: {devices}")
    mapping = devices / "s:"
    target = steam.parent
    if mapping.is_symlink():
        if mapping.resolve() != target:
            raise ValueError(f"S: is already mapped to another directory: {mapping}")
    elif mapping.exists():
        raise ValueError(f"Refusing to overwrite the existing S: entry: {mapping}")
    elif create:
        devices.mkdir(parents=True, exist_ok=True)
        mapping.symlink_to(target, target_is_directory=True)
    return mapping


def steam_command(runner, lab, name, steam, timeout, game_args, software_browser=False, extra_steam_args=()):
    steam_flags = ["-cef-disable-gpu", "-cef-disable-gpu-compositing"] if software_browser else []
    directory = "S:\\" + steam.name
    return [sys.executable, str(runner), "--prefix", name,
            "--dll-path", str(lab / "stage/dxmt"), "--dll-overrides", DLL_OVERRIDES,
            "--timeout", str(timeout), "--keep-server",
            "start", "/wait", "/d", directory, directory + "\\steam.exe", *steam_flags, *extra_steam_args,
            "-applaunch", "730", *game_args]


def call_runner(command, timeout, *, env=None):
    # Register the helper before delivering an interruption that arrives
    # during Popen; its Wine children are stopped separately by prefix cleanup.
    pending = []
    process = None
    ignored = {sig for sig in (signal.SIGINT, signal.SIGTERM) if signal.getsignal(sig) == signal.SIG_IGN}
    try:
        with signal_handlers(lambda signum, frame: pending.append(signum) if signum not in ignored else None):
            process = subprocess.Popen(command, start_new_session=True, env=env)
        if pending:
            raise SystemExit(128 + pending[0])
        return process.wait(timeout=timeout)
    except BaseException:
        if process is not None:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()
        raise


def session(runner, lab, prefix, steam, timeout, game_args, software_browser=False, extra_steam_args=()):
    base = [sys.executable, str(runner), "--prefix", prefix.name]
    if not (prefix / "system.reg").is_file() or not (prefix / "drive_c/windows/system32").is_dir():
        status = call_runner([*base, "--timeout", "120", "wineboot", "-i"], 140)
        if status:
            return status
    # This also verifies FEX's passing receipt and registry entry on reuse.
    status = call_runner([*base, "--install-fex"], 80)
    if status:
        return status
    map_steam_drive(prefix, steam)
    deadline = time.monotonic() + timeout
    status = call_runner(steam_command(runner, lab, prefix.name, steam, timeout, game_args, software_browser, extra_steam_args), timeout + 20)
    if status:
        return status
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        return 124
    # Steam may forward -applaunch and exit while the real client/game keeps
    # running. Wait for that prefix, rather than ending the session at handoff.
    return call_runner([str(lab / "build/wine-arm64/server/wineserver"), "-w"],
                       remaining, env=server_env(prefix))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--steam-dir", required=True, type=Path, help="Existing full Steam installation containing CS2")
    parser.add_argument("--prefix", required=True, type=prefix_name, help="Isolated native lab prefix name")
    parser.add_argument("--timeout", type=positive_timeout, default=180, help="Session deadline in seconds (default: 180)")
    parser.add_argument("--dry-run", action="store_true",
                        help="Validate paths and print launch JSON without creating a prefix or starting processes")
    parser.add_argument("--software-steam-browser", action="store_true",
                        help="Disable GPU rendering in Steam's CEF browser; keep game DXMT enabled")
    parser.add_argument("--steam-arg", action="append", default=[], metavar="ARG",
                        help="Additional Steam argument before -applaunch; use --steam-arg=-flag for flags")
    parser.add_argument("game_args", nargs=argparse.REMAINDER, help="CS2 arguments after --; replace the windowed defaults")
    args = parser.parse_args(argv)
    lab = lab_root()
    runner = Path(__file__).resolve().with_name("run-portable.py")
    try:
        prefix, steam = validate_paths(lab, args.prefix, args.steam_dir)
        mapping = map_steam_drive(prefix, steam, create=False)  # Refuse collisions before bootstrapping anything.
    except (OSError, RuntimeError, ValueError) as error:
        parser.error(str(error))
    game_args = args.game_args[1:] if args.game_args[:1] == ["--"] else args.game_args
    game_args = game_args or DEFAULT_GAME_ARGS
    if args.dry_run:
        print(json.dumps({
            "dry_run": True,
            "runtime_readiness_verified": False,
            "prefix": str(prefix),
            "bootstrap_required": not (prefix / "system.reg").is_file() or not (prefix / "drive_c/windows/system32").is_dir(),
            "steam_drive": {"path": str(mapping), "target": str(steam.parent), "create_required": not mapping.is_symlink()},
            "dxmt_path": str(lab / "stage/dxmt"),
            "timeout_seconds": args.timeout,
            "command": steam_command(runner, lab, prefix.name, steam, args.timeout, game_args,
                                     args.software_steam_browser, args.steam_arg),
        }, indent=2))
        return 0
    status = 1
    def interrupted(signum, frame):
        raise SystemExit(128 + signum)
    with signal_handlers(interrupted):
        try:
            status = session(runner, lab, prefix, steam, args.timeout, game_args, args.software_steam_browser, args.steam_arg)
        except subprocess.TimeoutExpired:
            status = 124
        except KeyboardInterrupt:
            status = 130
        except SystemExit as error:
            status = int(error.code)
        except (OSError, RuntimeError, ValueError) as error:
            print(str(error), file=sys.stderr)
            status = 1
        finally:
            with signal_handlers(signal.SIG_IGN):
                try:
                    # Cleanup must never bootstrap a new Wine process after an
                    # early failure. -k returns 1 when this prefix is already stopped.
                    cleanup = stop_prefix(lab / "build/wine-arm64/server/wineserver", prefix, run_bounded)
                    if not cleanup["stopped"] and status == 0:
                        status = cleanup["wait_exit"] or cleanup["kill_exit"] or 1
                except (OSError, subprocess.TimeoutExpired) as error:
                    print(f"Native prefix cleanup failed: {error}", file=sys.stderr)
                    if status == 0:
                        status = 1
    print("Native CS2 session ended; this does not establish a gameplay pass.")
    return status if status >= 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())

"""Path and lifecycle contracts shared by the native development runners."""

import argparse
from contextlib import contextmanager
import os
from pathlib import Path
import re
import signal
import subprocess


def prefix_name(value):
    if not re.fullmatch(r"[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*", value):
        raise argparse.ArgumentTypeError("prefix must contain ASCII letters, digits and internal hyphens")
    return value


def positive_timeout(value):
    try:
        number = int(value)
    except (TypeError, ValueError) as error:
        raise argparse.ArgumentTypeError("timeout must be a positive number of seconds") from error
    if number <= 0:
        raise argparse.ArgumentTypeError("timeout must be a positive number of seconds")
    return number


def lab_root():
    return Path(__file__).resolve().parents[3] / "work/gamebridge-wine-fex"


def validate_lab(lab):
    development = Path.home() / "Library/Application Support/GameBridge/Development"
    if not lab.resolve().is_relative_to(development.resolve()):
        raise ValueError("Native runtime output must remain in local GameBridge Development")


def validate_prefix(lab, name):
    prefix_name(name)
    prefixes = lab / "prefixes"
    prefix = prefixes / name
    # Wine owns the drive links themselves, but these directories are where our
    # runners write links and receipts. Never follow a redirected directory.
    directories = [prefixes, prefix, prefix / "dosdevices", prefix / "drive_c",
                   prefix / "drive_c/windows", prefix / "drive_c/windows/system32"]
    for directory in directories:
        if directory.is_symlink() or (directory.exists() and not directory.is_dir()):
            raise ValueError(f"Refusing a symlink or non-directory native prefix directory: {directory}")
    if prefix.resolve().parent != prefixes.resolve():
        raise ValueError("Prefix must remain within this native lab's prefixes directory")
    return prefix


def server_env(prefix):
    environment = {key: value for key, value in os.environ.items()
                   if not key.startswith(("WINE", "DXMT", "DXVK", "FEX", "DYLD", "Steam", "STEAM"))}
    environment["WINEPREFIX"] = str(prefix)
    return environment


@contextmanager
def signal_handlers(handler):
    previous = {sig: signal.signal(sig, handler) for sig in (signal.SIGINT, signal.SIGTERM)}
    try:
        yield
    finally:
        for sig, original in previous.items():
            signal.signal(sig, original)


def stop_prefix(server, prefix, run, *, kill_timeout=10, wait_timeout=20):
    """Stop only this prefix and wait; an absent kill target is not a failure.

    Wine's -k exits 1 both for no lock owner and for some errors. A completed
    -w is therefore required even after status 1; neither status alone proves
    shutdown. ``run`` has the run_bounded signature and returns CompletedProcess.
    """
    environment = server_env(prefix)
    result = {"kill_exit": None, "wait_exit": None, "stopped": False}
    for action, timeout in (("kill", kill_timeout), ("wait", wait_timeout)):
        try:
            result[action + "_exit"] = run([str(server), "-k" if action == "kill" else "-w"],
                                           env=environment, timeout=timeout).returncode
        except (OSError, subprocess.TimeoutExpired) as error:
            # A timed-out kill helper does not establish that the server is gone.
            # Still try a bounded wait, and preserve both outcomes in the receipt.
            result[action + "_error"] = str(error)
    result["stopped"] = result["kill_exit"] in (0, 1) and result["wait_exit"] == 0
    return result

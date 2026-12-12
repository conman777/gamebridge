#!/usr/bin/env python3
"""Run reviewed synthetic checks and optional local packaging, never live engines or games."""
import argparse
from datetime import datetime, timezone
import fcntl
import json
import os
from pathlib import Path
import signal
import stat
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True

PROJECT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT / "Release"))
from package_app import check_paths
sys.path.insert(0, str(PROJECT / "EnginePrototype/wine-fex"))
from process_group import run_bounded
from native_support import signal_handlers

PYTHON_SUITES = {
    "Release": ["test_release_tooling", "test_native_sources"],
    "EnginePrototype/wine-fex": [
        "test_build_failure_paths", "test_native_acceptance", "test_native_support",
        "test_prepare_native_provider", "test_probe_native_steam_browser",
        "test_probe_portable_wine", "test_run_native_cs2", "test_run_portable",
        "test_build_snapshot", "test_build_native_provider", "test_build_native_host",
        "test_build_fixture", "test_packaged_native_acceptance",
    ],
    "Tools": ["test_compatibility_lab", "test_analyze_mvk_trace", "test_record_session", "test_scheduler_trial", "test_passive_cli", "test_verify_offline"],
}

# The optional loader development snapshot is not part of the launcher checkout.
if (PROJECT / "EnginePrototype/loader/build-platform.py").is_file():
    PYTHON_SUITES["EnginePrototype/loader"] = ["test_build_platform"]


def timestamp():
    return datetime.now(timezone.utc).isoformat()


def write_status(path, value):
    # Replacement leaves existing links/old inodes alone and readers see a whole record.
    descriptor, pending = tempfile.mkstemp(prefix=".auto-status-", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w") as stream:
            json.dump(value, stream, indent=2)
            stream.write("\n")
        os.replace(pending, path)
    finally:
        Path(pending).unlink(missing_ok=True)


def run_commands(commands, scratch, environment):
    """Supervise only the planned checks, with a restartable cache and live status."""
    def cancel(signum, frame):
        if signum == signal.SIGINT:
            raise KeyboardInterrupt
        raise SystemExit(128 + signum)
    with signal_handlers(cancel):
        _run_commands(commands, scratch, environment)


def _run_commands(commands, scratch, environment):
    scratch.mkdir(parents=True, exist_ok=True)
    descriptor = os.open(scratch / ".verification.lock",
                         os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        if not stat.S_ISREG(os.fstat(descriptor).st_mode):
            raise ValueError("Offline verification lock must be a regular file")
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise ValueError("An offline verification already owns this scratch directory") from error
        status_path = scratch / "auto-status.json"
        status = {"schemaVersion": 1, "state": "running", "startedAtUTC": timestamp(),
                  "finishedAtUTC": None, "completedSteps": 0, "totalSteps": len(commands),
                  "activeStep": None, "steps": [], "launchesSteamOrGames": False,
                  "launchesAppOrWine": False}
        try:
            write_status(status_path, status)
            for index, command in enumerate(commands):
                started = time.monotonic()
                step = {"number": index + 1, "name": command["name"], "state": "running",
                        "startedAtUTC": timestamp(), "argv": command["argv"], "cwd": command["cwd"]}
                status["activeStep"] = command["name"]
                status["steps"].append(step)
                write_status(status_path, status)
                print(f"[auto {index + 1}/{len(commands)}] {command['name']}", flush=True)
                command_environment = dict(environment, **command.get("environment", {}))
                completed = run_bounded(command["argv"], cwd=command["cwd"], env=command_environment,
                                        stdin=subprocess.DEVNULL, check=True,
                                        timeout=command.get("timeout", 900),
                                        termination_grace=command.get("terminationGrace", 3),
                                        capture_output=command.get("updatesDiagnosticBinary", False))
                if command.get("updatesDiagnosticBinary"):
                    binaries = completed.stdout.decode("utf-8").strip()
                    if not binaries or "\n" in binaries or len(binaries) > 4096:
                        raise ValueError("Swift returned an invalid diagnostic binary directory")
                    environment["GAMEBRIDGE_CHECK_BINARY"] = str(Path(binaries) / "gamebridge-check")
                step.update(state="passed", exitCode=0, seconds=round(time.monotonic() - started, 3))
                status["completedSteps"] += 1
                write_status(status_path, status)
            status["state"] = "passed"
        except BaseException as error:
            cancelled = isinstance(error, (KeyboardInterrupt, SystemExit))
            state = "cancelled" if cancelled else "timed-out" if isinstance(error, subprocess.TimeoutExpired) else "failed"
            status["state"] = state
            if status["steps"] and status["steps"][-1]["state"] == "running":
                exit_code = 130 if isinstance(error, KeyboardInterrupt) else (
                    error.code if isinstance(error, SystemExit) and isinstance(error.code, int) else (
                        error.returncode if isinstance(error, subprocess.CalledProcessError) else (
                            124 if isinstance(error, subprocess.TimeoutExpired) else 1)))
                status["steps"][-1].update(state=state, error=str(error), exitCode=exit_code,
                    seconds=round(time.monotonic() - started, 3))
            raise
        finally:
            status.update(activeStep=None, finishedAtUTC=timestamp())
            write_status(status_path, status)
    finally:
        os.close(descriptor)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run", action="store_true", help="Run only the offline checks listed in the plan")
    parser.add_argument("--package", action="store_true", help="Also compile/package a local candidate; no app launch or distribution signing")
    parser.add_argument("--scratch-dir", type=Path, default=PROJECT / ".build-artifacts/offline")
    parser.add_argument("--output-dir", type=Path, default=PROJECT / "dist/candidate")
    args = parser.parse_args()
    scratch, output = args.scratch_dir.absolute(), args.output_dir.absolute()
    check_paths(PROJECT, scratch, output)
    commands = [{"name": "Swift debug tests", "cwd": str(PROJECT), "argv": ["/usr/bin/xcrun", "swift", "test", "--disable-sandbox",
        "--scratch-path", str(scratch / "swift"), "--cache-path", str(scratch / "cache"),
        "--config-path", str(scratch / "config"), "--security-path", str(scratch / "security")]}]
    bin_command = list(commands[0]["argv"])
    bin_command[2] = "build"
    bin_command.append("--show-bin-path")
    commands.append({"name": "Locate debug diagnostic", "cwd": str(PROJECT), "argv": bin_command,
                     "updatesDiagnosticBinary": True, "timeout": 30})
    commands += [{"name": f"Python {directory} checks", "cwd": str(PROJECT / directory), "argv": [sys.executable, "-m", "unittest", *modules]}
                 for directory, modules in PYTHON_SUITES.items()]
    if args.package:
        commands.append({"name": "Swift optimized release tests", "cwd": str(PROJECT), "argv": ["/usr/bin/xcrun", "swift", "test",
            "--configuration", "release", "-debug-info-format", "none", "--disable-sandbox",
            "--scratch-path", str(scratch / "release/swift"), "--cache-path", str(scratch / "release/cache"),
            "--config-path", str(scratch / "release/config"), "--security-path", str(scratch / "release/security")]})
        commands.append({"name": "Package release candidate", "cwd": str(PROJECT), "argv": ["/bin/bash", "build.sh", "--release",
            "--scratch-dir", str(scratch / "release"), "--output-dir", str(output)]})
        commands.append({"name": "Verify artifact manifest and signatures", "cwd": str(PROJECT), "argv": [sys.executable,
            str(PROJECT / "Release/validate_artifact.py"), str(output / "GameBridge.app"),
            "--manifest", str(output / "GameBridge.manifest.json"), "--verify-signature"]})
        commands.append({"name": "Packaged release diagnostic checks", "cwd": str(PROJECT / "Tools"),
            "argv": [sys.executable, "-m", "unittest", "test_passive_cli"],
            "environment": {"GAMEBRIDGE_CHECK_BINARY": str(output / "GameBridge.app/Contents/MacOS/gamebridge-check")}})
    print(json.dumps({"scope": "Synthetic data, mocked runtime operations, system compilers/archive tools only",
        "launchesSteamOrGames": False, "launchesAppOrWine": False, "runsNetworkAdvisory": False,
        "executed": args.run, "statusFile": str(scratch / "auto-status.json"),
        "stop": "Interrupt this runner; its active owned process group is stopped and reaped",
        "restart": "Run the same command again; checks rerun using the existing isolated build caches",
        "commands": commands}, indent=2), flush=True)
    if not args.run:
        return
    environment = {key: value for key, value in os.environ.items()
                   if not key.startswith(("WINE", "DXMT", "DXVK", "FEX", "DYLD", "Steam", "STEAM"))}
    # Swift fixture tests use shell doubles in temporary directories to exercise
    # startup and exit paths. Do not force them into the refusal path. Preserve an
    # explicit caller setting. The CLI tests enforce safe mode in their own process.
    environment.update(PYTHONDONTWRITEBYTECODE="1",
        CLANG_MODULE_CACHE_PATH=str(scratch / "module-cache"),
        SWIFTPM_MODULECACHE_OVERRIDE=str(scratch / "module-cache"))
    run_commands(commands, scratch, environment)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("Offline verification cancelled; active owned commands stopped.", file=sys.stderr)
        sys.exit(130)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)

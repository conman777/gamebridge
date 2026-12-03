#!/usr/bin/env python3
"""Prepare or run one opt-in native Steam browser experiment.

The default is a dry run. --run-experiment temporarily replaces Valve's x64
browser helper with the reviewed forwarder, which adds --disable-gpu and
--single-process. Single-process mode reduces browser isolation. Steam's
-noverifyfiles skips its verification for this session so it does not replace
the diagnostic helper immediately. This is an experiment, not a default or a
claim that sign-in, CS2 rendering, or gameplay works.

Only executable files are hashed. Account files, Steam settings, credentials,
browser content, and process arguments are never inspected. The native helper
sets up the isolated prefix and bounds the session. Official executable backup
and recovery metadata are persisted before replacement. After prefix cleanup,
restoration replaces only our unchanged wrapper and preserves unexpected
updater/user changes and any preexisting original-helper copy.
"""

import argparse
from contextlib import contextmanager
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import uuid


NATIVE_HELPER = Path(__file__).resolve().with_name("run-native-cs2.py")
SPEC = importlib.util.spec_from_file_location("native_steam_browser_launcher", NATIVE_HELPER)
native = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(native)
HELPER_RELATIVE = "bin/cef/cef.win64/steamwebhelper.exe"
ORIGINAL_NAME = "steamwebhelper_gamebridge_original.exe"
WINDOWS_SESSION_NAMES = {"steam.exe", "steamservice.exe", "steamwebhelper.exe", ORIGINAL_NAME, "cs2.exe"}


@contextmanager
def regular_source(path):
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, "rb") as source:
        if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
            raise ValueError("Expected a regular executable file: " + str(path))
        yield source


def digest(path):
    value = hashlib.sha256()
    with regular_source(path) as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()


def running_session_names():
    # comm contains executable names, never command-line tokens or credentials.
    result = subprocess.run(["/bin/ps", "-axo", "comm="], capture_output=True, text=True, check=True, timeout=10)
    names = {line.strip().replace("\\", "/").rsplit("/", 1)[-1].strip('"').lower()
             for line in result.stdout.splitlines()}
    return sorted(names & WINDOWS_SESSION_NAMES)


def require_stopped():
    names = running_session_names()
    if names:
        raise RuntimeError("Close all Windows Steam, browser, and CS2 processes first: " + ", ".join(names))


@contextmanager
def defer_interruptions():
    pending = []
    try:
        with native.signal_handlers(lambda signum, frame: pending.append(signum)):
            yield
    finally:
        if pending:
            raise SystemExit(128 + pending[0])


@contextmanager
def staged_copy(source, directory, *, source_hash=None):
    with tempfile.NamedTemporaryFile(dir=directory, prefix=".gamebridge-browser-", delete=False) as staged:
        path = Path(staged.name)
        try:
            with regular_source(source) as contents:
                shutil.copyfileobj(contents, staged)
                source_mode = os.fstat(contents.fileno()).st_mode & 0o777
            staged.flush()
            os.fsync(staged.fileno())
            os.fchmod(staged.fileno(), source_mode)
            if source_hash is not None and digest(path) != source_hash:
                raise RuntimeError("Source executable changed; refusing replacement: " + str(source))
            yield path
        finally:
            path.unlink(missing_ok=True)


def exclusive_copy(source, destination, source_hash):
    with staged_copy(source, destination.parent, source_hash=source_hash) as path:
        os.link(path, destination)  # Complete independent copy; EEXIST never overwrites another file.
        return file_identity(path)


def file_identity(path):
    info = path.lstat()
    return [info.st_dev, info.st_ino]


def hold_file(destination, record, recovery_path):
    # The placeholder belongs to this run. Rename the actual live inode into it
    # atomically, preserving whichever file an updater most recently published.
    with tempfile.NamedTemporaryFile(dir=destination.parent, prefix=".gamebridge-browser-held-", delete=False) as held:
        path = Path(held.name)
    entry = {"path": str(path), "live_path": str(destination), "state": "planned"}
    record.setdefault("held_files", []).append(entry)
    persist(record, recovery_path)
    os.replace(destination, path)
    entry["state"] = "retained"
    entry["identity"] = file_identity(path)
    persist(record, recovery_path)
    return path, entry


def held_matches(path, expected_identity, expected_hash):
    return (not path.is_symlink() and path.is_file() and file_identity(path) == expected_identity
            and digest(path) == expected_hash)


def return_held_if_absent(path, destination, entry):
    # Preserve both files if another writer recreated the live pathname.
    try:
        os.link(path, destination, follow_symlinks=False)
        entry["returned_to_live_path"] = True
    except FileExistsError:
        entry["concurrent_live_file_preserved"] = True


def replace_owned(source, destination, expected_identity, expected_hash, source_hash, record, recovery_path):
    """Take custody, validate that exact inode, and publish exclusively; retain all held files."""
    with staged_copy(source, destination.parent, source_hash=source_hash) as staged:
        path, entry = hold_file(destination, record, recovery_path)
        if not held_matches(path, expected_identity, expected_hash):
            entry["state"] = "unexpected-file-retained"
            return_held_if_absent(path, destination, entry)
            raise RuntimeError("Executable changed; preserving held file and live replacement: " + str(path))
        entry["state"] = "validated-file-retained"
        try:
            os.link(staged, destination)
        except OSError as error:
            return_held_if_absent(path, destination, entry)
            raise RuntimeError("Could not exclusively publish the executable; preserving both files: " + str(destination)) from error
        return file_identity(staged)


def retire_owned(destination, expected_identity, expected_hash, record, recovery_path):
    path, entry = hold_file(destination, record, recovery_path)
    if not held_matches(path, expected_identity, expected_hash):
        entry["state"] = "unexpected-file-retained"
        return_held_if_absent(path, destination, entry)
        raise RuntimeError("Original-helper copy changed; preserving held file and live replacement: " + str(path))
    entry["state"] = "validated-file-retained"
    if destination.exists() or destination.is_symlink():
        entry["concurrent_live_file_preserved"] = True
        raise RuntimeError("Another writer recreated the original-helper copy; preserving it")


def persist(record, destination):
    with tempfile.NamedTemporaryFile(mode="w", dir=destination.parent, prefix=".recovery-", delete=False) as staged:
        path = Path(staged.name)
        try:
            json.dump(record, staged, indent=2)
            staged.write("\n")
            staged.flush()
            os.fsync(staged.fileno())
            os.replace(path, destination)
        finally:
            path.unlink(missing_ok=True)


def prepare(args):
    lab = native.lab_root()
    prefix, steam = native.validate_paths(lab, args.prefix, args.steam_dir)
    native.map_steam_drive(prefix, steam, create=False)
    helper = steam / HELPER_RELATIVE
    original = helper.with_name(ORIGINAL_NAME)
    wrapper = args.wrapper.expanduser().resolve(strict=True)
    for path in (helper, wrapper):
        if path.is_symlink() or not path.is_file():
            raise ValueError("Expected a regular executable file: " + str(path))
        with regular_source(path) as executable:
            if executable.read(2) != b"MZ":
                raise ValueError("Expected a Windows PE executable: " + str(path))
    if not helper.resolve().is_relative_to(steam):
        raise ValueError("Browser helper must remain inside the selected Steam installation")
    official_hash, wrapper_hash = digest(helper), digest(wrapper)
    if official_hash == wrapper_hash:
        raise ValueError("Steam's helper already matches the diagnostic wrapper; recover it before another experiment")
    original_present = original.exists() or original.is_symlink()
    if original_present and (original.is_symlink() or not original.is_file() or digest(original) != official_hash):
        raise ValueError("Existing original-helper copy differs from Steam's current helper; refusing replacement")
    require_stopped()
    command = [sys.executable, str(NATIVE_HELPER), "--steam-dir", str(steam), "--prefix", args.prefix,
               "--timeout", str(args.timeout), "--software-steam-browser", "--steam-arg=-noverifyfiles"]
    return {"lab": lab, "prefix": prefix, "helper": helper, "original": original, "wrapper": wrapper,
            "official_identity": file_identity(helper),
            "official_sha256": official_hash, "wrapper_sha256": wrapper_hash,
            "preserve_original_copy": original_present, "command": command,
            "timeout": args.timeout, "browser_flags": ["--disable-gpu", "--single-process"],
            "reduced_browser_isolation": True, "session_verification_skipped": True, "ui_verified": False}


def stop_native_prefix(plan):
    server = plan["lab"] / "build/wine-arm64/server/wineserver"
    environment = native.server_env(plan["prefix"])
    kill_status = native.call_runner([str(server), "-k"], 10, env=environment)
    # Wine also returns 1 when no server owns the lock. The native launcher may
    # already have stopped it; only a completed wait and absent processes permit restore.
    if kill_status not in (0, 1):
        raise RuntimeError(f"Native prefix cleanup -k returned {kill_status}; backup retained")
    wait_status = native.call_runner([str(server), "-w"], 20, env=environment)
    if wait_status:
        raise RuntimeError(f"Native prefix cleanup -w returned {wait_status}; backup retained")
    require_stopped()  # A surviving game/browser must not still be writing or using the executable.


def experiment(plan):
    out = plan["lab"] / "experiments/native-steam-browser" / uuid.uuid4().hex
    out.mkdir(parents=True)
    backup = out / "steamwebhelper-original.exe"
    recovery_path = out / "recovery.json"
    record = {"helper": str(plan["helper"]), "original_copy": str(plan["original"]), "backup": str(backup),
              "official_sha256": plan["official_sha256"], "wrapper_sha256": plan["wrapper_sha256"],
              "preexisting_original_copy": plan["preserve_original_copy"], "created_original_copy": False,
              "prefix": str(plan["prefix"]), "phase": "prepared", "ui_verified": False,
              "browser_flags": plan["browser_flags"], "reduced_browser_isolation": True,
              "session_verification_skipped": True}
    launch_attempted = False
    status = 1
    try:
        with defer_interruptions():
            exclusive_copy(plan["helper"], backup, plan["official_sha256"])
            if digest(backup) != plan["official_sha256"]:
                raise RuntimeError("Official helper changed during backup; refusing replacement")
            persist(record, recovery_path)  # Recovery exists before either Steam file is changed.
            require_stopped()
            if not plan["preserve_original_copy"]:
                # Exclusive link creates a complete copy without overwriting a concurrently created file.
                record["created_original_identity"] = exclusive_copy(backup, plan["original"], plan["official_sha256"])
                record["created_original_copy"] = True
                persist(record, recovery_path)
            elif digest(plan["original"]) != plan["official_sha256"] or plan["original"].is_symlink():
                raise RuntimeError("Preexisting original-helper copy changed; refusing replacement")
            record["installed_wrapper_identity"] = replace_owned(plan["wrapper"], plan["helper"],
                        plan["official_identity"], plan["official_sha256"], plan["wrapper_sha256"], record, recovery_path)
            record["phase"] = "wrapped"
            persist(record, recovery_path)
        launch_attempted = True
        status = native.call_runner(plan["command"], plan["timeout"] + 300)
    except subprocess.TimeoutExpired:
        status = 124
    except KeyboardInterrupt:
        status = 130
    except SystemExit as error:
        status = int(error.code)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        record["error"] = str(error)
        status = 1
    finally:
        with native.signal_handlers(signal.SIG_IGN):
            try:
                if launch_attempted:
                    stop_native_prefix(plan)
                else:
                    require_stopped()
                record["native_prefix_stopped"] = True
                helper = plan["helper"]
                current = digest(helper) if helper.is_file() and not helper.is_symlink() else None
                if current == plan["wrapper_sha256"]:
                    replace_owned(backup, helper, record.get("installed_wrapper_identity"),
                                  plan["wrapper_sha256"], plan["official_sha256"], record, recovery_path)
                    current = digest(helper)
                record["official_helper_restored"] = current == plan["official_sha256"]
                if not record["official_helper_restored"]:
                    raise RuntimeError("Helper changed unexpectedly; preserving it and the recovery backup")
                if record["created_original_copy"]:
                    original = plan["original"]
                    if original.exists() or original.is_symlink():
                        retire_owned(original, record.get("created_original_identity"),
                                     plan["official_sha256"], record, recovery_path)
                        record["created_original_copy"] = False
                    else:
                        record["created_original_copy"] = False
                record["phase"] = "restored"
            except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
                record["cleanup_error"] = str(error)
                record["phase"] = "recovery-required"
                if status == 0:
                    status = 1
            finally:
                persist(record, recovery_path)
    print(json.dumps({"status": status, "recovery": str(recovery_path), **record}, indent=2))
    return status if status >= 0 else 1


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--steam-dir", required=True, type=Path)
    parser.add_argument("--prefix", required=True, type=native.prefix_name)
    parser.add_argument("--wrapper", required=True, type=Path)
    parser.add_argument("--timeout", type=int, choices=(90, 600), default=90)
    parser.add_argument("--run-experiment", action="store_true", help="Explicitly opt into the temporary executable replacement")
    args = parser.parse_args(argv)
    try:
        plan = prepare(args)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        parser.error(str(error))
    if not args.run_experiment:
        print(json.dumps({"dry_run": True, **plan}, indent=2, default=str))
        return 0
    def interrupted(signum, frame):
        raise SystemExit(128 + signum)
    with native.signal_handlers(interrupted):
        return experiment(plan)


if __name__ == "__main__":
    raise SystemExit(main())

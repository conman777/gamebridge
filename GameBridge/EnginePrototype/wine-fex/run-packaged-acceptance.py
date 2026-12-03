#!/usr/bin/env python3
"""Passively plan acceptance of a relocated, sealed experimental provider.

No arguments or --dry-run launches nothing and writes nothing. Future --run
requires explicit SHA-pinned provider/fixture receipts, a new workspace run
directory, and GAMEBRIDGE_SAFE_MODE=0. Only the reviewed native-combined and
cross-process-graphics authored fixtures are accepted. --cpu-only is a combined
fixture diagnosis, always incomplete. No downloads, Steam, games, or shipping.
"""
import sys
sys.dont_write_bytecode = True

import argparse
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import re
import shutil
import signal
import select
import stat
import subprocess
import time
import threading
import uuid

from native_support import signal_handlers
from process_group import _kill_process_group

HERE = Path(__file__).resolve().parent
WORKSPACE = HERE.parents[2]
SPEC = importlib.util.spec_from_file_location("packaged_provider_parser", HERE / "prepare-native-provider.py")
provider_parser = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(provider_parser)
SHA = re.compile(r"[0-9a-f]{64}")
IMAGE = re.compile(r"GAMEBRIDGE_IMAGE_LOADED pid=(\d+) dev=(\d+) ino=(\d+) size=(\d+) path_hex=([0-9a-f]+)")
CPU_STAGES = {"process_ipc_child", "process_ipc", "tls_worker", "protected_page"}
FIXTURES = {"native-combined": ("gamebridge-integration.exe", ("integration.c", "shaders.h"), "build-fixture.py"),
            "cross-process-graphics": ("gamebridge-cross-process-graphics.exe", ("cross-process-graphics.c",), "build-cross-process-graphics.py")}
COPIES = {"fex/libarm64ecfex.dll": "libarm64ecfex.dll", **{"dxmt/aarch64-windows/" + name: name for name in provider_parser.DXMT_DLLS}}
NATIVE_ROLES = {"ntdll": "wine/lib/wine/aarch64-unix/ntdll.so", "winemetal_unix": "dxmt/aarch64-unix/winemetal.so"}
MAX_LOG = 32 * 1024 * 1024
FROZEN_16K_MANIFEST = "98f3715655ea00a036919076e6c287dfc89ff67098a7779ac610b98f8ef7b897"


def plain_path(path, *, existing=True):
    path = Path(os.path.abspath(path.expanduser()))
    for part in [path, *path.parents]:
        try:
            value = part.lstat()
        except FileNotFoundError:
            continue
        if stat.S_ISLNK(value.st_mode):
            raise ValueError("Symbolic links are forbidden in selected input/output paths: " + str(part))
    if existing and not path.exists():
        raise ValueError("Missing explicit input: " + str(path))
    return path


def snapshot(path, maximum=512 * 1024 * 1024, *, capture=False):
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, "rb") as stream:
        before = os.fstat(stream.fileno())
        if not stat.S_ISREG(before.st_mode) or not 0 <= before.st_size <= maximum:
            raise ValueError("Input must be a bounded regular file: " + str(path))
        digest, count, chunks = hashlib.sha256(), 0, []
        deadline = time.monotonic() + 120
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            count += len(chunk)
            if count > before.st_size or time.monotonic() > deadline:
                raise ValueError("Input grew or exceeded its inspection deadline")
            digest.update(chunk)
            if capture:
                chunks.append(chunk)
        after = os.fstat(stream.fileno())
    identity = lambda value: (value.st_dev, value.st_ino, value.st_size, value.st_mode, value.st_mtime_ns, value.st_ctime_ns)
    if count != before.st_size or identity(before) != identity(after):
        raise ValueError("Input changed while being inspected")
    result = {"path": str(path), "sha256": digest.hexdigest(), "dev": before.st_dev, "ino": before.st_ino,
              "size": count, "executable": bool(before.st_mode & 0o111), "mtime_ns": before.st_mtime_ns, "ctime_ns": before.st_ctime_ns}
    return (result, b"".join(chunks)) if capture else result


def sealed_json(path, expected):
    if not isinstance(expected, str) or not SHA.fullmatch(expected):
        raise ValueError("Receipts require an explicit reviewed SHA-256")
    identity, data = snapshot(path, 16 * 1024 * 1024, capture=True)
    if identity["sha256"] != expected:
        raise ValueError("Receipt differs from its explicit SHA-256")
    value = json.loads(data)
    if not isinstance(value, dict):
        raise ValueError("Receipt/manifest must contain an object")
    return value, identity


def verify_inputs(args):
    deadline = time.monotonic() + 120
    root, receipt_path, fixture_receipt = map(plain_path, (args.provider, args.provider_receipt, args.fixture_receipt))
    if any(not path.is_relative_to(WORKSPACE) for path in (root, receipt_path, fixture_receipt)):
        raise ValueError("Acceptance inputs must be explicit workspace artifacts, not external labs")
    receipt, receipt_id = sealed_json(receipt_path, args.provider_receipt_sha256)
    if (receipt.get("recipe") != "prepare-native-provider" or receipt.get("prepared") is not True
            or receipt.get("experimental") is not True or receipt.get("shipping_eligible") is not False):
        raise ValueError("Provider requires its experimental prepared-package receipt")
    manifest, manifest_id = sealed_json(root / "provider.json", receipt.get("manifest_sha256"))
    if (type(manifest.get("schemaVersion")) is not int or manifest.get("schemaVersion") != 1 or manifest.get("id") != "native-wine-fex-dxmt"
            or manifest.get("architecture") != "arm64" or manifest.get("experimental") is not True
            or manifest.get("rosettaRequired") is not False):
        raise ValueError("Only the declared experimental native provider is eligible")
    if not isinstance(manifest.get("minOS"), str) or not re.fullmatch(r"[1-9]\d*(?:\.\d{1,3}){0,2}", manifest["minOS"]):
        raise ValueError("Provider requires an explicit macOS deployment target")
    components = manifest.get("components")
    if not isinstance(components, list) or not 1 <= len(components) <= 20000 or receipt.get("files") != len(components):
        raise ValueError("Provider inventory count differs from its receipt")
    files, identities, total = {}, {}, 0
    for component in components:
        if time.monotonic() > deadline:
            raise ValueError("Provider inspection exceeded its deadline")
        relative = provider_parser.safe_relative(component["path"])
        if relative in files or relative == "provider.json" or type(component.get("executable")) is not bool:
            raise ValueError("Duplicate/reserved or malformed provider component")
        path = plain_path(root / relative)
        value = snapshot(path)
        if value["sha256"] != component.get("sha256") or value["executable"] != component["executable"]:
            raise ValueError("Provider file identity differs: " + relative)
        if "bytes" in component and component["bytes"] != value["size"]:
            raise ValueError("Provider file size differs: " + relative)
        files[relative], identities[relative] = path, value
        total += value["size"]
        if total > 4 * 1024 * 1024 * 1024:
            raise ValueError("Provider inventory exceeds the total byte limit")
    actual = set()
    entries_seen = 0
    for directory, folders, names in os.walk(root, followlinks=False):
        entries_seen += len(folders) + len(names)
        if entries_seen > 40000 or time.monotonic() > deadline:
            raise ValueError("Provider directory inspection exceeds its bounds")
        for name in folders:
            plain_path(Path(directory) / name)
        for name in names:
            relative = str((Path(directory) / name).relative_to(root))
            if relative != "provider.json":
                actual.add(relative)
    if actual != set(files):
        raise ValueError("Provider contains missing or unlisted files")
    for relative in (manifest.get("wineRelativePath"), manifest.get("wineserverRelativePath"), *NATIVE_ROLES.values()):
        if relative not in files:
            raise ValueError("Provider lacks an inventoried native pipeline image")
        provider_parser.native_image(files[relative], executable=relative in (manifest["wineRelativePath"], manifest["wineserverRelativePath"]))
    prefix_components = manifest.get("prefixComponents", [])
    if len(prefix_components) != len(COPIES):
        raise ValueError("Provider has duplicate or missing prefix components")
    copies = {entry["sourcePath"]: entry["targetPath"] for entry in prefix_components}
    if copies != {source: "drive_c/windows/system32/" + name for source, name in COPIES.items()}:
        raise ValueError("Provider prefix DLL provisioning is not the reviewed translator layout")
    for relative in COPIES:
        if relative not in files or provider_parser.pe_identity(files[relative]).get("arm64ec") is not True:
            raise ValueError("Translator/DXMT DLL is not a verified ARM64EC image")
    entries = manifest.get("registryEntries")
    if entries != [{"key": r"HKLM\Software\Microsoft\Wow64\amd64", "valueName": None, "value": "libarm64ecfex.dll", "type": "REG_SZ"}]:
        raise ValueError("Provider registry declaration is outside the reviewed translator configuration")
    build, build_id = sealed_json(fixture_receipt, args.fixture_receipt_sha256)
    kind = build.get("fixture")
    if kind not in FIXTURES or (kind == "native-combined" and (type(build.get("schema_version")) is not int or build.get("schema_version") != 1)):
        raise ValueError("Fixture is not a reviewed authored acceptance recipe")
    if (build.get("build_passed") is not True or type(build.get("returncode")) is not int or build["returncode"] != 0
            or build.get("machine") != "AMD64" or build.get("runtime_launched") is not False):
        raise ValueError("Fixture lacks a strict passing account-free build receipt")
    if kind == "native-combined" and (build.get("inputs_stable") is not True
            or not isinstance(build.get("input_identities_before"), dict) or not build["input_identities_before"]
            or build["input_identities_before"] != build.get("input_identities_after")):
        raise ValueError("Combined fixture requires matching stable build-input identities")
    name, sources, builder = FIXTURES[kind]
    recorded = [build[key] for key in ("path", "executable") if key in build]
    if not recorded or any(not isinstance(value, str) or Path(value).name != name for value in recorded):
        raise ValueError("Fixture receipt names an unexpected executable")
    executable = plain_path(fixture_receipt.parent / name)
    fixture_id = snapshot(executable)
    pe = provider_parser.pe_identity(executable, require_dll=False)
    if (pe["raw_machine"] != 0x8664 or pe["arm64ec"] or pe["dll"] or pe["resource_only"]
            or fixture_id["sha256"] != build.get("sha256") or fixture_id["size"] != build.get("bytes")):
        raise ValueError("Fixture must be the exact ordinary AMD64 executable from its receipt")
    scripts = (builder, "process_group.py", "native_support.py", "prepare-native-provider.py") if kind == "native-combined" else (builder, "process_group.py")
    for group, names in (("sources", sources), ("build_scripts", scripts)):
        expected = {name: snapshot(HERE / name)["sha256"] for name in names}
        actual_group = build.get(group)
        historical_helpers = kind == "cross-process-graphics" and group == "build_scripts"
        if historical_helpers:
            if not isinstance(actual_group, dict) or set(actual_group) != set(expected) or any(not isinstance(value, str) or not SHA.fullmatch(value) for value in actual_group.values()):
                raise ValueError("Historical fixture requires its recorded builder/helper hashes")
        elif actual_group != expected:
            raise ValueError("Fixture was not built from the current reviewed " + group)
    if kind == "native-combined":
        records = build["input_identities_before"]
        keys = {"source:" + name for name in sources} | {"script:" + name for name in scripts} | {"tool:zig", "header:windows.h", "header:d3d11.h", "header:dxgi.h"}
        if set(records) != keys or build.get("compiler") != records["tool:zig"]:
            raise ValueError("Combined fixture build provenance has incomplete source/tool/header identities")
        for key, value in records.items():
            if (not isinstance(value, dict) or not isinstance(value.get("sha256"), str) or not SHA.fullmatch(value["sha256"])
                    or any(type(value.get(field)) is not int or value[field] < 0 for field in ("bytes", "device", "inode", "mtime_ns", "ctime_ns"))
                    or not 0 < value["bytes"] <= 512 * 1024 * 1024
                    or any(not isinstance(value.get(field), str) or not Path(value[field]).is_absolute() for field in ("path", "resolved_path"))):
                raise ValueError("Combined fixture build provenance has malformed identities")
            group, name = key.split(":", 1)
            if group in ("source", "script") and value["sha256"] != build["sources" if group == "source" else "build_scripts"][name]:
                raise ValueError("Combined fixture build provenance contradicts source/helper hashes")
    if args.cpu_only and kind != "native-combined":
        raise ValueError("CPU-only diagnosis requires the native-combined fixture")
    return {"root": root, "manifest": manifest, "files": files, "identities": identities,
            "fixture": executable, "kind": kind, "fixture_identity": fixture_id,
            "receipt_allows_run": kind == "native-combined",
            "known_source_blockers": ["Frozen provider uses a 16KiB host-page design; independent 4KiB Windows protection requires a reviewed source replacement before native API acceptance."] if manifest_id["sha256"] == FROZEN_16K_MANIFEST else [],
            "fixture_provenance": "stable source/helper/compiler/header identities" if kind == "native-combined" else "legacy sealed executable/current fixture source/historical two-script hashes; stable toolchain identities were not recorded; passive-only",
            "seals": {"provider_receipt": receipt_id, "provider_manifest": manifest_id, "fixture_receipt": build_id}}


def output_path(path, inputs):
    path = plain_path(path, existing=False)
    base = WORKSPACE / "GameBridge/.build-artifacts"
    if not path.is_relative_to(base) or not path.name.startswith("acceptance-") or path.exists():
        raise ValueError("Use a new acceptance-* directory inside workspace GameBridge/.build-artifacts")
    for source in inputs:
        if path == source or path.is_relative_to(source) or source.is_relative_to(path):
            raise ValueError("Acceptance output overlaps an input artifact")
    return path


def clean_environment(context, run_root):
    root, manifest = context["root"], context["manifest"]
    # Wineboot initializes its private proxy registry through built-in WinINet.
    environment = {"PATH": "/usr/bin:/bin", "LANG": "C", "LC_ALL": "C", "HOME": str(run_root / "home"),
                   "TMPDIR": str(run_root / "tmp"), "TMP": str(run_root / "tmp"), "TEMP": str(run_root / "tmp"),
                   "XDG_CACHE_HOME": str(run_root / "cache"), "WINEPREFIX": str(run_root / "prefix"), "WINEARCH": "win64",
                   "WINELOADERNOEXEC": "1", "WINE_GAMEBRIDGE_PORTABLE": "1", "WINE_GAMEBRIDGE_IMAGE_IDENTITY": "1",
                   "WINEDEBUG": "-all,err+all", "DYLD_PRINT_LIBRARIES": "1",
                   "WINEDLLOVERRIDES": "mscoree,mshtml=;winhttp=;winemenubuilder.exe=d;d3d11,dxgi,d3d10core=b"}
    for key, entries in manifest.get("relativeEnvironment", {}).items():
        if key not in {"WINELOADER", "WINESERVER", "WINEDLLPATH", "DYLD_FALLBACK_LIBRARY_PATH"} or not isinstance(entries, list) or not entries:
            raise ValueError("Provider environment contains an unreviewed setting")
        paths = [plain_path(root / provider_parser.safe_relative(value)) for value in entries]
        environment[key] = ":".join(map(str, paths))
    for key, relative in (("WINELOADER", manifest["wineRelativePath"]), ("WINESERVER", manifest["wineserverRelativePath"])):
        if environment.get(key) != str(root / relative):
            raise ValueError("Provider loader/server environment is inconsistent")
    return environment


def evaluate(output, artifacts, *, kind, cpu_only, exit_status, stopped, unchanged):
    observed = {role: set() for role in artifacts}
    by_path, errors = {value["path"]: role for role, value in artifacts.items()}, []
    for line in output.splitlines():
        if line.startswith("GAMEBRIDGE_IMAGE_LOADED"):
            match = IMAGE.fullmatch(line)
            if not match:
                errors.append("Malformed descriptor evidence"); continue
            pid, dev, ino, size = map(int, match.groups()[:4])
            try:
                path = os.fsdecode(bytes.fromhex(match.group(5)))
            except ValueError:
                errors.append("Malformed descriptor path"); continue
            role = by_path.get(path)
            if not role and Path(path).name in {Path(value["path"]).name for value in artifacts.values()}:
                errors.append("Unexpected path for protected image: " + path)
            if role:
                expected = artifacts[role]
                if pid <= 0 or (dev, ino, size) != (expected["dev"], expected["ino"], expected["size"]):
                    errors.append("Conflicting descriptor identity: " + role)
                else:
                    observed[role].add(pid)
        match = re.fullmatch(r"dyld\[(\d+)\]: (?:<(?:[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}|no uuid)> )?(/.+)", line)
        if match:
            role = by_path.get(match.group(2))
            if role in NATIVE_ROLES:
                observed[role].add(int(match.group(1)))
            elif Path(match.group(2)).name in {Path(artifacts[key]["path"]).name for key in NATIVE_ROLES if key in artifacts}:
                errors.append("Unexpected Unix pipeline image: " + match.group(2))
    fixture_pids = observed.get("fixture", set())
    native = len(fixture_pids) >= 2 and fixture_pids <= observed.get("fex", set()) and fixture_pids <= observed.get("ntdll", set())
    graphics = bool(fixture_pids & observed.get("d3d11", set()) & observed.get("dxgi", set()) & observed.get("winemetal", set()) & observed.get("winemetal_unix", set()))
    lines = set(output.splitlines())
    stages = {line.removeprefix("GAMEBRIDGE_STAGE_PASS stage=") for line in lines if line.startswith("GAMEBRIDGE_STAGE_PASS stage=")}
    valid = exit_status == 0 and stopped and unchanged and not errors and "FAIL" not in output
    cpu = kind == "native-combined" and CPU_STAGES <= stages and "GAMEBRIDGE_CPU_ONLY_DIAGNOSTIC_PASS cpu=1 graphics=SKIPPED overall=INCOMPLETE" in lines
    combined = kind == "native-combined" and CPU_STAGES | {"d3d11_swapchain"} <= stages and "GAMEBRIDGE_FIXTURE_PASS cpu_api=1 graphics_api=1 runtime_provider=UNVERIFIED" in lines
    cross = kind == "cross-process-graphics" and "GAMEBRIDGE_CROSS_PROCESS_RESULT api_checks=PASS foreign_hwnd=1 create_swapchain=1 clear_present=1 resize=1 release_destroy=1 child_cleanup=1 displayed_pixels=UNVERIFIED runtime_provider=UNVERIFIED" in lines
    full = valid and native and graphics and not cpu_only and not cpu and (combined or cross)
    return {"cpu_diagnostic_verified": bool(valid and native and cpu_only and cpu), "native_pipeline_api_verified": bool(full),
            "cross_process_graphics_api_verified": bool(full and cross), "native_child_routing_verified": bool(valid and native),
            "identity_errors": errors, "observed_image_pids": {key: sorted(value) for key, value in observed.items() if value},
            "unix_identity_evidence": "exact dyld paths plus unchanged SHA-verified files; not descriptor evidence",
            "displayed_pixels_verified": False, "steam_verified": False, "gameplay_verified": False,
            "shipping_eligible": False, "overall_acceptance_passed": False}


def atomic_json(path, value):
    temporary = path.with_name("." + path.name + "." + uuid.uuid4().hex)
    with temporary.open("x") as stream:
        json.dump(value, stream, indent=2); stream.write("\n")
    temporary.replace(path)


class CappedLog:
    """Bound stdout/stderr without limiting legitimate prefix DLL/cache writes."""
    def __init__(self, path):
        self.file = path.open("xb")
        self.read_fd, self.write_fd = os.pipe()
        self.exceeded, self.stop = threading.Event(), threading.Event()
        self.done, self.eof, self.error = threading.Event(), False, None
        self.thread = threading.Thread(target=self.read, daemon=True)
        self.thread.start()

    def read(self):
        written = 0
        try:
            while not self.stop.is_set():
                if not select.select([self.read_fd], [], [], 0.1)[0]:
                    continue
                chunk = os.read(self.read_fd, 65536)
                if not chunk:
                    self.eof = True
                    break
                remaining = max(0, MAX_LOG - written)
                self.file.write(chunk[:remaining]); written += min(remaining, len(chunk))
                if len(chunk) > remaining:
                    self.exceeded.set()
        except BaseException as error:
            self.error = str(error)
        finally:
            try:
                os.close(self.read_fd); self.file.close()
            except OSError as error:
                self.error = str(error)
            self.done.set()

    def finish(self):
        if self.write_fd is not None:
            os.close(self.write_fd); self.write_fd = None
        self.thread.join(timeout=2)
        if self.thread.is_alive():
            self.stop.set(); self.thread.join(timeout=2)
        if not self.done.is_set() or not self.eof or self.error:
            raise RuntimeError("Process log drain failed: " + (self.error or "EOF/completion unconfirmed"))


class OwnedForeground:
    """Own a foreground child and its process group, including TERM-resistant children."""
    def __init__(self, argv, *, environment, cwd, log):
        # Construction owns no OS resources. Callers establish their finally
        # before start(), eliminating a constructor-return ownership gap.
        self.argv, self.environment, self.cwd, self.log_path = argv, environment, cwd, log
        self.log, self.process, self.closed = None, None, False

    def start(self):
        pending = []
        previous = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM)}
        def deferred(signum, frame):
            if previous[signum] != signal.SIG_IGN:
                pending.append(signum)
        try:
            # Defer interruption until Popen's returned child is owned locally.
            with signal_handlers(deferred):
                self.log = CappedLog(self.log_path)
                self.process = subprocess.Popen(self.argv, env=self.environment, cwd=self.cwd, stdin=subprocess.DEVNULL,
                                                stdout=self.log.write_fd, stderr=subprocess.STDOUT, start_new_session=True)
                os.close(self.log.write_fd); self.log.write_fd = None
                if pending:
                    raise SystemExit(128 + pending[0])
        except BaseException:
            self.close()
            raise

    def close(self):
        if self.closed:
            return self.process.returncode if self.process else None
        # Also stop descendants if the leader has already exited.
        with signal_handlers(signal.SIG_IGN):
            try:
                if self.process:
                    _kill_process_group(self.process, 1)
                    self.process.wait(timeout=5)
                if self.log:
                    self.log.finish()
                return self.process.returncode if self.process else None
            finally:
                self.closed = True

    def wait(self, timeout):
        deadline = time.monotonic() + timeout
        while self.process.poll() is None:
            if self.log.exceeded.is_set():
                raise RuntimeError("Process log exceeded its byte limit")
            if self.log.error:
                raise RuntimeError("Process log failed: " + self.log.error)
            if time.monotonic() >= deadline:
                raise subprocess.TimeoutExpired(self.argv, timeout)
            time.sleep(0.02)
        return subprocess.CompletedProcess(self.argv, self.process.returncode)


def run_capped(argv, *, environment, cwd, log, timeout):
    owner = OwnedForeground(argv, environment=environment, cwd=cwd, log=log)
    try:
        owner.start()
        result = owner.wait(timeout)
    finally:
        owner.close()
    if owner.log.exceeded.is_set():
        raise RuntimeError("Process log exceeded its byte limit")
    return result


def verify_registry(path):
    text = snapshot(path, 16 * 1024 * 1024, capture=True)[1].decode("utf-8")
    header = "[Software\\\\Microsoft\\\\Wow64\\\\amd64]"
    sections, values, active = 0, [], False
    for line in text.splitlines():
        if line.startswith("["):
            active = line == header or line.startswith(header + " ")
            sections += active
        elif active and line.startswith("@="):
            values.append(line)
    if sections != 1 or values != ['@="libarm64ecfex.dll"']:
        raise ValueError("Flushed prefix registry lacks one exact translator binding")


def final_integrity(context, args, prefix, copied):
    try:
        if verify_inputs(args) != context:
            raise ValueError("Input artifacts changed during acceptance")
        if copied is not None:
            verify_registry(prefix / "system.reg")
            for value in copied.values():
                if snapshot(Path(value["path"])) != value:
                    raise ValueError("A prepared prefix DLL changed during acceptance")
        return True, None
    except (OSError, ValueError, KeyError, TypeError) as error:
        return False, str(error)


def execute(context, args, root):
    if os.environ.get("GAMEBRIDGE_SAFE_MODE") != "0":
        raise ValueError("Future --run requires explicit GAMEBRIDGE_SAFE_MODE=0; safe mode blocks native execution")
    if not context["receipt_allows_run"]:
        raise ValueError("Historical cross-process receipts are passive-only until a reviewed stable-toolchain seal is recreated")
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise ValueError("Native execution requires an ARM64 Mac")
    minimum = tuple(map(int, context["manifest"]["minOS"].split(".")))
    host_os = tuple(map(int, platform.mac_ver()[0].split(".")))
    if host_os < minimum:
        raise ValueError("Provider requires a newer macOS deployment target")
    environment = clean_environment(context, root)
    root.parent.mkdir(parents=True, exist_ok=True)
    root.mkdir(mode=0o700)
    lock = os.open(root / ".owner.lock", os.O_CREAT | os.O_EXCL | os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    state = {"schema_version": 1, "state": "running", "phase": "preparing", "phases": [], "experimental": True,
             "provider_seals": context["seals"], "fixture_kind": context["kind"], "cpu_only": args.cpu_only,
             "fixture_provenance": context["fixture_provenance"],
             "known_source_blockers": context["known_source_blockers"],
             "overall_acceptance_passed": False, "shipping_eligible": False, "network_requested_by_tool": False}
    deadline, cleanup, errors, status = time.monotonic() + args.timeout, [], [], 1
    host, server = environment["WINELOADER"], environment["WINESERVER"]
    prefix = root / "prefix"
    def phase(name):
        state["phase"] = name
        state["phases"].append({"name": name, "started": time.time()})
        atomic_json(root / "status.json", state)
        print("Acceptance phase: " + name, flush=True)
    def command(argv, name, commands):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise subprocess.TimeoutExpired(argv, args.timeout)
        worker = OwnedForeground(argv, environment=environment, cwd=root, log=root / (name + ".log"))
        commands.append(worker)
        worker.start()
        result = worker.wait(min(60, remaining) if name != "fixture" else remaining)
        state["phases"][-1]["command_exit"] = result.returncode
        atomic_json(root / "status.json", state)
        if result.returncode != 0:
            raise RuntimeError(name + " exited " + str(result.returncode))
    def with_server(name, action):
        phase(name)
        owner = None
        commands = []
        result = {"phase": name, "kill_exit": None, "wait_exit": None, "reaped": False, "stopped": False}
        try:
            owner = OwnedForeground([server, "-f", "-p" + str(args.timeout)], environment=environment, cwd=root, log=root / (name + "-server.log"))
            owner.start()
            state["server_pid"] = owner.process.pid
            atomic_json(root / "status.json", state)
            ready_deadline = min(deadline, time.monotonic() + 10)
            prefix_stat = prefix.stat()
            socket = Path("/private/tmp") / (".wine-" + str(os.getuid())) / f"server-{prefix_stat.st_dev:x}-{prefix_stat.st_ino:x}/socket"
            while not socket.exists():
                if owner.process.poll() is not None or owner.log.exceeded.is_set() or time.monotonic() > ready_deadline:
                    raise RuntimeError("Owned foreground wineserver did not become ready")
                time.sleep(0.05)
            if not stat.S_ISSOCK(socket.lstat().st_mode) or socket.lstat().st_uid != os.getuid():
                raise ValueError("Private prefix server socket has an unexpected owner or type")
            action(commands)
            if owner.process.poll() is not None or owner.log.exceeded.is_set():
                raise RuntimeError("Owned foreground server exited or overflowed its log before shutdown")
        finally:
            with signal_handlers(signal.SIG_IGN):
                try:
                    for option, key, timeout in (("-k", "kill_exit", 10), ("-w", "wait_exit", 20)) if owner else []:
                        try:
                            result[key] = run_capped([server, option], environment=environment, cwd=root,
                                                     log=root / (name + key + ".log"), timeout=timeout).returncode
                        except (OSError, subprocess.TimeoutExpired, RuntimeError) as error:
                            result[key + "_error"] = str(error)
                finally:
                    if owner:
                        try:
                            result["server_exit"] = owner.close(); result["reaped"] = True
                        except (OSError, subprocess.TimeoutExpired, RuntimeError) as error:
                            result["reap_error"] = str(error)
                    # Wine services inherit their launcher's log descriptor.
                    # Drain it after the private server has stopped those services.
                    for worker in commands:
                        try:
                            worker.close()
                            if worker.log and worker.log.exceeded.is_set():
                                raise RuntimeError("Process log exceeded its byte limit")
                        except (OSError, subprocess.TimeoutExpired, RuntimeError) as error:
                            result["command_cleanup_error"] = str(error)
                    result["stopped"] = (result["reaped"] and result["kill_exit"] in (0, 1)
                                         and result["wait_exit"] == 0 and "command_cleanup_error" not in result)
                    cleanup.append(result)
                    state.pop("server_pid", None)
                    atomic_json(root / "status.json", state)
        if not result["stopped"]:
            raise RuntimeError("Private prefix server shutdown was not verified")
    def interrupted(signum, frame):
        raise SystemExit(128 + signum)
    try:
        with signal_handlers(interrupted):
            try:
                for name in ("home", "tmp", "cache", "prefix"):
                    (root / name).mkdir(mode=0o700)
                with_server("prefix-boot", lambda commands: command([host, "wineboot.exe", "-u"], "prefix-boot", commands))
                phase("copy-translators")
                system32 = plain_path(prefix / "drive_c/windows/system32")
                for source, name in COPIES.items():
                    target = system32 / name
                    if target.exists() or target.is_symlink():
                        target.rename(system32 / (name + ".original-" + uuid.uuid4().hex))
                    shutil.copyfile(context["files"][source], target)
                    target.chmod(0o644)
                    if snapshot(target)["sha256"] != context["identities"][source]["sha256"]:
                        raise ValueError("Translator copy differs from its inventoried source")
                with_server("translator-registry", lambda commands: command([host, "reg.exe", "add", r"HKLM\Software\Microsoft\Wow64\amd64", "/ve", "/t", "REG_SZ", "/d", "libarm64ecfex.dll", "/f"], "translator-registry", commands))
                verify_registry(prefix / "system.reg")
                artifacts = {"fixture": context["fixture_identity"], **{role: context["identities"][relative] for role, relative in NATIVE_ROLES.items()}}
                copied = {name: snapshot(system32 / name) for name in COPIES.values()}
                for role, name in (("fex", "libarm64ecfex.dll"), ("d3d11", "d3d11.dll"), ("dxgi", "dxgi.dll"), ("winemetal", "winemetal.dll")):
                    artifacts[role] = snapshot(system32 / name)
                with_server("fixture", lambda commands: command([host, str(context["fixture"])] + (["--cpu-only"] if args.cpu_only else []), "fixture", commands))
                status = 0
            except subprocess.TimeoutExpired as error:
                status = 124; errors.append(str(error))
            except (KeyboardInterrupt, SystemExit) as error:
                status = 130 if isinstance(error, KeyboardInterrupt) else int(error.code); errors.append("Interrupted; owned groups stopped")
            except (OSError, RuntimeError, ValueError) as error:
                errors.append(str(error))
            finally:
                with signal_handlers(signal.SIG_IGN):
                    phase("verifying-preserved-inputs")
                    unchanged, integrity_error = final_integrity(context, args, prefix, locals().get("copied"))
                    if integrity_error:
                        errors.append(integrity_error)
                    if errors and status == 0:
                        status = 1
                    output = (root / "fixture.log").read_text(errors="replace") if (root / "fixture.log").exists() else ""
                    result = evaluate(output, locals().get("artifacts", {}), kind=context["kind"], cpu_only=args.cpu_only,
                                      exit_status=status, stopped=bool(cleanup) and all(value["stopped"] and value["reaped"] for value in cleanup), unchanged=unchanged)
                    if context["known_source_blockers"]:
                        result["native_pipeline_api_verified"] = result["cross_process_graphics_api_verified"] = False
                    passed = result["cpu_diagnostic_verified"] if args.cpu_only else result["native_pipeline_api_verified"]
                    state.update(state="passed-diagnostic-incomplete" if passed and args.cpu_only else "passed-api-incomplete" if passed else "failed",
                                 phase="finished", exit=status, errors=errors, cleanup=cleanup, inputs_unchanged=unchanged, **result)
                    atomic_json(root / "status.json", state); atomic_json(root / "result.json", state)
    finally:
        fcntl.flock(lock, fcntl.LOCK_UN); os.close(lock)
    print(json.dumps({"result": str(root / "result.json"), **state}, indent=2))
    return 0 if passed else status if status > 0 else 1


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("provider", "provider-receipt", "fixture-receipt", "output-dir"):
        parser.add_argument("--" + name, type=Path)
    for name in ("provider-receipt-sha256", "fixture-receipt-sha256"):
        parser.add_argument("--" + name)
    parser.add_argument("--cpu-only", action="store_true")
    parser.add_argument("--timeout", type=int, default=120)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--run", action="store_true")
    modes.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)
    required = (args.provider, args.provider_receipt, args.fixture_receipt, args.provider_receipt_sha256, args.fixture_receipt_sha256)
    try:
        if not 1 <= args.timeout <= 300:
            raise ValueError("Timeout must be between 1 and 300 seconds")
        if args.run and os.environ.get("GAMEBRIDGE_SAFE_MODE") != "0":
            raise ValueError("GAMEBRIDGE_SAFE_MODE blocks execution; future --run requires explicit value 0")
        if not any(required) and not args.run:
            print(json.dumps({"mode": "passive-plan", "verified": False, "required_inputs": ["provider", "provider-receipt + SHA256", "fixture-receipt + SHA256", "new workspace acceptance-* output"], "runtime_launched": False, "overall_acceptance_passed": False}, indent=2)); return 0
        if not all(required) or (args.run and args.output_dir is None):
            raise ValueError("Explicit provider and fixture paths/receipt SHA values are required; --run also needs --output-dir")
        context = verify_inputs(args)
        if args.run and not context["receipt_allows_run"]:
            raise ValueError("Historical cross-process receipts are passive-only until a reviewed stable-toolchain seal is recreated")
        root = output_path(args.output_dir or WORKSPACE / "GameBridge/.build-artifacts/acceptance-plan", [context["root"], context["fixture"].parent, *[Path(value["path"]) for value in context["seals"].values()]])
        environment = clean_environment(context, root)
        if not args.run:
            print(json.dumps({"mode": "passive-plan", "verified": True, "provider_files": len(context["files"]), "seals": context["seals"],
                              "fixture": str(context["fixture"]), "fixture_kind": context["kind"], "cpu_only": args.cpu_only,
                              "fixture_provenance": context["fixture_provenance"],
                              "receipt_allows_run": context["receipt_allows_run"],
                              "known_source_blockers": context["known_source_blockers"],
                              "output": str(root), "environment": environment, "runtime_launched": False,
                              "verification_scope": "sealed file/source identities only; runtime and displayed pixels remain unverified",
                              "commands": {"server": [environment["WINESERVER"], "-f", "-p" + str(args.timeout)],
                                           "boot": [environment["WINELOADER"], "wineboot.exe", "-u"],
                                           "registry": [environment["WINELOADER"], "reg.exe", "add", r"HKLM\Software\Microsoft\Wow64\amd64", "/ve", "/t", "REG_SZ", "/d", "libarm64ecfex.dll", "/f"],
                                           "fixture": [environment["WINELOADER"], str(context["fixture"])] + (["--cpu-only"] if args.cpu_only else []),
                                           "stop": [environment["WINESERVER"], "-k"], "wait": [environment["WINESERVER"], "-w"]},
                              "phases": ["owned foreground server", "new prefix boot", "copy inventoried DLLs", "translator registry + flush", "authored fixture", "prefix-only stop + server reap", "input integrity"],
                              "overall_acceptance_passed": False, "shipping_eligible": False, "network_requested_by_tool": False}, indent=2)); return 0
        return execute(context, args, root)
    except (OSError, ValueError, RuntimeError, KeyError, TypeError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    raise SystemExit(main())

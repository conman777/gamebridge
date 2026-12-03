#!/usr/bin/env python3
"""Plan or explicitly run the account-free combined native API acceptance fixture.

The default is passive: no processes, prefix changes or receipts are created.
--inventory prints current executable/receipt hashes for sealing a reviewed
manifest; it still performs no writes. --run requires a complete pinned manifest
and an already booted acceptance-* prefix with its verified FEX link installed.

The full fixture includes child IPC, TLS, independent 4 KB protections, D3D11
readback and Present. Actual loaded PE descriptor identities require the adjacent
Wine identity patch. Missing evidence always fails. Displayed pixels, Steam,
authentication, game compatibility and performance remain separate final gates.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import stat
import struct
import subprocess
import sys
import uuid

sys.dont_write_bytecode = True

from native_support import lab_root, positive_timeout, prefix_name, server_env, signal_handlers, stop_prefix, validate_lab, validate_prefix
from process_group import run_bounded


FORMATS = {
    "host": "macho-arm64", "server": "macho-arm64", "ntdll": "macho-arm64",
    "fex": "pe-arm64ec", "d3d11": "pe-arm64ec", "dxgi": "pe-arm64ec",
    "d3d10core": "pe-arm64ec", "winemetal": "pe-arm64ec", "winemetal_unix": "macho-arm64",
    "fixture": "pe-amd64", "fixture_receipt": "json", "fex_receipt": "json",
}
IMAGE_RE = re.compile(r"^GAMEBRIDGE_IMAGE_LOADED pid=(\d+) dev=(\d+) ino=(\d+) size=(\d+) path_hex=([0-9a-f]+)$")
REQUIRED_STAGES = {"process_ipc_child", "process_ipc", "tls_worker", "protected_page", "d3d11_swapchain"}


def artifact_path(lab, relative):
    path = Path(relative)
    if path.is_absolute() or not path.parts or any(part in (".", "..") for part in path.parts):
        raise ValueError("Artifact paths must be relative to the native lab without traversal")
    result = (lab / path).resolve()
    if not result.is_relative_to(lab.resolve()):
        raise ValueError("Artifact escapes the native lab: " + relative)
    return result


def inspect_format(header, expected, read_at=None):
    if expected == "macho-arm64":
        if len(header) < 8 or struct.unpack_from("<II", header) != (0xFEEDFACF, 0x0100000C):
            raise ValueError("Expected thin ARM64 Mach-O; universal/Intel files are not native identity evidence")
    elif expected.startswith("pe-"):
        if len(header) < 64 or header[:2] != b"MZ":
            raise ValueError("Expected Windows PE")
        offset = struct.unpack_from("<I", header, 0x3C)[0]
        if offset < 64 or offset + 24 > len(header) or header[offset:offset + 4] != b"PE\0\0":
            raise ValueError("Missing or out-of-range Windows PE header")
        machine = struct.unpack_from("<H", header, offset + 4)[0]
        if expected == "pe-amd64" and machine != 0x8664:
            raise ValueError("Expected AMD64 fixture")
        if expected == "pe-arm64ec" and machine not in (0xA641, 0xA64E, 0x8664):
            raise ValueError("Expected ARM64EC-compatible PE machine field")
        if expected == "pe-arm64ec":
            optional = offset + 24
            optional_size = struct.unpack_from("<H", header, offset + 20)[0]
            section_count = struct.unpack_from("<H", header, offset + 6)[0]
            if optional + optional_size > len(header) or optional_size < 200 or struct.unpack_from("<H", header, optional)[0] != 0x20B:
                raise ValueError("ARM64EC requires a complete PE32+ optional header")
            image_base = struct.unpack_from("<Q", header, optional + 24)[0]
            directory_count = struct.unpack_from("<I", header, optional + 108)[0]
            if directory_count < 11:
                raise ValueError("ARM64EC requires load-config/CHPE metadata")
            config_rva, config_size = struct.unpack_from("<II", header, optional + 112 + 10 * 8)
            if not config_rva or config_size < 208 or section_count > 96:
                raise ValueError("ARM64EC load-config metadata is absent or invalid")
            sections = optional + optional_size
            if sections + section_count * 40 > len(header):
                raise ValueError("PE section table is incomplete")
            def rva_bytes(rva, count):
                for index in range(section_count):
                    section = sections + index * 40
                    virtual_size, start, raw_size, raw_start = struct.unpack_from("<IIII", header, section + 8)
                    if start <= rva and rva - start + count <= raw_size and rva - start + count <= max(raw_size, virtual_size):
                        file_offset = raw_start + rva - start
                        result = read_at(file_offset, count) if read_at else header[file_offset:file_offset + count]
                        if len(result) == count:
                            return result
                raise ValueError("ARM64EC metadata points outside file-backed PE sections")
            config = rva_bytes(config_rva, 208)
            if struct.unpack_from("<I", config)[0] < 208:
                raise ValueError("ARM64EC load-config is too short for CHPE metadata")
            metadata_va = struct.unpack_from("<Q", config, 200)[0]
            if metadata_va < image_base:
                raise ValueError("ARM64EC CHPE metadata pointer is invalid")
            version, code_map, code_count = struct.unpack("<III", rva_bytes(metadata_va - image_base, 12))
            if not version or not code_map or not 0 < code_count <= 1000000:
                raise ValueError("ARM64EC code map metadata is absent")
            rva_bytes(code_map, 8)


def snapshot(path, expected_format):
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, "rb") as source:
        before = os.fstat(source.fileno())
        if not stat.S_ISREG(before.st_mode):
            raise ValueError("Artifact is not a regular executable/receipt: " + str(path))
        header = source.read(1024 * 1024)
        def read_at(offset, count):
            if offset < 0 or offset + count > before.st_size:
                return b""
            position = source.tell()
            try:
                source.seek(offset)
                return source.read(count)
            finally:
                source.seek(position)
        inspect_format(header, expected_format, read_at)
        digest = hashlib.sha256(header)
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
        after = os.fstat(source.fileno())
        if (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns) != (
                after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns):
            raise ValueError("Artifact changed while being hashed: " + str(path))
    return {"path": str(path), "sha256": digest.hexdigest(), "dev": before.st_dev,
            "ino": before.st_ino, "size": before.st_size, "format": expected_format}


def read_manifest(path):
    manifest = json.loads(path.read_text())
    if not isinstance(manifest, dict) or not isinstance(manifest.get("artifacts"), dict):
        raise ValueError("Native acceptance manifest must contain an artifact object")
    if manifest.get("schema_version") != 1 or manifest.get("engine") != "native-wine-fex-dxmt":
        raise ValueError("Unsupported native acceptance manifest")
    if manifest.get("experimental") is not True:
        raise ValueError("The native API fixture must retain experimental status; it cannot authorize provider shipping")
    if set(manifest.get("artifacts", {})) != set(FORMATS):
        raise ValueError("Manifest must identify the complete native fixture pipeline")
    for role, expected_format in FORMATS.items():
        entry = manifest["artifacts"][role]
        if not isinstance(entry, dict) or entry.get("format") != expected_format or not isinstance(entry.get("path"), str) or not isinstance(entry.get("sha256", ""), str):
            raise ValueError("Invalid manifest artifact: " + role)
    return manifest


def verify_artifacts(manifest, lab, *, pinned=True):
    artifacts = {}
    for role, expected_format in FORMATS.items():
        entry = manifest["artifacts"][role]
        if pinned and not re.fullmatch(r"[0-9a-f]{64}", entry.get("sha256", "")):
            raise ValueError("Manifest requires a reviewed SHA-256 for " + role)
        artifacts[role] = snapshot(artifact_path(lab, entry["path"]), expected_format)
        if pinned and artifacts[role]["sha256"] != entry["sha256"]:
            raise ValueError("Artifact differs from the pinned manifest: " + role)
    return artifacts


def verify_receipts(artifacts):
    fex = json.loads(Path(artifacts["fex_receipt"]["path"]).read_text())
    if not isinstance(fex, dict) or not isinstance(fex.get("artifact"), dict) or not fex.get("phase_passed") or fex["artifact"].get("machine") != "ARM64EC" or fex["artifact"].get("sha256") != artifacts["fex"]["sha256"]:
        raise ValueError("FEX requires a passing ARM64EC/export-inspected build receipt for this exact DLL")
    fixture = json.loads(Path(artifacts["fixture_receipt"]["path"]).read_text())
    if not isinstance(fixture, dict) or not isinstance(fixture.get("sources"), dict) or not fixture.get("build_passed") or fixture.get("sha256") != artifacts["fixture"]["sha256"]:
        raise ValueError("Fixture differs from its passing build receipt")
    source = Path(__file__).resolve().parent
    for name in ("integration.c", "shaders.h"):
        if fixture.get("sources", {}).get(name) != hashlib.sha256((source / name).read_bytes()).hexdigest():
            raise ValueError("Fixture was not built from the current source: " + name)


def evaluate_output(output, artifacts, exit_status, cleanup, unchanged):
    observed = {role: set() for role in artifacts}
    conflicts = []
    by_path = {entry["path"]: role for role, entry in artifacts.items()}
    for line in output.splitlines():
        match = IMAGE_RE.fullmatch(line)
        if match:
            pid, dev, inode, size = map(int, match.groups()[:4])
            try:
                path = os.fsdecode(bytes.fromhex(match.group(5)))
            except ValueError:
                conflicts.append("Malformed image path")
                continue
            role = by_path.get(path)
            if role:
                expected = artifacts[role]
                if (dev, inode, size) != (expected["dev"], expected["ino"], expected["size"]):
                    conflicts.append("Mapped descriptor differs for " + role)
                else:
                    observed[role].add(pid)
        dyld = re.match(r"^dyld\[(\d+)\]:", line)
        if dyld:
            for role in ("ntdll", "winemetal_unix"):
                if line.endswith(artifacts[role]["path"]):
                    observed[role].add(int(dyld.group(1)))
    fixture_pids = observed["fixture"]
    children_native = len(fixture_pids) >= 2 and fixture_pids <= observed["fex"] and fixture_pids <= observed["ntdll"]
    graphics_pids = (fixture_pids & observed["d3d11"] & observed["dxgi"] &
                     observed["winemetal"] & observed["winemetal_unix"])
    stages = {line.removeprefix("GAMEBRIDGE_STAGE_PASS stage=") for line in output.splitlines()
              if line.startswith("GAMEBRIDGE_STAGE_PASS stage=")}
    fixture_pass = (exit_status == 0 and REQUIRED_STAGES <= stages and
                    "GAMEBRIDGE_FIXTURE_PASS cpu_api=1 graphics_api=1 runtime_provider=UNVERIFIED" in output.splitlines() and
                    "GAMEBRIDGE_STAGE_FAIL" not in output and "GAMEBRIDGE_CPU_ONLY_DIAGNOSTIC_PASS" not in output)
    identities = children_native and bool(graphics_pids) and not conflicts and unchanged
    return {"fixture_api_verified": fixture_pass, "loaded_pipeline_identities_verified": identities,
            "child_native_routing_verified": children_native,
            "observed_image_pids": {role: sorted(pids) for role, pids in observed.items() if pids},
            "identity_errors": conflicts, "artifacts_unchanged": unchanged,
            "native_pipeline_api_verified": fixture_pass and identities and cleanup.get("stopped", False),
            "cross_process_graphics_verified": False, "coherent_graphics_verified": False,
            "display_verified": False, "overall_acceptance_passed": False,
            "remaining_gates": ["cross-process top-level fixture API/lifecycle and displayed pixels", "direct inspection of displayed combined-fixture rendering", "ordinary Steam browser and authentication",
                                "per-game rendering/input/audio/official online play/performance", "supported-Mac and OS matrix"]}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--manifest", type=Path, default=Path(__file__).with_name("native-acceptance-manifest.example.json"))
    parser.add_argument("--prefix", type=prefix_name, default="acceptance-fixture")
    parser.add_argument("--timeout", type=positive_timeout, default=60)
    actions = parser.add_mutually_exclusive_group()
    actions.add_argument("--dry-run", action="store_true", help="Explicit passive planning mode (the default)")
    actions.add_argument("--run", action="store_true", help="Explicitly run the full account-free Windows fixture")
    actions.add_argument("--inventory", action="store_true", help="Print current hashes to seal a manifest; no writes or processes")
    args = parser.parse_args(argv)
    lab = lab_root()
    try:
        validate_lab(lab)
        prefix = validate_prefix(lab, args.prefix)
        if not args.prefix.startswith("acceptance-"):
            raise ValueError("Use a dedicated acceptance-* prefix; never reuse a Steam/game prefix")
        manifest = read_manifest(args.manifest)
        paths = {role: artifact_path(lab, entry["path"]) for role, entry in manifest["artifacts"].items()}
        if args.inventory:
            artifacts = verify_artifacts(manifest, lab, pinned=False)
            for role, entry in manifest["artifacts"].items():
                entry["sha256"] = artifacts[role]["sha256"]
            print(json.dumps(manifest, indent=2))
            return 0
        if not args.run:
            print(json.dumps({"dry_run": True, "prefix": str(prefix),
                              "command": [str(paths["host"]), str(paths["fixture"])],
                              "fixture_mode": "full CPU and graphics; no --cpu-only",
                              "manifest_pinned": all(re.fullmatch(r"[0-9a-f]{64}", entry.get("sha256", ""))
                                                     for entry in manifest["artifacts"].values()),
                              "runtime_readiness_verified": False,
                              "required_preparation": ["apply/review identity patch and build native host", "boot isolated acceptance prefix",
                                                       "install exact FEX DLL and translator registry entry", "seal reviewed artifact hashes"],
                              "display_verified": False, "overall_acceptance_passed": False}, indent=2))
            return 0
        artifacts = verify_artifacts(manifest, lab)
        verify_receipts(artifacts)
        if not (prefix / "system.reg").is_file() or not (prefix / "drive_c/windows/system32").is_dir():
            raise ValueError("Boot the dedicated acceptance prefix explicitly before running this fixture")
        fex_link = prefix / "drive_c/windows/system32/libarm64ecfex.dll"
        if not fex_link.is_symlink() or fex_link.resolve() != paths["fex"]:
            raise ValueError("Acceptance prefix must link the exact manifest FEX DLL; no automatic replacement")
    except (OSError, RuntimeError, ValueError, KeyError) as error:
        parser.error(str(error))
    run_id = uuid.uuid4().hex
    out = lab / "acceptance-runs" / run_id
    out.mkdir(parents=True)
    log_path = out / "runtime.log"
    environment = server_env(prefix)
    environment.update(WINESERVER=str(paths["server"]), WINELOADER=str(paths["host"]),
                       WINELOADERNOEXEC="1", WINE_GAMEBRIDGE_PORTABLE="1", WINE_GAMEBRIDGE_IMAGE_IDENTITY="1",
                       WINEDEBUG="-all,err+all", DYLD_PRINT_LIBRARIES="1",
                       WINEDLLPATH=str(lab / "stage/dxmt"),
                       WINEDLLOVERRIDES="mscoree,mshtml=;d3d11,dxgi,d3d10core=b")
    if (lab / "stage/host/lib").is_dir():
        environment["DYLD_FALLBACK_LIBRARY_PATH"] = str(lab / "stage/host/lib") + ":/usr/lib"
    status = 1
    errors = []
    cleanup = {"stopped": False}
    def interrupted(signum, frame):
        raise SystemExit(128 + signum)
    with signal_handlers(interrupted):
        try:
            with log_path.open("w") as log:
                status = run_bounded([str(paths["host"]), str(paths["fixture"])], env=environment, cwd=lab,
                                     stdout=log, stderr=subprocess.STDOUT, timeout=args.timeout).returncode
        except subprocess.TimeoutExpired:
            status = 124
        except KeyboardInterrupt:
            status = 130
        except SystemExit as error:
            status = int(error.code) if isinstance(error.code, int) else 1
        except OSError as error:
            errors.append(str(error))
        finally:
            with signal_handlers(signal.SIG_IGN):
                cleanup = stop_prefix(paths["server"], prefix, run_bounded)
    unchanged = False
    try:
        unchanged = verify_artifacts(manifest, lab) == artifacts
    except (OSError, ValueError) as error:
        errors.append(str(error))
    log_data = log_path.read_bytes() if log_path.exists() else b""
    output = log_data.decode(errors="replace")
    result = {"run_id": run_id, "scope": "account-free native combined fixture; experimental",
              "exit": status, "manifest": manifest, "artifacts": artifacts, "cleanup": cleanup,
              "log": str(log_path), "log_sha256": hashlib.sha256(log_data).hexdigest(), "errors": errors,
              **evaluate_output(output, artifacts, status, cleanup, unchanged)}
    receipt = out / "result.json"
    receipt.write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps({"receipt": str(receipt), **result}, indent=2))
    return 0 if result["native_pipeline_api_verified"] else status if status > 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())

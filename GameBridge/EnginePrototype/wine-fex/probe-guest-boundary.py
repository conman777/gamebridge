#!/usr/bin/env python3
"""Find the first guest startup failure in the ARM64 standard-layout host.

This bypasses Wine's initial wrapper re-exec using WINELOADERNOEXEC, because the
unmodified loader/wine still has the rejected layout. It is diagnostic only;
child-process routing, FEX, DXMT and a complete Windows runtime remain unproved.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
from process_group import run_bounded


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def main():
    root = Path(__file__).resolve().parents[3]
    lab = root / "work/gamebridge-wine-fex"
    if not lab.resolve().is_relative_to(Path.home() / "Library/Application Support/GameBridge/Development"):
        raise SystemExit("Expected local development storage")
    fixture = lab / "fixture/gamebridge-integration.exe"
    receipt = json.loads((lab / "fixture/build-result.json").read_text())
    if not receipt.get("build_passed") or digest(fixture) != receipt.get("sha256"):
        raise SystemExit("Fixture does not match its passing build receipt")
    layout = json.loads((lab / "host-layout-probe/result.json").read_text())
    variant = next(v for v in layout["variants"] if v["name"] == "16k-standard")
    host = Path(variant["executable"])
    if not variant["native_entry_passed"] or digest(host) != variant["sha256"]:
        raise SystemExit("Native host does not match its entry probe")
    info = run_bounded(["/usr/bin/file", str(host)], timeout=10, capture_output=True, text=True, check=True)
    if "Mach-O 64-bit executable arm64" not in info.stdout:
        raise SystemExit("Host must be thin native ARM64")
    env = {k: v for k, v in os.environ.items() if not k.startswith(("WINE", "DXMT", "DXVK"))}
    env.update(WINEPREFIX=str(lab / "prefixes/guest-boundary"),
               WINELOADERNOEXEC="1", WINEDEBUG="-all,err+all")
    command = [str(host), str(fixture), "--cpu-only"]
    result = {"host_sha256": digest(host), "fixture_sha256": digest(fixture),
              "command": command, "host_format": info.stdout.strip(),
              "wrapper_reexec_skipped": True, "wine_fex_dxmt_verified": False,
              "fixture_runtime_verified": False}
    log_path = lab / "logs/guest-boundary.log"
    with log_path.open("w") as log:
        try:
            run = run_bounded(command, cwd=lab, env=env, stdout=log,
                              stderr=subprocess.STDOUT, timeout=15)
            result["returncode"] = run.returncode
        except subprocess.TimeoutExpired:
            result.update(returncode=1, error="15 second boundary deadline; process group killed")
    result["log"] = str(log_path)
    (lab / "guest-boundary-result.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2), flush=True)
    print(log_path.read_text()[-6000:], flush=True)
    return 0 if result["returncode"] == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())

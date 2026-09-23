#!/usr/bin/env python3
"""Record observed platform gates, including failures, without changing macOS."""
import argparse
import hashlib
import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--mode", choices=("adhoc", "provisioned"), default="adhoc")
    args = parser.parse_args()
    out = ROOT / "work/gamebridge-arm64-investigation/loader" / args.mode
    build = json.loads((out / "build.json").read_text())
    executable = Path(build["executable"])
    app = out / "GameBridge ARM64 Prototype.app"
    if Path(build["app"]).resolve() != app.resolve() or executable.resolve() != (app / "Contents/MacOS/GameBridgeARM64Prototype").resolve():
        raise RuntimeError("Build metadata does not identify this isolated fixture")
    for attr in ("com.apple.FinderInfo", "com.apple.ResourceFork"):
        subprocess.run(["/usr/bin/xattr", "-dr", attr, str(app)], capture_output=True, check=False)
    verify = subprocess.run(["/usr/bin/codesign", "--verify", "--strict", build["app"]], capture_output=True, text=True)
    if verify.returncode:
        raise RuntimeError("Fixture signature failed verification; rebuild before testing: " + verify.stderr)
    records = []
    for flag in ("--baseline", "--4k"):
        result = subprocess.run([str(executable), flag], capture_output=True, text=True, timeout=15)
        events = []
        for line in result.stdout.splitlines():
            try:
                events.append(json.loads(line))
            except json.JSONDecodeError:
                pass
        records.append({"flag": flag, "exit_code": result.returncode, "stdout": result.stdout,
                        "stderr": result.stderr, "events": events})
    sip = subprocess.run(["/usr/bin/csrutil", "status"], capture_output=True, text=True)
    stages = {event.get("stage"): event for event in records[1]["events"]}
    baseline_stages = {event.get("stage"): event for event in records[0]["events"]}
    baseline = baseline_stages.get("identity", {})
    identity = stages.get("identity", {})
    tso = stages.get("thread_tso", {})
    checks = {
        "baseline_exit_success": records[0]["exit_code"] == 0,
        "baseline_native_identity": baseline.get("arch") == "arm64" and baseline.get("translated") == 0 and baseline.get("query_errno") == 0 and baseline.get("page_size") == 16384,
        "required_process_exit_success": records[1]["exit_code"] == 0,
        "required_child_exit_success": stages.get("child_exit", {}).get("exit_code") == 0 and stages.get("child_exit", {}).get("signal") == 0,
        "native_arm64": identity.get("arch") == "arm64" and identity.get("translated") == 0 and identity.get("query_errno") == 0,
        "page_size_4096": identity.get("page_size") == 4096,
        "low_address_read_write": stages.get("low_address_mapping", {}).get("pass") is True,
        "tso_enable_restore": tso.get("enable_result") == 0 and tso.get("restore_result") == 0,
        "x18_enter_exit": stages.get("x18_mode_switch", {}).get("pass") is True,
        "sip_enabled": sip.returncode == 0 and sip.stdout.strip() == "System Integrity Protection status: enabled.",
        "provisioned_build": build.get("profile_embedded") is True,
    }
    report = {"checks": checks, "platform_gate_passed": all(checks.values()),
              "tests": records, "sip": sip.stdout.strip(), "os": subprocess.check_output(["/usr/bin/sw_vers"], text=True),
              "executable_sha256": hashlib.sha256(executable.read_bytes()).hexdigest(),
              "wine_or_fex_integrated": False, "intel_program_tested": False}
    (out / "platform-tests.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps({"checks": checks, "platform_gate_passed": report["platform_gate_passed"],
                      "report": str(out / "platform-tests.json")}, indent=2))
    return 0 if report["platform_gate_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())

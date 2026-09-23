#!/usr/bin/env python3
"""Build an isolated native platform fixture; never installs or launches Wine."""
import argparse
import datetime
import json
import plistlib
import subprocess
from pathlib import Path

BUNDLE_ID = "local.gamebridge.arm64prototype"
CAPABILITIES = (
    "com.apple.developer.cross-architecture-support",
    "com.apple.developer.cross-architecture-support-unmanaged",
)
SDK = Path("/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk")
CLANG = Path("/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang")
SOURCE = Path(__file__).resolve().parent
ROOT = SOURCE.parents[2]


def run(args):
    result = subprocess.run([str(a) for a in args], capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    return result.stdout + result.stderr


def profile_entitlements(profile):
    raw = subprocess.check_output(["/usr/bin/security", "cms", "-D", "-i", str(profile)], stderr=subprocess.DEVNULL)
    parsed = plistlib.loads(raw)
    expiry = parsed.get("ExpirationDate")
    if not expiry or expiry.replace(tzinfo=datetime.timezone.utc) <= datetime.datetime.now(datetime.timezone.utc):
        raise ValueError("Provisioning profile is missing an expiry or has expired")
    ent = parsed.get("Entitlements", {})
    capability = next((key for key in CAPABILITIES if ent.get(key) is True), None)
    if not capability:
        raise ValueError("Profile does not grant either cross-architecture capability")
    app_key = next((key for key in ("com.apple.application-identifier", "application-identifier") if key in ent), None)
    app_id = ent.get(app_key, "")
    prefixes = parsed.get("ApplicationIdentifierPrefix", [])
    if not any(app_id == prefix + "." + BUNDLE_ID for prefix in prefixes):
        raise ValueError("Profile must explicitly match " + BUNDLE_ID)
    result = {capability: True, app_key: app_id}
    if "com.apple.developer.team-identifier" in ent:
        result["com.apple.developer.team-identifier"] = ent["com.apple.developer.team-identifier"]
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--profile", type=Path)
    parser.add_argument("--identity", help="SHA-1 of the matching Apple development signing identity")
    args = parser.parse_args()
    if bool(args.profile) != bool(args.identity):
        parser.error("Supply both --profile and --identity, or neither for the ad-hoc baseline")
    entitlements = profile_entitlements(args.profile) if args.profile else None
    mode = "provisioned" if entitlements else "adhoc"
    out = ROOT / "work/gamebridge-arm64-investigation/loader" / mode
    app = out / "GameBridge ARM64 Prototype.app"
    contents = app / "Contents"
    executable = contents / "MacOS/GameBridgeARM64Prototype"
    executable.parent.mkdir(parents=True, exist_ok=True)
    info = {"CFBundleIdentifier": BUNDLE_ID, "CFBundleExecutable": executable.name,
            "CFBundleName": "GameBridge ARM64 Prototype", "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1", "LSMinimumSystemVersion": "26.6", "LSBackgroundOnly": True}
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    flags = [CLANG, "-arch", "arm64", "-isysroot", SDK, "-mmacosx-version-min=26.6", "-Wall", "-Wextra", "-Werror"]
    compile_logs = []
    compile_logs.append(run([*flags, SOURCE / "platform-probe.c", SOURCE / "spawn-probe.c",
                            "-Wl,-x86_64_layout_emulation", "-o", executable]))
    request = {CAPABILITIES[0]: True}
    (out / "requested-entitlements.plist").write_bytes(plistlib.dumps(request))
    signing = ["/usr/bin/codesign", "--force", "--sign", args.identity or "-", "--timestamp=none"]
    if entitlements:
        (contents / "embedded.provisionprofile").write_bytes(args.profile.read_bytes())
        entitlement_path = out / "granted-entitlements.plist"
        entitlement_path.write_bytes(plistlib.dumps(entitlements))
        signing += ["--entitlements", entitlement_path]
    # File Provider may attach Finder metadata to this generated bundle.
    # Remove only signature-invalid metadata from this fixture's own files.
    for attr in ("com.apple.FinderInfo", "com.apple.ResourceFork"):
        subprocess.run(["/usr/bin/xattr", "-dr", attr, str(app)], capture_output=True, check=False)
    run([*signing, app])
    run(["/usr/bin/codesign", "--verify", "--strict", app])
    load_commands = run(["/usr/bin/otool", "-l", executable])
    evidence = {"bundle_id": BUNDLE_ID, "mode": mode, "app": str(app), "executable": str(executable),
                "profile_embedded": bool(entitlements), "compile_logs": compile_logs,
                "architecture": run(["/usr/bin/file", executable]), "load_commands": load_commands,
                "platform_gate_passed": False, "wine_or_fex_integrated": False}
    (out / "build.json").write_text(json.dumps(evidence, indent=2) + "\n")
    print(json.dumps({key: evidence[key] for key in ("bundle_id", "mode", "app", "executable", "profile_embedded")}, indent=2))


if __name__ == "__main__":
    main()

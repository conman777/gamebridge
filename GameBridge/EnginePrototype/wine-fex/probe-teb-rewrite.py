"""Bounded native ARM64 instruction-rewrite proof; no Wine or game launch."""
import hashlib
import json
from pathlib import Path
import subprocess
import time
from process_group import run_bounded

here = Path(__file__).resolve().parent
lab = (here.parents[2] / "work/gamebridge-memory-probe/teb-rewrite").resolve()
lab.mkdir(parents=True, exist_ok=True)
clang = Path("/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang")
sdk = "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
binary = lab / "probe-teb-rewrite"
def sha(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()

inputs = [here / "probe-teb-rewrite.c", here / "probe-teb-rewrite.S", Path(__file__), here / "process_group.py"]
report = {"scope": "two synthetic ARM64 instruction rewrites only",
          "wine": False, "fex": False, "steam": False, "cs2": False,
          "restricted_entitlements": False,
          "sources": {p.name: sha(p) for p in inputs}, "compiler_sha256": sha(clang)}
def save():
    (lab / "result.json").write_text(json.dumps(report, indent=2) + "\n")

report["build_command"] = [str(clang), "-arch", "arm64", "-isysroot", sdk,
    "-O2", "-Wall", "-Wextra", "-Werror", str(inputs[0]), str(inputs[1]), "-o", str(binary)]
for stage, command, timeout in [("build", report["build_command"], 40),
                                ("run", [str(binary)], 20)]:
    started = time.monotonic()
    with (lab / (stage + ".log")).open("w") as log:
        try:
            result = run_bounded(command, stdout=log, stderr=subprocess.STDOUT, timeout=timeout)
            code = result.returncode
        except subprocess.TimeoutExpired:
            code = "timeout"
    output = (lab / (stage + ".log")).read_text()
    report[stage] = {"exit": code, "seconds": time.monotonic() - started,
                     "log_sha256": sha(lab / (stage + ".log"))}
    print(stage + ": " + str(code), flush=True)
    print(output[-5000:], flush=True)
    if code != 0:
        report["status"] = stage + "_failed"
        save()
        raise SystemExit(1)
    if stage == "build":
        report["binary_sha256"] = sha(binary)
        report["file"] = run_bounded(["/usr/bin/file", str(binary)], timeout=5,
            capture_output=True, text=True, check=True).stdout.strip()
        report["signature"] = run_bounded(["/usr/bin/codesign", "-d", "--entitlements", ":-", str(binary)],
            timeout=5, capture_output=True, text=True).stdout
report["inputs_unchanged"] = report["sources"] == {p.name: sha(p) for p in inputs}
report["status"] = "passed" if report["inputs_unchanged"] and "rewrites: pass" in output else "failed"
save()
print(str(lab / "result.json"), flush=True)
raise SystemExit(0 if report["status"] == "passed" else 1)

"""Run the current WIE CPU through isolated memory prerequisites.

One build worker, offline dependencies, bounded child process groups, no game or
account access. Output is a CPU/memory report, never a Windows/Steam/CS2 pass.
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import time

from process_group import run_bounded

here = Path(__file__).resolve().parent
workspace = here.parents[2]
lab = (workspace / "work/gamebridge-memory-probe").resolve()
pe_lab = (workspace / "work/gamebridge-pe-lab").resolve()
source = pe_lab / "wie"
toolchain = pe_lab / "rust-toolchain/bin"
clang = "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang"
sdk = "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
git = "/Users/conordart/.cache/codex-runtimes/codex-primary-runtime/dependencies/bin/fallback/git"

def digest(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()

def cpu_inputs():
    files = [source / "Cargo.toml", source / "Cargo.lock"]
    # Narrow, bounded source inventory: this CPU crate only, no build/game trees.
    files += sorted((source / "crates/wie-cpu").rglob("*.rs"))
    files += [source / "crates/wie-cpu/Cargo.toml"]
    return {str(p.relative_to(source)): digest(p) for p in files}

lab.mkdir(parents=True, exist_ok=True)
# Keep the failing evidence when a new probe run replaces the current logs.
previous_report = lab / "result.json"
if previous_report.exists():
    archive = lab / "history" / digest(previous_report)[:16]
    if not archive.exists():
        archive.mkdir(parents=True)
        previous = json.loads(previous_report.read_text())
        shutil.copy2(previous_report, archive / "result-original.json")
        for case in previous.get("cases", []):
            old_log = Path(case["log"])
            if old_log.is_file() and old_log.parent == lab:
                shutil.copy2(old_log, archive / old_log.name)
                case["log"] = str(archive / old_log.name)
        for old in (lab / "src/main.rs", lab / "Cargo.toml", lab / "Cargo.lock", lab / "build.log", lab / "wie-cpu-input.patch"):
            if old.is_file():
                shutil.copy2(old, archive / old.name)
        (archive / "result.json").write_text(json.dumps(previous, indent=2) + "\n")
(lab / "src").mkdir(exist_ok=True)
shutil.copy2(here / "memory-probe.rs", lab / "src/main.rs")
manifest = '''[package]
name = "gamebridge-memory-probe"
version = "0.1.0"
edition = "2024"

[dependencies]
wie-cpu = { path = WIE_CPU_PATH }
libc = "0.2"

[profile.release]
lto = true
codegen-units = 1
panic = "abort"
strip = true
'''.replace("WIE_CPU_PATH", json.dumps(str(source / "crates/wie-cpu")))
(lab / "Cargo.toml").write_text(manifest)
# Preserve reviewed dependency versions; cargo may prune unused workspace entries.
if not (lab / "Cargo.lock").exists():
    shutil.copy2(source / "Cargo.lock", lab / "Cargo.lock")
env = {k: v for k, v in os.environ.items() if not k.startswith("WIE_")}
env.update({
    "PATH": str(toolchain) + os.pathsep + env.get("PATH", ""),
    "CARGO_HOME": str(pe_lab / "cargo-home"),
    "CARGO_TARGET_DIR": str(pe_lab / "target"),
    "CARGO_BUILD_JOBS": "1", "RAYON_NUM_THREADS": "1",
    "SDKROOT": sdk, "CC": clang, "CFLAGS": "-isysroot " + sdk,
    "RUSTFLAGS": "-C linker=" + clang + " -C link-arg=-isysroot -C link-arg=" + sdk
                 + " -C link-arg=-Wl,-rpath,@executable_path",
    "WIE_JIT_BG": "0", "WIE_JIT_HOTNESS": "0", "WIE_JIT_LOOP_HOTNESS": "0",
    "WIE_JIT_VERIFY": "1", "WIE_JIT_MEM": "sticky", "WIE_JIT_MEM_TRACE": "1",
})
report = {
    "scope": "existing WIE CPU/memory prerequisites only",
    "wine": False, "fex": False, "windows_runtime": False,
    "steam": False, "cs2": False, "graphics": False,
    "probe_sha256": digest(here / "memory-probe.rs"),
    "runner_sha256": digest(__file__),
    "process_helper_sha256": digest(here / "process_group.py"),
    "cpu_inputs": cpu_inputs(), "compiler_sha256": digest(toolchain / "rustc"),
    "wine_source_modified": False, "wie_source_modified_by_probe": False,
    "cases": [], "status": "building",
}
report["wie_head"] = run_bounded([git, "rev-parse", "HEAD"], cwd=source,
    capture_output=True, text=True, timeout=10, check=True).stdout.strip()
initial_diff = run_bounded(
    [git, "diff", "HEAD", "--", "crates/wie-cpu", "Cargo.toml", "Cargo.lock"],
    cwd=source, capture_output=True, timeout=10, check=True).stdout
report["wie_existing_diff_sha256"] = hashlib.sha256(initial_diff).hexdigest()
(lab / "wie-cpu-input.patch").write_bytes(initial_diff)
report["benchmark_claim"] = "Raw diagnostic timings; not equivalent native workloads, not CS2/FEX performance estimates."

def save():
    (lab / "result.json").write_text(json.dumps(report, indent=2) + "\n")

save()
command = [str(toolchain / "cargo"), "build", "--offline", "--release", "-j", "1",
    "--manifest-path", str(lab / "Cargo.toml")]
report["build_command"] = command
started = time.monotonic()
print("Building isolated CPU probe, offline, one compiler worker.", flush=True)
with (lab / "build.log").open("w") as log:
    try:
        built = run_bounded(command, cwd=lab, env=env, stdout=log,
            stderr=subprocess.STDOUT, timeout=240)
        report["build_exit"] = built.returncode
    except subprocess.TimeoutExpired:
        report["status"] = "build_timeout"
        save()
        raise SystemExit("Build timed out; compiler process group stopped.")
report["build_seconds"] = time.monotonic() - started
if built.returncode:
    report["status"] = "build_failed"
    save()
    print((lab / "build.log").read_text()[-5000:])
    raise SystemExit(built.returncode)
binary = pe_lab / "target/release/gamebridge-memory-probe"
report["binary_sha256"] = digest(binary)
report["binary_type"] = run_bounded(["/usr/bin/file", str(binary)],
    timeout=5, capture_output=True, text=True, check=True).stdout.strip()
if "arm64" not in report["binary_type"] or "x86_64" in report["binary_type"]:
    raise SystemExit("Probe must be thin ARM64.")
report["signature"] = run_bounded(["/usr/bin/codesign", "-d", "--entitlements", ":-", str(binary)],
    timeout=5, capture_output=True, text=True).stdout
cases = ["low_address", "protection_change", "scalar_cross_page", "vector_cross_page",
         "scalar_cross_page_store", "vector_cross_page_store",
         "native_buffer_roundtrip", "atomic_threads", "atomic_widths_and_faults", "benchmark"]
for mode in ("sticky", "slow", "pin"):
    for case in cases:
        run_env = dict(env, WIE_JIT_MEM=mode)
        path = lab / f"{mode}-{case}.log"
        with path.open("w") as log:
            try:
                result = run_bounded([str(binary), case], env=run_env, cwd=lab,
                    stdout=log, stderr=subprocess.STDOUT, timeout=20)
                code = result.returncode
            except subprocess.TimeoutExpired:
                code = "timeout"
        output = path.read_text()
        okay = code == 0 and f"CASE {case} PASS" in output
        report["cases"].append({"case": case, "mode": mode, "exit": code,
            "pass": okay, "log": str(path), "log_sha256": digest(path)})
        print(f"{mode}/{case}: {'PASS' if okay else 'FAIL'} (exit {code})", flush=True)
        if not okay:
            print(output[-1500:], flush=True)
        save()
report["inputs_unchanged"] = report["cpu_inputs"] == cpu_inputs()
report["wie_final_diff_sha256"] = hashlib.sha256(run_bounded(
    [git, "diff", "HEAD", "--", "crates/wie-cpu", "Cargo.toml", "Cargo.lock"],
    cwd=source, capture_output=True, timeout=10, check=True).stdout).hexdigest()
report["inputs_unchanged"] &= report["wie_existing_diff_sha256"] == report["wie_final_diff_sha256"]
report["status"] = "passed" if report["inputs_unchanged"] and all(c["pass"] for c in report["cases"]) else "failed"
report["cargo_lock_sha256"] = digest(lab / "Cargo.lock")
save()
print("Report: " + str(lab / "result.json"), flush=True)
raise SystemExit(0 if report["status"] == "passed" else 1)

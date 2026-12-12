#!/usr/bin/env python3
"""Serial, account-free Windows fixtures. The default is a write-free plan."""
import argparse
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time

SOURCE = Path(__file__).resolve().parents[1] / "EnginePrototype" / "wine-fex"
PROBE = "compatibility-probe.c"
# name -> target, source, graphics preference, compiler arguments, required log marker
CASES = {
    "platform": ("x86_64", PROBE, "automatic", ["-DGB_PLATFORM", "-lwinmm"], "PASS platform"),
    "wow64": ("i686", PROBE, "automatic", ["-DGB_PLATFORM", "-lwinmm"], "PASS platform"),
    "vectors": ("x86_64", PROBE, "automatic", ["-DGB_VECTORS", "-mno-avx"], "PASS vectors"),
    "ddraw": ("x86_64", "ddraw-window.c", "ddraw", ["-lddraw", "-ldxguid", "-luser32"],
              "PASS present ddraw bits=64 frames=4 pixels=24576"),
    "ddraw-x86": ("i686", "ddraw-window.c", "ddraw", ["-lddraw", "-ldxguid", "-luser32"],
                  "PASS present ddraw bits=32 frames=4 pixels=24576"),
    "modules": ("x86_64", PROBE, "dx12", ["-DGB_METAL_MODULES"], "PASS metal modules 64"),
    "modules-x86": ("i686", PROBE, "dx11", ["-DGB_METAL_MODULES"], "PASS metal modules 32"),
    "readback11": ("x86_64", "metal-readback.c", "dx11", ["-DGB_READBACK_11", "-ld3d11"], "PASS readback dx11 bits=64 pixels=153"),
    "readback11-x86": ("i686", "metal-readback.c", "dx11", ["-DGB_READBACK_11", "-ld3d11"], "PASS readback dx11 bits=32 pixels=153"),
    "readback12": ("x86_64", "metal-readback.c", "dx12", ["-DGB_READBACK_12", "-ld3d12", "-ldxguid"], "PASS readback dx12 bits=64 pixels=153"),
    "present12": ("x86_64", "d3d12-window.c", "dx12",
                  ["-ld3d12", "-ldxgi", "-ld3dcompiler", "-ldxguid", "-luser32"], "PASS present dx12 bits=64 frames=4 pixels=61440"),
    "present11": ("x86_64", "d3d11-stress.c", "dx11",
                  ["-DGB_PRESENT_CHECK", "-ld3d11", "-ld3dcompiler", "-ldxguid", "-luser32"], "PASS present dx11 bits=64 frames=4"),
    "present11-x86": ("i686", "d3d11-stress.c", "dx11",
                      ["-DGB_PRESENT_CHECK", "-ld3d11", "-ld3dcompiler", "-ldxguid", "-luser32"], "PASS present dx11 bits=32 frames=4"),
    "dx8": ("i686", PROBE, "automatic", ["-DGB_DX8", "-ld3d8", "-luser32"], "PASS dx8 readback bits=32 pixels=4096"),
    "dx9": ("i686", PROBE, "automatic", ["-DGB_DX9", "-ld3d9", "-luser32"], "PASS dx9 readback bits=32 pixels=4096"),
    "dx9-x64": ("x86_64", PROBE, "automatic", ["-DGB_DX9", "-ld3d9", "-luser32"], "PASS dx9 readback bits=64 pixels=4096"),
    "present8-x86": ("i686", "legacy-window.c", "dx8", ["-DGB_DX8", "-ld3d8", "-luser32"],
                     "PASS present dx8 bits=32 frames=4 pixels=24576"),
    "present9-x86": ("i686", "legacy-window.c", "dx9", ["-ld3d9", "-luser32"],
                     "PASS present dx9 bits=32 frames=4 pixels=24576"),
    "present9": ("x86_64", "legacy-window.c", "dx9", ["-ld3d9", "-luser32"],
                 "PASS present dx9 bits=64 frames=4 pixels=24576"),
    "dx10-x86": ("i686", PROBE, "dx10", ["-DGB_DX10", "-ld3d10"], "PASS dx10 device"),
    "dx11-x86": ("i686", "d3d11-stress.c", "dx11",
                 ["-ld3d11", "-ld3dcompiler", "-ldxguid", "-luser32"], "STRESS frames="),
    "dx10": ("x86_64", PROBE, "dx10", ["-DGB_DX10", "-ld3d10"], "PASS dx10 device"),
    "dx11": ("x86_64", "d3d11-stress.c", "dx11",
             ["-ld3d11", "-ld3dcompiler", "-ldxguid", "-luser32"], "STRESS frames="),
    "dx12": ("x86_64", "d3d12-metalfx-scene.c", "dx12",
             ["-DGB_BASELINE", "-ld3d12", "-ldxgi", "-ld3dcompiler", "-ldxguid", "-luser32"], "xess=OFF"),
    "metalfx": ("x86_64", "d3d12-metalfx-scene.c", "dx12",
                ["-ld3d12", "-ldxgi", "-ld3dcompiler", "-ldxguid", "-luser32"], "xess=ON (MetalFX4)"),
    "wine-vulkan": ("x86_64", PROBE, "automatic", ["-DGB_VULKAN"], "PASS vulkan bits=64 devices="),
    "wine-vulkan-x86": ("i686", PROBE, "automatic", ["-DGB_VULKAN"], "PASS vulkan bits=32 devices="),
    "vulkan": ("x86_64", PROBE, "vulkan", ["-DGB_VULKAN"], "PASS vulkan bits=64 devices="),
}


def invocation(args, directory, env, timeout):
    with subprocess.Popen(args, cwd=directory, env=env, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True) as child:
        try:
            out, err = child.communicate(timeout=timeout)
        except (subprocess.TimeoutExpired, KeyboardInterrupt):
            # Only the new compiler/diagnostic process group and its private Wine prefix.
            try:
                os.killpg(child.pid, signal.SIGTERM)
                child.wait(timeout=3)
            except ProcessLookupError:
                pass
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(child.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            raise
        if child.returncode:
            raise RuntimeError(err[-1600:].decode("utf-8", "replace") or f"exit {child.returncode}")
        return out


def read_metrics(name, text):
    marker = CASES[name][-1]
    if marker not in text:
        raise ValueError("Missing completion marker " + marker)
    lines = text.splitlines()
    if name.startswith("readback"):
        pattern = re.compile(re.escape(marker) + r" feature=0x(b000|b100|c000|c100|c200)")
        for line in lines:
            found = pattern.fullmatch(line)
            if found:
                return dict(pixels=153, featureLevel="0x" + found[1])
        raise ValueError("Incomplete render target readback")
    if name in ("wine-vulkan", "wine-vulkan-x86", "vulkan"):
        for line in lines:
            match = re.fullmatch(re.escape(marker) + r"([1-9][0-9]{0,9})", line)
            if match and int(match[1]) <= 0xffffffff:
                return dict(devices=int(match[1]))
        raise ValueError("No Vulkan device was enumerated")
    if marker.startswith("PASS ") and marker not in lines:
        raise ValueError("Incomplete Windows test result")
    if name == "vectors":
        records = [line for line in lines if line.startswith("VECTORS ")]
        if len(records) != 1:
            raise ValueError("Missing or conflicting vector test result")
        match = re.fullmatch(r"VECTORS bits=64 avx=([01]) avx2=([01]) win_avx2=([01])", records[0])
        if not match or match[2] > match[1] or match[3] > match[2]:
            raise ValueError("Inconsistent CPU feature result")
        return dict(avx=match[1] == '1', avx2=match[2] == '1', windowsAVX2=match[3] == '1')
    if marker.startswith("PASS present "):
        if " pixels=" in marker:
            return dict(frames=4, pixels=int(marker.rsplit("=", 1)[1]))
        return dict(frames=4)
    if name in ("platform", "wow64"):
        match = re.search(r"PLATFORM bits=(\d+) page=(\d+) atomic_ms=([\d.]+) audio_query=(\d+) controller_query=(\d+)", text)
        if not match or int(match[1]) != (32 if name == "wow64" else 64):
            raise ValueError("Missing platform measurements or incorrect guest architecture")
        return dict(bits=int(match[1]), pageBytes=int(match[2]), atomicMs=float(match[3]),
                    audioQuery=int(match[4]), controllerQuery=int(match[5]))
    if name in ("dx11", "dx11-x86"):
        match = re.search(r"STRESS frames=(\d+) fps=([\d.]+) p1_fps=[\d.]+ p95_ms=([\d.]+) p99_ms=([\d.]+)", text)
    elif name in ("dx12", "metalfx"):
        match = re.search(r"\[d3d12-scene\] (\d+) frames: ([\d.]+) FPS .*?p95 ([\d.]+) ms \| p99 ([\d.]+) ms", text)
    else:
        return {}
    if not match or int(match[1]) < 60 or float(match[2]) <= 0:
        raise ValueError("Incomplete presentation sample")
    return dict(frames=int(match[1]), fps=float(match[2]), p95Ms=float(match[3]), p99Ms=float(match[4]))


def run_case(name, opts, work, env, result):
    arch, source, renderer, flags, _ = CASES[name]
    program = work / (name + ".exe")
    compiler = opts.toolchain / (arch + "-w64-mingw32-clang")
    result["phase"] = "compile"
    # PE symbol tables can contain the full compiler and runner paths. Keep
    # diagnostic release files free of build-host paths just like the Mac app.
    options = ["-O2", "-g0", "-s", "-Wl,--no-insert-timestamp",
               f"-ffile-prefix-map={SOURCE}=gamebridge", f"-ffile-prefix-map={work}=.",
               f"-ffile-prefix-map={opts.toolchain.parent}=llvm-mingw"]
    invocation([compiler, *options, SOURCE / source, *flags, "-o", program.name], work, env, 120)
    if opts.build_only:
        result["status"] = "built"
        return
    common = [program, work / "data", "--provider-root", opts.provider, "--renderer", renderer]
    if opts.share_prefix:
        common += ["--share-with", work / "lab-environment.exe"]
    result["phase"] = "inspect"
    preview = json.loads(invocation([opts.check, "inspect-exe", *common], work, env, 60))["compatibilityPlan"]
    result["backend"] = preview["backend"] or "Wine default"
    result["warnings"] = preview["warnings"]
    if preview["blockers"]:
        raise ValueError(" ".join(preview["blockers"]))
    if preview["executable"]["architecture"] != ("x86" if arch == "i686" else "x64"):
        raise ValueError("The compiled guest architecture differs from the fixture target")
    if name in ("modules", "modules-x86") and not preview["backend"].startswith("mullion-"):
        raise ValueError("This module probe requires a direct Metal engine")
    if name.endswith("-x86") and renderer != "automatic" and not preview["backend"].endswith("-x86"):
        raise ValueError("The selected provider does not declare the 32-bit graphics backend")
    result["samples"] = []
    for index in range(opts.passes):
        result["phase"] = "execute"
        cmd = [opts.check, "run-exe", *common, "--execute"]
        if opts.allow_experimental:
            cmd.append("--allow-experimental")
        begin = time.monotonic()
        record = json.loads(invocation(cmd, work, env, 300))
        log = Path(record["log"])
        if not record.get("exited") or log.is_symlink() or log.resolve().parent != (work / "data" / "logs").resolve():
            raise ValueError("Invalid fixture receipt")
        with log.open("rb") as handle:
            handle.seek(max(0, log.stat().st_size - 262144))
            text = handle.read(262144).decode("utf-8", "replace")
        metrics = read_metrics(name, text)
        result["samples"].append(dict(run=index + 1, seconds=round(time.monotonic() - begin, 3),
                                      log=log.name, **metrics))
    result.update(status="passed", phase="complete")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--build-only", action="store_true")
    mode.add_argument("--execute", action="store_true")
    parser.add_argument("--toolchain", type=Path, help="LLVM-MinGW bin directory")
    parser.add_argument("--trace-loader", action="store_true", help="Log Wine module and virtual memory errors in the isolated fixture logs")
    parser.add_argument("--share-prefix", action="store_true",
                        help="Reuse one private Windows environment across the selected synthetic cases")
    parser.add_argument("--check", type=Path, help="Built gamebridge-check executable")
    parser.add_argument("--provider", type=Path, help="Verified provider directory")
    parser.add_argument("--output", type=Path, help="New, private directory for fixtures, prefixes and results")
    parser.add_argument("--allow-experimental", action="store_true")
    parser.add_argument("--case", action="append", choices=CASES)
    parser.add_argument("--passes", type=int, choices=(1, 2), default=1)
    opts = parser.parse_args()
    names = list(dict.fromkeys(opts.case or CASES))
    if not (opts.execute or opts.build_only):
        print(json.dumps({"passive": True, "cases": names, "passes": opts.passes,
                          "parallelism": 1, "startsSteam": False}, indent=2))
        return 0
    if opts.execute and os.getenv("GAMEBRIDGE_SAFE_MODE", "").lower() in ("yes", "true", "1"):
        parser.error("Safe mode blocks the Windows fixtures")
    required = ["toolchain"] + (["provider", "check"] if opts.execute else [])
    for key in required:
        path = getattr(opts, key)
        if not path or not path.exists():
            parser.error(f"Supply an existing --{key}")
        setattr(opts, key, path.resolve())
    if not opts.output or os.path.lexists(opts.output):
        parser.error("--output must be a new directory")
    work = opts.output.absolute()
    work.mkdir(mode=0o700, parents=True)
    env = {k: v for k, v in os.environ.items() if k in
           ("HOME", "PATH", "TMPDIR", "LANG", "LC_ALL", "GAMEBRIDGE_SAFE_MODE")}
    env["GAMEBRIDGE_METALFX_FRAME_GEN"] = "0"
    if opts.trace_loader:
        env["GAMEBRIDGE_WINEDEBUG"] = "-all,err+virtual,err+module,warn+d3d,err+winediag,err+vulkan"
    report = {"version": 1, "gameplayVerified": False, "executionRequested": opts.execute,
              "cases": {}, "complete": False}
    if opts.execute:
        manifest = json.loads((opts.provider / "provider.json").read_bytes())
        report["provider"] = {k: manifest[k] for k in ("id", "version", "architecture")}
    def save():
        temporary = work / "report.tmp"
        temporary.write_text(json.dumps(report, indent=2) + "\n")
        temporary.replace(work / "report.json")
    save()
    for name in names:
        row = report["cases"][name] = {"status": "pending"}
        print(f"GameBridge lab · {name}", flush=True)
        try:
            run_case(name, opts, work, env, row)
            print(name, row["status"], flush=True)
        except (OSError, RuntimeError, ValueError, KeyError, subprocess.TimeoutExpired) as error:
            row.update(status="failed", reason=str(error)[:1800])
            print(name, row["reason"], file=sys.stderr, flush=True)
        except KeyboardInterrupt:
            row["status"] = "interrupted"
            save()
            return 130
        save()
    report["complete"] = True
    save()
    print(work / "report.json")
    return int(any(item["status"] == "failed" for item in report["cases"].values()))


if __name__ == "__main__":
    sys.exit(main())

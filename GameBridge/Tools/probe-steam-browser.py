#!/usr/bin/env python3
"""One-session browser diagnostic. Restore Valve's original helper in finally.

Run only with our Steam instance fully stopped. No persistent Steam config or
runtime changes are made. The two added CEF flags reduce browser isolation and
are experimental; they are not enabled by GameBridge's normal launch path.
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time
import argparse

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--trace-graphics', action='store_true', help='Record filtered MoltenVK call timings for a short diagnostic session')
parser.add_argument('--metal-lab', action='store_true', help='Use the separately tested experimental Wine/Metal runtime')
parser.add_argument('--wine', type=Path, help='With --metal-lab: use this wine (bin/wine of another copy of the lab runtime)')
parser.add_argument('--env', action='append', default=[], metavar='NAME=VALUE',
                    help='Extra environment for Steam and the games it starts (GAMEBRIDGE_*, DXMT_*, MTL_*, ROSETTA_* or WINEDLLOVERRIDES)')
args = parser.parse_args()
extra_env = dict(item.split('=', 1) for item in args.env if '=' in item)
if len(extra_env) != len(args.env) or not all(k.startswith(('GAMEBRIDGE_', 'DXMT_', 'MTL_', 'ROSETTA_')) or k == 'WINEDLLOVERRIDES' for k in extra_env):
    parser.error('--env takes NAME=VALUE with a GAMEBRIDGE_, DXMT_, MTL_ or ROSETTA_ name, or WINEDLLOVERRIDES')
if args.trace_graphics and args.metal_lab:
    parser.error('The Vulkan trace is not applicable to the Metal backend')

base = Path(__file__).resolve().parents[2]
data = base / "work/gamebridge-data"
wine = data / "runtimes/wine-staging-11.17/Wine Staging.app/Contents/Resources/wine/bin/wine"
prefix = data / "prefixes/steam"
steam = prefix / "drive_c/Program Files (x86)/Steam"
cef = steam / "bin/cef/cef.win64"
helper = cef / "steamwebhelper.exe"
original = cef / "steamwebhelper_gamebridge_original.exe"
wrapper = base / "work/gamebridge-browser-probe/steamwebhelper.exe"
experiment = data / "experiments/browser-single-process"
if args.metal_lab:
    lab = base / 'work/gamebridge-metal-lab'
    checkpoint = lab / 'logs/dxmt-with-prefix-module.json'
    if not checkpoint.is_file() or not json.loads(checkpoint.read_text()).get('probe_pass'):
        sys.exit('The isolated Metal rendering/resize test must pass first.')
    wine = args.wine or lab / 'runtime/Wine Metal Lab.app/Contents/Resources/wine/bin/wine'
    experiment = lab / 'steam-single-process'
    support = prefix / 'drive_c/windows/system32/winemetal.dll'
    expected = wine.parent.parent / 'lib/wine/x86_64-windows/winemetal.dll'
    if not support.is_file() or support.read_bytes() != expected.read_bytes():
        sys.exit('Install the matching WineMetal support DLL into the owned prefix before this trial.')
experiment.mkdir(parents=True, exist_ok=True)
env = {k: v for k, v in os.environ.items()
       if k in ("HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL")}
env.update(WINEPREFIX=str(prefix), WINEDEBUG="-all,err+all",
           MVK_CONFIG_LOG_LEVEL="1",
           PATH=f"{wine.parent}:/usr/bin:/bin:/usr/sbin:/sbin")
if args.trace_graphics:
    env['MVK_CONFIG_TRACE_VULKAN_CALLS'] = '6'
if args.metal_lab:
    env.update(DXMT_LOG_LEVEL='info', DXMT_LOG_PATH=str(experiment),
               DXMT_SHADER_CACHE_PATH=str(lab / 'cs2-shader-cache'))

env.update(extra_env)

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

tasks = subprocess.run([str(wine), "tasklist.exe", "/FO", "CSV", "/NH"],
                       env=env, capture_output=True, text=True, timeout=20)
if tasks.returncode or '"steam.exe"' in tasks.stdout.lower() or '"steamwebhelper' in tasks.stdout.lower():
    sys.exit("Steam must be fully stopped in the owned prefix before this probe.")
if original.exists() and digest(original) != digest(helper):
    sys.exit("The previous original-helper copy differs from Valve's current helper; review before replacement.")

original_hash = digest(helper)
shutil.copy2(helper, experiment / "steamwebhelper-original.exe")
shutil.copy2(helper, original)
report = {"original_sha256": original_hash, "wrapper_sha256": digest(wrapper),
          "steam_flags": ["-noverifyfiles", "-cef-disable-gpu", "-cef-disable-gpu-compositing"],
          "browser_flags": ["--disable-gpu", "--single-process"],
          "visual_result": "unverified"}
recovery = {"official_helper": str(helper),
            "backup": str(experiment / "steamwebhelper-original.exe"),
            "original_sha256": original_hash, "phase": "prepared"}
(experiment / "recovery.json").write_text(json.dumps(recovery, indent=2) + "\n")

def interrupted(signum, _frame):
    raise SystemExit(128 + signum)

signal.signal(signal.SIGTERM, interrupted)
signal.signal(signal.SIGHUP, interrupted)
probe_log = cef / "gamebridge-browser-probe.log"
log_offset = probe_log.stat().st_size if probe_log.exists() else 0
try:
    staged = cef / "steamwebhelper-gamebridge-staged.exe"
    shutil.copy2(wrapper, staged)
    os.replace(staged, helper)
    if args.trace_graphics:
        trace = base / 'work/gamebridge-cs2-diagnostics' / f'mvk-trace-{time.time_ns()}.log'
        collector = subprocess.Popen([sys.executable, str(base / 'GameBridge/Tools/filter-mvk-trace.py'), str(trace)],
                                     stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, start_new_session=True)
        report['graphics_trace'] = str(trace)
        report['graphics_collector_pid'] = collector.pid
        output_handle = collector.stdin
    else:
        output_handle = (experiment / 'wine.log').open('ab')
    with output_handle as output:
        process = subprocess.Popen([str(wine), str(steam / "steam.exe"), *report["steam_flags"]],
                                   env=env, cwd=steam, stdout=output, stderr=subprocess.STDOUT,
                                   start_new_session=True)
    report["launcher_pid"] = process.pid
    deadline = time.monotonic() + 45
    started = False
    while time.monotonic() < deadline:
        if probe_log.exists() and b"Original helper started." in probe_log.read_bytes()[log_offset:]:
            started = True
            break
        if process.poll() is not None:
            break
        time.sleep(0.5)
    report["original_helper_started"] = started
    if started:
        time.sleep(15)
finally:
    # Replace the directory entry; never overwrite an executing image in place.
    current_hash = digest(helper) if helper.exists() else None
    if current_hash == report["wrapper_sha256"]:
        restored = cef / "steamwebhelper-gamebridge-restored.exe"
        shutil.copy2(experiment / "steamwebhelper-original.exe", restored)
        os.replace(restored, helper)
    elif current_hash != original_hash:
        report["unexpected_helper_change_preserved"] = current_hash
    report["official_helper_restored"] = helper.exists() and digest(helper) == original_hash
    recovery["phase"] = "restored" if report["official_helper_restored"] else "restore-failed"
    (experiment / "recovery.json").write_text(json.dumps(recovery, indent=2) + "\n")
    (experiment / "verification.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2), flush=True)
if not report.get("original_helper_started") or not report["official_helper_restored"]:
    sys.exit(1)

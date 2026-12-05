#!/usr/bin/env python3
"""
Live & post-run plain-English performance reader for GameBridge KosmicKrisp traces.

Usage:
  GAMEBRIDGE_PERF_TRACE=1 <launch game>
  python3 GameBridge/Tools/perf-watch.py                  # live tail of /tmp/gamebridge-perf.jsonl
  python3 GameBridge/Tools/perf-watch.py --summary FILE   # one-shot summary of a recorded trace
"""
import argparse
import json
import os
import sys
import time
from collections import deque


def percentile(values, p):
    if not values:
        return 0.0
    s = sorted(values)
    idx = min(len(s) - 1, max(0, int(round((p / 100.0) * (len(s) - 1)))))
    return s[idx]


def classify(avg_frame_ms, avg_gpu_pct, shader_stutter_ms, avg_draws, avg_barriers):
    if shader_stutter_ms >= 15.0:
        return "SHADER STUTTER", "Shaders are compiling mid-frame — stutters will clear once the cache warms up."
    if avg_gpu_pct >= 85.0:
        return "GPU-BOUND", "The Mac GPU is maxed out — lowering render resolution, shadows, or upscaler quality will raise FPS."
    if avg_gpu_pct > 1.0 and avg_gpu_pct < 65.0 and avg_frame_ms > 17.5:
        hint = "Too many draw calls/barriers per frame" if (avg_draws > 2000 or avg_barriers > 200) else "CPU/Wine/FEX submission overhead"
        return "CPU-BOUND", f"The GPU is waiting on the CPU ({hint})."
    if avg_frame_ms <= 17.0:
        return "SMOOTH (60+ FPS)", "Running smoothly at or above 60 FPS."
    return "BALANCED", "Mixed CPU and GPU load."


def format_report(rows, title="GameBridge Live Performance"):
    if not rows:
        return f"{title}\n  Waiting for frames..."
    frame_ms = [r["frame_ms"] for r in rows if r["frame_ms"] > 0]
    gpu_ms = [r["gpu_ms"] for r in rows]
    gpu_pct = [r["gpu_pct"] for r in rows if r["frame_ms"] > 0]
    draws = [r["draws"] for r in rows]
    dispatches = [r["dispatches"] for r in rows]
    passes = [r["passes"] for r in rows]
    barriers = [r["barriers"] for r in rows]
    submits = [r["submits"] for r in rows]
    shaders = sum(r["shaders"] for r in rows)
    shader_ms = sum(r["shader_ms"] for r in rows)
    stutters_33 = sum(1 for x in frame_ms if x > 33.3)
    stutters_50 = sum(1 for x in frame_ms if x > 50.0)

    avg_ms = sum(frame_ms) / len(frame_ms) if frame_ms else 0.0
    fps = 1000.0 / avg_ms if avg_ms > 0.01 else 0.0
    p95 = percentile(frame_ms, 95)
    p99 = percentile(frame_ms, 99)
    avg_gpu = sum(gpu_ms) / len(gpu_ms) if gpu_ms else 0.0
    avg_gpu_pct = sum(gpu_pct) / len(gpu_pct) if gpu_pct else 0.0
    avg_draws = sum(draws) / len(draws)
    avg_disp = sum(dispatches) / len(dispatches)
    avg_passes = sum(passes) / len(passes)
    avg_barriers = sum(barriers) / len(barriers)
    avg_submits = sum(submits) / len(submits)

    last = rows[-1]
    mfx_in = last.get("mfx_in", [0, 0])
    mfx_out = last.get("mfx_out", [0, 0])
    mfx_str = f"{mfx_in[0]}x{mfx_in[1]} -> {mfx_out[0]}x{mfx_out[1]}" if mfx_out[0] > 0 else "off"

    label, advice = classify(avg_ms, avg_gpu_pct, shader_ms, avg_draws, avg_barriers)
    lines = [
        f"=== {title} ({len(rows)} frames) ===",
        f"  FPS:        {fps:5.1f} FPS  (avg {avg_ms:5.1f} ms | p95 {p95:5.1f} ms | p99 {p99:5.1f} ms)",
        f"  Stutters:   {stutters_33} >33ms  |  {stutters_50} >50ms",
        f"  GPU Busy:   {avg_gpu:5.1f} ms  ({avg_gpu_pct:3.0f}% of frame)  |  MetalFX 4: {mfx_str}",
        f"  Work/Frame: {avg_draws:6.0f} draws | {avg_disp:4.0f} compute | {avg_passes:3.0f} passes | {avg_barriers:4.0f} barriers | {avg_submits:3.1f} submits",
        f"  Shaders:    {shaders} compiled ({shader_ms:.1f} ms total in window)",
        f"  Verdict:    {label} -- {advice}",
    ]
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser(description="Watch or summarize a GameBridge perf trace.")
    ap.add_argument("path", nargs="?", default="/tmp/gamebridge-perf.jsonl", help="Path to JSONL trace")
    ap.add_argument("--summary", action="store_true", help="Print a one-shot summary and exit")
    ap.add_argument("--window", type=int, default=120, help="Rolling frame window for live mode")
    args = ap.parse_args()

    if args.summary:
        rows = []
        with open(args.path, "r", encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if line:
                    try:
                        rows.append(json.loads(line))
                    except json.JSONDecodeError:
                        pass
        print(format_report(rows, title=f"GameBridge Trace Summary: {os.path.basename(args.path)}"))
        return

    print(f"Watching {args.path} (Ctrl-C to stop)...")
    while not os.path.exists(args.path):
        time.sleep(0.25)

    window = deque(maxlen=args.window)
    last_draw = 0.0
    with open(args.path, "r", encoding="utf-8") as fh:
        try:
            while True:
                line = fh.readline()
                if line:
                    line = line.strip()
                    if line:
                        try:
                            window.append(json.loads(line))
                        except json.JSONDecodeError:
                            pass
                else:
                    time.sleep(0.05)
                now = time.monotonic()
                if now - last_draw >= 0.5 and window:
                    last_draw = now
                    sys.stdout.write("\033[2J\033[H" + format_report(list(window)) + "\n")
                    sys.stdout.flush()
        except KeyboardInterrupt:
            print()


if __name__ == "__main__":
    main()

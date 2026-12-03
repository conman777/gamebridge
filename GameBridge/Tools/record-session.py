#!/usr/bin/env python3
"""Record one game session on the Rosetta engine and write a performance report.

Starts Steam with frame statistics enabled (restarting it if it was started
without them), launches the game, samples the system while it runs, and when
the game closes writes report.md / report.json under
work/gamebridge-data/sessions/<time>-<appid>/.

What is recorded:
- frames: per-second frame pacing from the Metal bridge (GAMEBRIDGE_FRAME_STATS):
  intervals between the game's presents and, when the window is on screen,
  between frames actually shown.
- processes: CPU and memory of the game, wineserver and Steam's browser.
- network: a native UDP probe (STUN) to Valve's relay network every 0.5 s, as a
  baseline that does not go through Wine.
- the game's own console log (CS2: -condebug), including its network warnings.
- thermal limit and memory level.

Usage: record-session.py [--appid 730] [--fps-max 120] [--max-minutes 240]
       record-session.py --bots de_dust2 --minutes 3 [--resolution 1920x1200]
--bots runs hands-free: a local deathmatch against bots on that map (the player
stays at team selection while the bots play), then the game is closed after --minutes. --resolution
applies only to that run (CS2's video config is restored afterwards).
"""
import argparse
import base64
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import signal
import socket
import statistics
import struct
import subprocess
import sys
import tempfile
import threading
import time

BASE = Path(__file__).resolve().parents[2]
DATA = BASE / "work/gamebridge-data"
LAB = BASE / "work/gamebridge-metal-lab"
WINE = LAB / "runtime/Wine Metal Lab.app/Contents/Resources/wine/bin/wine"
PREFIX = DATA / "prefixes/steam"
STEAM_DIR = PREFIX / "drive_c/Program Files (x86)/Steam"
TELEMETRY = DATA / "telemetry"
FRAMES = TELEMETRY / "frames.log"
STEAM_STATE = TELEMETRY / "steam-session.json"
# Same game settings as the app's launch environment (GameBridgeCore CommandPlan.wine).
GAME_TUNING = {"ROSETTA_ADVERTISE_AVX": "1",
               "WINEDLLOVERRIDES": "gameoverlayrenderer,gameoverlayrenderer64=;nvapi,nvapi64,nvngx="}
GAMES = {"730": {"name": "Counter-Strike 2", "exe": "cs2.exe",
                 "console": STEAM_DIR / "steamapps/common/Counter-Strike Global Offensive/game/csgo/console.log",
                 "args": ["-condebug"]}}


def process_snapshot():
    """Keep start time and command as well as PID, so cleanup rejects a reused PID."""
    result = subprocess.run(["/bin/ps", "-ax", "-o", "pid=,ppid=,lstart=,command="],
                            capture_output=True, text=True, check=True)
    rows = {}
    for line in result.stdout.splitlines():
        fields = line.split(None, 7)
        if len(fields) == 8:
            rows[int(fields[0])] = {"parent": int(fields[1]), "identity": tuple(fields[2:]),
                                    "command": fields[7]}
    return rows


def is_game_process(row, exe):
    return re.search(r"(?<![\w.-])" + re.escape(exe) + r"(?![\w.-])", row["command"], re.I) is not None


@contextmanager
def recording_signals():
    """Turn SIGTERM into an exception so the same finally block handles it and Ctrl-C."""
    previous = signal.getsignal(signal.SIGTERM)
    def terminate(signum, frame):
        raise SystemExit(128 + signum)
    signal.signal(signal.SIGTERM, terminate)
    try:
        yield
    finally:
        signal.signal(signal.SIGTERM, previous)


@contextmanager
def defer_spawn_signals():
    """Keep signals unblocked in the child, but defer parent interruption until it owns the child."""
    pending = []
    def defer(signum, frame):
        pending.append((signum, frame))
    previous = {sig: signal.signal(sig, defer) for sig in (signal.SIGINT, signal.SIGTERM)}
    try:
        yield
    finally:
        try:
            signal.signal(signal.SIGINT, previous[signal.SIGINT])
        finally:
            signal.signal(signal.SIGTERM, previous[signal.SIGTERM])
        for signum, frame in pending:
            handler = previous[signum]
            if callable(handler):
                handler(signum, frame)
            elif handler != signal.SIG_IGN:
                # Default termination must still unwind through the recorder's cleanup.
                raise SystemExit(128 + signum)


@contextmanager
def uninterrupted_cleanup():
    previous = {sig: signal.signal(sig, signal.SIG_IGN) for sig in (signal.SIGINT, signal.SIGTERM)}
    try:
        yield
    finally:
        for sig, handler in previous.items():
            signal.signal(sig, handler)


class RecordingCleanup:
    """Own only the launched helper and the exact game processes captured for this run."""

    def __init__(self, exe, steam_pid, out):
        self.exe, self.out = exe, out
        self.before = process_snapshot()
        self.steam_pid = steam_pid
        self.launcher = None
        self.launcher_identity = None
        self.game_pid = None
        self.owned = {}
        self.probe = None
        self.video = []

    def backup_video(self):
        # Include absent configs for existing accounts: a temporary run must not create saved settings either.
        for account in (STEAM_DIR / "userdata").glob("*"):
            if not account.is_dir():
                continue
            path = account / "730/local/cfg/cs2_video.txt"
            content = path.read_bytes() if path.exists() else None
            self.video.append((path, content, path.stat().st_mode & 0o777 if content is not None else None))
        (self.out / "video-settings-backup.json").write_text(json.dumps([
            {"path": str(path), "content_base64": base64.b64encode(content).decode() if content is not None else None,
             "mode": mode} for path, content, mode in self.video], indent=2) + "\n")

    def launched(self, launcher):
        self.launcher = launcher
        row = process_snapshot().get(launcher.pid)
        if launcher.poll() is None and row is not None:
            self.launcher_identity = row["identity"]
            self.owned[launcher.pid] = self.launcher_identity
            self.capture_children(process_snapshot())

    def discover_game(self):
        rows = process_snapshot()
        roots = set()
        if (self.launcher is not None and self.launcher.poll() is None and self.launcher.pid in rows
                and rows[self.launcher.pid]["identity"] == self.launcher_identity):
            roots.add(self.launcher.pid)
        if self.steam_pid in rows and rows[self.steam_pid] == self.before.get(self.steam_pid):
            roots.add(self.steam_pid)
        def launched_by_us(pid):
            seen = set()
            while pid in rows and pid not in seen:
                if pid in roots:
                    return True
                seen.add(pid)
                pid = rows[pid]["parent"]
            return False
        candidates = [pid for pid, row in rows.items()
                      if is_game_process(row, self.exe) and row != self.before.get(pid) and launched_by_us(pid)]
        if len(candidates) > 1:
            raise RuntimeError("More than one newly launched game process; refusing to choose a process to stop.")
        if candidates:
            self.game_pid = candidates[0]
            self.owned[self.game_pid] = rows[self.game_pid]["identity"]
            self.capture_children(rows)
        return self.game_pid

    def capture_children(self, rows):
        parents = {pid for pid, identity in self.owned.items()
                   if pid in rows and rows[pid]["identity"] == identity}
        while True:
            children = {pid for pid, row in rows.items() if row["parent"] in parents
                        and row["identity"] != self.before.get(pid, {}).get("identity")}
            if children <= parents:
                break
            parents |= children
        for pid in parents:
            self.owned[pid] = rows[pid]["identity"]

    def game_running(self):
        rows = process_snapshot()
        self.capture_children(rows)
        return self.game_pid in rows and rows[self.game_pid]["identity"] == self.owned.get(self.game_pid)

    def stop_processes(self):
        discovery_error = None
        if self.game_pid is None and self.launcher is not None:
            try:
                self.discover_game()  # A startup exception may occur after the game was spawned.
            except RuntimeError as error:
                discovery_error = error  # Still reap our launch helper if game attribution is ambiguous.
        self.capture_children(process_snapshot())
        for sig, seconds in ((signal.SIGTERM, 10), (signal.SIGKILL, 5)):
            # Stop the launch helper first; it must not spawn another child during restoration.
            if self.launcher is not None and self.launcher.poll() is None:
                self.launcher.send_signal(sig)
            rows = process_snapshot()
            self.capture_children(rows)
            live = [pid for pid, identity in self.owned.items()
                    if pid in rows and rows[pid]["identity"] == identity
                    and (self.launcher is None or pid != self.launcher.pid)]
            for pid in live:
                try:
                    os.kill(pid, sig)
                except ProcessLookupError:
                    pass
            deadline = time.monotonic() + seconds
            while time.monotonic() < deadline:
                rows = process_snapshot()
                self.capture_children(rows)
                if not any(pid in rows and rows[pid]["identity"] == identity
                           for pid, identity in self.owned.items()) and (self.launcher is None or self.launcher.poll() is not None):
                    if self.launcher is not None:
                        self.launcher.wait()
                    if discovery_error is not None:
                        raise RuntimeError(str(discovery_error) + " Video settings backup retained at " + str(self.out))
                    return
                time.sleep(0.1)
        raise RuntimeError("The recording's processes did not stop; video settings backup retained at " + str(self.out))

    def restore_video(self):
        if self.video and any(is_game_process(row, self.exe) for row in process_snapshot().values()):
            raise RuntimeError("Another game process is still running; video settings backup retained at " + str(self.out))
        for path, content, mode in self.video:
            if content is None:
                path.unlink(missing_ok=True)
                continue
            path.parent.mkdir(parents=True, exist_ok=True)
            # Replace atomically, rather than truncating a config if writing fails partway through.
            with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".record-session-", delete=False) as temporary:
                temp_path = Path(temporary.name)
                try:
                    temporary.write(content)
                    temporary.flush()
                    os.fsync(temporary.fileno())
                    os.fchmod(temporary.fileno(), mode)
                    os.replace(temp_path, path)
                finally:
                    temp_path.unlink(missing_ok=True)

    def finish(self):
        with uninterrupted_cleanup():
            try:
                if self.probe is not None:
                    self.probe.stop.set()
                    self.probe.join(timeout=3)
                    if self.probe.is_alive():
                        raise RuntimeError("The native network probe did not stop.")
            finally:
                self.stop_processes()
                self.restore_video()


def wait_for_console(path, pattern, after, timeout, running=None):
    """Wait until the game's console log has a line matching pattern, written after offset `after`."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if running is not None and not running():
            return False
        if path.exists():
            text = path.read_text(errors="replace")
            if re.search(pattern, text[after:] if len(text) >= after else text, re.M):
                return True
        time.sleep(1)
    return False


def wine_env():
    env = {k: v for k, v in os.environ.items() if k in ("HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL")}
    env.update(WINEPREFIX=str(PREFIX), WINEDEBUG="-all,err+all", PATH=f"{WINE.parent}:/usr/bin:/bin:/usr/sbin:/sbin")
    return env


def pids(pattern):
    out = subprocess.run(["/usr/bin/pgrep", "-f", pattern], capture_output=True, text=True).stdout
    return [int(p) for p in out.split()]


def steam_launcher_pids():
    return pids(r"Steam/steam\.exe")


def ensure_steam():
    """Reuse a Steam started by this tool with frame statistics; otherwise (re)start Steam."""
    running = steam_launcher_pids()
    if STEAM_STATE.exists() and running:
        state = json.loads(STEAM_STATE.read_text())
        if (state.get("launcher_pid") in running and state.get("frames") == str(FRAMES) and state.get("wine") == str(WINE)
                and state.get("tuning") == GAME_TUNING):
            return state, False
    if running or pids(r"steamwebhelper"):
        print("Restarting Steam so games inherit frame statistics...", flush=True)
        subprocess.run([str(WINE), str(STEAM_DIR / "steam.exe"), "-shutdown"], env=wine_env(),
                       cwd=STEAM_DIR, capture_output=True, timeout=60)
        deadline = time.monotonic() + 90
        while time.monotonic() < deadline and (steam_launcher_pids() or pids(r"steamwebhelper")):
            time.sleep(1)
        if steam_launcher_pids() or pids(r"steamwebhelper"):
            raise SystemExit("Steam did not shut down within 90 s; close it and try again.")
        try:
            subprocess.run([str(WINE.parent / "wineserver"), "-w"], env=wine_env(), timeout=60)
        except subprocess.TimeoutExpired:
            pass  # background services can linger; Steam itself has exited
    result = subprocess.run([sys.executable, str(BASE / "GameBridge/Tools/probe-steam-browser.py"), "--metal-lab", "--wine", str(WINE),
                             "--env", f"GAMEBRIDGE_FRAME_STATS={FRAMES}", *[f"--env={k}={v}" for k, v in GAME_TUNING.items()]],
                            capture_output=True, text=True, timeout=180)
    report = json.loads(result.stdout[result.stdout.index("{"):])
    if result.returncode or not report.get("official_helper_restored"):
        raise SystemExit("Steam did not start cleanly:\n" + result.stdout[-2000:] + result.stderr[-2000:])
    state = {"launcher_pid": report["launcher_pid"], "frames": str(FRAMES), "wine": str(WINE), "tuning": GAME_TUNING, "started": time.time()}
    STEAM_STATE.write_text(json.dumps(state, indent=2) + "\n")
    return state, True


class NetProbe(threading.Thread):
    """Native UDP round trips (STUN binding requests) to Valve's relay network."""

    def __init__(self, server, interval=0.5):
        super().__init__(daemon=True)
        self.server, self.interval, self.rows = server, interval, []
        self.stop = threading.Event()

    def run(self):
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            seq = 0
            next_send = time.monotonic()
            while not self.stop.is_set():
                seq += 1
                tid = os.urandom(12)
                message = struct.pack("!HHI", 1, 0, 0x2112A442) + tid
                planned, sent = next_send, time.monotonic()
                rtt = None
                try:
                    sock.sendto(message, self.server)
                    # Unrelated datagrams must not extend a probe forever or prevent joining it.
                    deadline = sent + 1.0
                    while not self.stop.is_set() and time.monotonic() < deadline:
                        sock.settimeout(max(0.001, deadline - time.monotonic()))
                        data, _ = sock.recvfrom(2048)
                        if data[8:20] == tid:
                            rtt = (time.monotonic() - sent) * 1000
                            break
                except OSError:
                    pass
                self.rows.append({"t": time.time(), "seq": seq, "rtt_ms": rtt, "send_late_ms": (sent - planned) * 1000})
                next_send = planned + self.interval
                self.stop.wait(max(0.0, next_send - time.monotonic()))


def sample_processes(game_pid):
    groups = {"game": [game_pid], "wineserver": pids(r"Wine Metal Lab\.app.*wineserver"),
              "steam_browser": pids(r"steamwebhelper"), "steam": steam_launcher_pids()}
    every = sorted({p for group in groups.values() for p in group})
    out = subprocess.run(["/bin/ps", "-o", "pid=,%cpu=,rss=", "-p", ",".join(map(str, every))],
                         capture_output=True, text=True).stdout
    stats = {int(pid): (float(cpu), int(rss)) for pid, cpu, rss in (line.split() for line in out.splitlines())}
    row = {"t": time.time()}
    for name, members in groups.items():
        row[name + "_cpu"] = round(sum(stats.get(p, (0, 0))[0] for p in members), 1)
        row[name + "_rss_mb"] = round(sum(stats.get(p, (0, 0))[1] for p in members) / 1024)
    return row


def sample_system():
    therm = subprocess.run(["/usr/bin/pmset", "-g", "therm"], capture_output=True, text=True).stdout
    limit = re.search(r"CPU_Speed_Limit\s*=\s*(\d+)", therm)
    level = subprocess.run(["/usr/sbin/sysctl", "-n", "kern.memorystatus_level"], capture_output=True, text=True).stdout
    route = subprocess.run(["/sbin/route", "-n", "get", "default"], capture_output=True, text=True).stdout
    iface = re.search(r"interface: (\S+)", route)
    return {"t": time.time(), "cpu_speed_limit": int(limit.group(1)) if limit else None,
            "memory_free_pct": int(level) if level.strip().isdigit() else None,
            "default_interface": iface.group(1) if iface else None}


def percentile(values, pct):
    values = sorted(v for v in values if v is not None)
    if not values:
        return None
    return round(values[min(len(values) - 1, int(len(values) * pct / 100))], 2)


def parse_console(text, year):
    """Extract network warnings, connections and matches from a CS2 console log."""
    def stamp(match):
        return time.mktime(time.strptime(f"{year}/{match}", "%Y/%m/%d %H:%M:%S"))
    warnings = [{"t": stamp(m.group(1)), "ms": float(m.group(2)), "where": m.group(3)[:160]} for m in re.finditer(
        r"^(\d\d/\d\d \d\d:\d\d:\d\d) \[SteamNetSockets\] SteamNetworkingSockets lock held for ([\d.]+)ms\.\s+"
        r"\(Performance warning\.\)\s+(.*)$", text, re.M)]
    connects = [{"t": stamp(m.group(1)), "server": m.group(2)} for m in re.finditer(
        r"^(\d\d/\d\d \d\d:\d\d:\d\d) \[Client\] CL:  Connected to '(=\[A:[^']+)'", text, re.M)]
    disconnects = [{"t": stamp(m.group(1)), "reason": m.group(2)} for m in re.finditer(
        r"^(\d\d/\d\d \d\d:\d\d:\d\d) \[Client\] Disconnected from server: (\S+)", text, re.M)]
    relays = [{"t": stamp(m.group(1)), "relay": m.group(2), "ping_ms": int(m.group(3))} for m in re.finditer(
        r"^(\d\d/\d\d \d\d:\d\d:\d\d) \[SteamNetSockets\] .*(?:Selecting|Switched primary to) (\S+ \([\d.:]+\)) "
        r"(?:as primary\.\s+)?\(Ping = (\d+)", text, re.M)]
    ingame, start = [], None
    for m in re.finditer(r"^(\d\d/\d\d \d\d:\d\d:\d\d) ChangeGameUIState: (\S+) -> (\S+)", text, re.M):
        if m.group(3) == "CSGO_GAME_UI_STATE_INGAME" and start is None:
            start = stamp(m.group(1))
        elif m.group(3) in ("CSGO_GAME_UI_STATE_MAINMENU", "CSGO_GAME_UI_STATE_LOADINGSCREEN") and start is not None:
            ingame.append((start, stamp(m.group(1))))
            start = None
    if start is not None:
        ingame.append((start, None))
    stun = re.search(r"P2P_STUN_ServerList to '([\d.]+):(\d+)'", text)
    relay_failed = "Unable to communicate with ANY of" in text and "avail=OK" not in text
    return {"lock_warnings": warnings, "connects": connects, "ingame": ingame, "disconnects": disconnects, "relays": relays,
            "stun_server": (stun.group(1), int(stun.group(2))) if stun else None, "relay_network_failed": relay_failed}


def summarise(session, frames, processes, system, net, console):
    start, end = session["game_started"], session["game_ended"]
    matches = []
    for begin, stop in console["ingame"]:
        server = next((c["server"] for c in reversed(console["connects"]) if c["t"] <= begin + 5), "local")
        matches.append({"start": begin, "end": stop or end, "server": server})

    def in_match(t):
        return any(m["start"] + 10 <= t <= m["end"] for m in matches)  # skip the first 10 s of loading

    window = [f for f in frames if in_match(f["t"])] or frames
    report = {"game": session["game"], "duration_min": round((end - start) / 60, 1),
              "matches": [{"server": m["server"], "minutes": round((m["end"] - m["start"]) / 60, 1)} for m in matches],
              "frames_scope": "in match" if matches and window is not frames else "whole session"}
    if window:
        fps = [f["submitted"] for f in window]
        report["fps"] = {"median": statistics.median(fps), "p5": percentile(fps, 5), "min": min(fps)}
        report["frame_time_ms"] = {"p50": statistics.median(f["submit_p50_ms"] for f in window),
                                   "typical_p99": statistics.median(f["submit_p99_ms"] for f in window),
                                   "worst": max(f["submit_max_ms"] for f in window)}
        report["hitches"] = {"total": sum(f["submit_hitches"] for f in window),
                             "per_minute": round(sum(f["submit_hitches"] for f in window) / max(1, len(window)) * 60, 1),
                             "frames_over_50ms": sum(f["submit_over50ms"] for f in window),
                             "seconds_with_hitch": sum(1 for f in window if f["submit_hitches"])}
        shown = [f for f in window if f["shown"]]
        if shown:
            report["shown_on_screen"] = {"fps_median": statistics.median(f["shown"] for f in shown),
                                         "typical_p99_ms": statistics.median(f["shown_p99_ms"] for f in shown),
                                         "hitches": sum(f["shown_hitches"] for f in shown)}
    pwin = [p for p in processes if in_match(p["t"])] or processes
    report["cpu_percent"] = {name: {"avg": round(statistics.mean(p[name + "_cpu"] for p in pwin), 1),
                                    "max": max(p[name + "_cpu"] for p in pwin)}
                             for name in ("game", "wineserver", "steam_browser")} if pwin else {}
    rtts = [r["rtt_ms"] for r in net]
    ok = [r for r in rtts if r is not None]
    if net:
        diffs = [abs(a - b) for a, b in zip(ok, ok[1:])]
        report["network_native"] = {"probes": len(net), "loss_pct": round(100 * (len(rtts) - len(ok)) / len(rtts), 2),
                                    "rtt_p50_ms": percentile(ok, 50), "rtt_p99_ms": percentile(ok, 99),
                                    "rtt_max_ms": round(max(ok), 1) if ok else None,
                                    "jitter_ms": round(statistics.mean(diffs), 2) if diffs else None,
                                    "server": f"{session['stun_server'][0]}:{session['stun_server'][1]}"}
    warn = [w for w in console["lock_warnings"] if start - 5 <= w["t"] <= end + 5]
    warn_match = [w for w in warn if in_match(w["t"])]
    minutes = sum((m["end"] - m["start"]) for m in matches) / 60 or report["duration_min"] or 1
    report["game_network_warnings"] = {"count": len(warn), "in_match": len(warn_match),
                                       "per_match_minute": round(len(warn_match) / minutes, 1),
                                       "max_ms": max((w["ms"] for w in warn), default=None),
                                       "median_ms": statistics.median(w["ms"] for w in warn) if warn else None}
    # Correlate each in-match warning second with frame hitches, CPU and the native probe.
    def near(rows, t, span=1.0):
        return [r for r in rows if abs(r["t"] - t) <= span]
    corr = {"with_frame_hitch": 0, "with_native_probe_spike": 0, "with_game_cpu_over_600": 0}
    base = percentile(ok, 50) or 0
    for w in warn_match:
        corr["with_frame_hitch"] += any(f["submit_hitches"] or f["submit_over50ms"] for f in near(frames, w["t"]))
        corr["with_native_probe_spike"] += any(r["rtt_ms"] is None or r["rtt_ms"] > base + 20 for r in near(net, w["t"]))
        corr["with_game_cpu_over_600"] += any(p["game_cpu"] > 600 for p in near(processes, w["t"], 1.5))
    report["warning_correlation"] = corr
    report["relays"] = [{"relay": r["relay"], "ping_ms": r["ping_ms"]} for r in console["relays"]][:6]
    report["relay_network_failed"] = console["relay_network_failed"]
    limits = [s["cpu_speed_limit"] for s in system if s["cpu_speed_limit"] is not None]
    report["system"] = {"min_cpu_speed_limit": min(limits) if limits else None,
                        "min_memory_free_pct": min((s["memory_free_pct"] for s in system if s["memory_free_pct"] is not None), default=None),
                        "interfaces": sorted({s["default_interface"] for s in system if s["default_interface"]})}
    return report


def markdown(report, session):
    lines = [f"# {report['game']} session, {time.strftime('%Y-%m-%d %H:%M', time.localtime(session['game_started']))}",
             "", f"- Duration: {report['duration_min']} min; matches: "
             + (", ".join(f"{m['minutes']} min" for m in report["matches"]) or "none")]
    if "fps" in report:
        f, ft, h = report["fps"], report["frame_time_ms"], report["hitches"]
        lines += [f"- FPS ({report['frames_scope']}): median {f['median']}, 5th percentile {f['p5']}, lowest second {f['min']}",
                  f"- Frame time: median {ft['p50']} ms, typical 99th percentile {ft['typical_p99']} ms, worst {ft['worst']} ms",
                  f"- Hitches (frame > 2x median): {h['total']} ({h['per_minute']}/min), frames over 50 ms: {h['frames_over_50ms']}"]
    if "shown_on_screen" in report:
        s = report["shown_on_screen"]
        lines.append(f"- Shown on screen: median {s['fps_median']} FPS, typical 99th percentile {s['typical_p99_ms']} ms")
    if "network_native" in report:
        n = report["network_native"]
        lines.append(f"- Native network to {n['server']}: RTT p50 {n['rtt_p50_ms']} ms, p99 {n['rtt_p99_ms']} ms, "
                     f"max {n['rtt_max_ms']} ms, jitter {n['jitter_ms']} ms, loss {n['loss_pct']}%")
    g = report["game_network_warnings"]
    lines.append(f"- Game network-thread stalls: {g['count']} ({g['in_match']} in match, {g['per_match_minute']}/min), "
                 f"median {g['median_ms']} ms, max {g['max_ms']} ms")
    c = report["warning_correlation"]
    if g["in_match"]:
        lines.append(f"  - of those: {c['with_frame_hitch']} near a frame hitch, {c['with_native_probe_spike']} near a "
                     f"native network spike, {c['with_game_cpu_over_600']} with game CPU over 600%")
    for name, v in report.get("cpu_percent", {}).items():
        lines.append(f"- CPU {name}: avg {v['avg']}%, max {v['max']}%")
    s = report["system"]
    lines.append(f"- Thermal CPU limit (min): {s['min_cpu_speed_limit']}; memory free (min): {s['min_memory_free_pct']}%; "
                 f"network: {', '.join(s['interfaces'])}")
    if report["relay_network_failed"]:
        lines.append("- WARNING: the game could not reach Valve's relay network (check VPN/MTU)")
    return "\n".join(lines) + "\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--appid", default="730", choices=sorted(GAMES))
    parser.add_argument("--fps-max", type=int, default=120, help="0 leaves the game's own setting")
    parser.add_argument("--max-minutes", type=int, default=240)
    parser.add_argument("--bots", metavar="MAP", help="hands-free local deathmatch against bots on MAP")
    parser.add_argument("--minutes", type=float, default=3, help="length of a --bots run")
    parser.add_argument("--resolution", metavar="WxH", help="render resolution for a --bots run only")
    parser.add_argument("--runtime", type=Path, help="another copy of the lab runtime (the .app) to run Steam and the game from")
    args = parser.parse_args(argv)
    if args.runtime:
        global WINE
        WINE = args.runtime.resolve() / "Contents/Resources/wine/bin/wine"
        if not WINE.is_file():
            parser.error(f"no wine at {WINE}")
    if args.resolution and not (args.bots and re.fullmatch(r"\d{3,4}x\d{3,4}", args.resolution)):
        parser.error("--resolution takes WxH and needs --bots")
    if args.bots and not re.fullmatch(r"[a-z0-9_]+", args.bots):
        parser.error("--bots takes a map name such as de_dust2")
    game = GAMES[args.appid]
    TELEMETRY.mkdir(parents=True, exist_ok=True)
    if pids(game["exe"]):
        raise SystemExit(f"{game['exe']} is already running; close it first.")
    state, restarted = ensure_steam()
    out = DATA / "sessions" / f"{time.strftime('%Y%m%d-%H%M%S')}-{args.appid}"
    out.mkdir(parents=True)
    frames_offset = FRAMES.stat().st_size if FRAMES.exists() else 0

    launch = ["-applaunch", args.appid, *game["args"]] + (["+fps_max", str(args.fps_max)] if args.fps_max else [])
    if args.bots:
        launch += ["+game_type", "1", "+game_mode", "2", "+map", args.bots]
        if args.resolution:
            width, height = args.resolution.split("x")
            launch += ["-w", width, "-h", height]
    cleanup = RecordingCleanup(game["exe"], state["launcher_pid"], out)
    with recording_signals():
        try:
            if args.resolution:
                cleanup.backup_video()
            if game["console"].exists():
                # Start from an empty game log so markers from an earlier session cannot match.
                game["console"].replace(game["console"].with_name("console.previous.log"))
            with defer_spawn_signals():
                cleanup.launched(subprocess.Popen([str(WINE), str(STEAM_DIR / "steam.exe"), *launch],
                                 env=wine_env(), cwd=STEAM_DIR, stdout=subprocess.DEVNULL,
                                 stderr=subprocess.DEVNULL, start_new_session=True))
            deadline = time.monotonic() + 180
            while time.monotonic() < deadline and cleanup.discover_game() is None:
                time.sleep(1)
            game_pid = cleanup.game_pid
            if game_pid is None:
                raise SystemExit(f"{game['name']} did not start within 3 minutes or could not be tied to this Steam launch.")
            session = {"game": game["name"], "appid": args.appid, "game_pid": game_pid, "game_started": time.time(),
                       "steam_restarted": restarted, "launch": launch}
            stop_at = time.monotonic() + args.max_minutes * 60
            if args.bots:
                print(f"Recording {game['name']} (pid {game_pid}): bot deathmatch on {args.bots} for {args.minutes} min.", flush=True)
            else:
                print(f"Recording {game['name']} (pid {game_pid}). Play, then quit the game; the report is written when it closes.",
                      flush=True)

            # Use the STUN server the game itself was given, once its log names it.
            stun = ("155.133.238.195", 3478)
            for _ in range(30):
                if time.monotonic() >= stop_at or not cleanup.game_running():
                    break
                if game["console"].exists():
                    found_stun = parse_console(game["console"].read_text(errors="replace"), time.localtime().tm_year)["stun_server"]
                    if found_stun:
                        stun = found_stun
                        break
                time.sleep(1)
            session["stun_server"] = stun
            probe = cleanup.probe = NetProbe(stun)
            probe.start()
            processes, system = [], []
            quit_at = None
            if args.bots and time.monotonic() < stop_at and cleanup.game_running():
                session["bots_map_loaded"] = wait_for_console(game["console"], r"-> CSGO_GAME_UI_STATE_INGAME", 0,
                                                             min(240, stop_at - time.monotonic()), cleanup.game_running)
                quit_at = time.monotonic() + args.minutes * 60
            tick = 0
            session["ended_by"] = "game closed"
            while cleanup.game_running():
                now = time.monotonic()
                if now >= stop_at or (quit_at is not None and now >= quit_at):
                    session["ended_by"] = "bot time limit" if quit_at is not None and now >= quit_at else "time limit"
                    break
                processes.append(sample_processes(game_pid))
                if tick % 5 == 0:
                    system.append(sample_system())
                tick += 1
                time.sleep(1)
        finally:
            # Always stop our processes before restoring settings: CS2 writes its config when it exits.
            cleanup.finish()
    session["game_ended"] = time.time()
    time.sleep(2)

    frames = []
    if FRAMES.exists():
        with FRAMES.open() as f:
            f.seek(frames_offset)
            for line in f:
                row = dict(field.split("=", 1) for field in line.split())
                if row.get("pid") == str(game_pid):
                    frames.append({k: float(v) if "." in v else int(v) for k, v in row.items()})
    console_text = game["console"].read_text(errors="replace") if game["console"].exists() else ""
    console = parse_console(console_text, time.localtime(session["game_started"]).tm_year)
    if console_text:
        (out / "console.log").write_text(console_text)
    for name, rows in (("frames", frames), ("processes", processes), ("system", system), ("network", probe.rows)):
        (out / f"{name}.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows))
    report = summarise(session, frames, processes, system, probe.rows, console)
    (out / "report.json").write_text(json.dumps({"session": session, "report": report}, indent=2) + "\n")
    text = markdown(report, session)
    (out / "report.md").write_text(text)
    print(text + f"\nFull data: {out}")


if __name__ == "__main__":
    main()

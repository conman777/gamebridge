#!/usr/bin/env python3
"""Compare a task-owned Wine UDP event wait with a native loopback echo client.

Neither client sends packets outside this Mac. No Steam/game data is inspected.
The Wine helper shares GameBridge's running wineserver to include its contention.
"""
import concurrent.futures
import argparse
import json
import os
import re
from pathlib import Path
import socket
import struct
import subprocess
import threading
import time


def stats(values):
    ordered = sorted(values)
    if not ordered:
        return {'count': 0}
    return {'count': len(ordered), 'median_ms': ordered[len(ordered) // 2],
            'p99_ms': ordered[min(len(ordered)-1, int(len(ordered)*0.99))],
            'max_ms': ordered[-1], 'over_16ms': sum(x > 16 for x in ordered)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--scheduler-lab', action='store_true')
    parser.add_argument('--network-lab', action='store_true')
    parser.add_argument('--label', default='local-udp-event-timing')
    args = parser.parse_args()
    if not re.fullmatch(r'[a-z0-9-]+', args.label):
        parser.error('Use a simple result label')
    if args.scheduler_lab and args.network_lab:
        parser.error('Choose one runtime')
    root = Path(__file__).resolve().parents[2]
    lab = root / 'work/gamebridge-metal-lab'
    app = 'Wine Network Timing.app' if args.network_lab else ('Wine Scheduler Test.app' if args.scheduler_lab else 'Wine Metal Lab.app')
    wine = lab / ('runtime/' + app + '/Contents/Resources/wine/bin/wine')
    exe = lab / 'probes/winsock-loopback-timing.exe'
    if not wine.is_file() or not exe.is_file():
        raise RuntimeError('Build the task-owned loopback probe first')
    stop = threading.Event()
    cancel_client = threading.Event()
    deadline = time.monotonic() + 40
    server = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    server.bind(('127.0.0.1', 0))
    server.settimeout(0.1)
    port = server.getsockname()[1]

    def echo():
        while not stop.is_set():
            try:
                packet, sender = server.recvfrom(64)
                if len(packet) == 8 and packet[:4] == b'GBTM':
                    server.sendto(packet, sender)
            except socket.timeout:
                pass

    def native_client():
        samples = []
        timeouts = 0
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
            client.connect(('127.0.0.1', port))
            client.settimeout(0.5)
            for seq in range(960):
                if cancel_client.is_set() or time.monotonic() >= deadline:
                    break
                packet = struct.pack('!II', 0x4742544d, seq)
                started = time.perf_counter_ns()
                client.send(packet)
                try:
                    if client.recv(64) != packet:
                        raise RuntimeError('Unexpected local echo reply')
                    samples.append((time.perf_counter_ns()-started)/1e6)
                except socket.timeout:
                    timeouts += 1
                    if timeouts >= 3:
                        break
                time.sleep(0.016)
        return {'summary': stats(samples), 'timeouts': timeouts, 'rtt_ms': samples,
                'completed': len(samples) == 960 and timeouts == 0}

    env = {k: os.environ[k] for k in ('HOME', 'USER', 'LOGNAME', 'TMPDIR', 'LANG') if k in os.environ}
    env.update(PATH=str(wine.parent)+':/usr/bin:/bin', WINEDEBUG='-all,err+all',
               WINEPREFIX=str(root / 'work/gamebridge-data/prefixes/steam'))
    thread = threading.Thread(target=echo, daemon=True)
    thread.start()
    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
            native = pool.submit(native_client)
            try:
                result = subprocess.run([str(wine), str(exe), str(port)], env=env,
                                        capture_output=True, text=True,
                                        timeout=max(0.1, deadline-time.monotonic()))
            except subprocess.TimeoutExpired:
                cancel_client.set()
                result = subprocess.CompletedProcess([], 124, '', 'Wine probe exceeded its deadline')
            except OSError as error:
                cancel_client.set()
                result = subprocess.CompletedProcess([], 125, '', 'Wine probe could not start: '+str(error))
            values = [float(line.split(',')[1]) for line in result.stdout.splitlines()
                      if line and line[0].isdigit() and len(line.split(',')) == 2]
            report = {'time': time.strftime('%Y-%m-%d %H:%M:%S'), 'native': native.result(),
                      'wine': {'summary': stats(values), 'exit_code': result.returncode,
                               'probe_diagnostics': result.stderr[-2000:], 'rtt_ms': values},
                      'scope': '127.0.0.1 only; Wine client uses WSAEventSelect and WaitForSingleObject at THREAD_PRIORITY_HIGHEST.',
                      'limitations': 'Synthetic probe, not CS2 packet or mutex timing. Native Python and Wine C clients have different implementations. Startup times and thread priorities differ.'}
    finally:
        stop.set()
        thread.join(timeout=1)
        server.close()
    report['scheduler_runtime'] = args.scheduler_lab
    report['network_runtime'] = args.network_lab
    output = root / ('work/gamebridge-cs2-diagnostics/jitter/' + args.label + '.json')
    output.write_text(json.dumps(report, indent=2)+'\n')
    print(json.dumps({k: {'summary': report[k]['summary']} for k in ('native', 'wine')}, indent=2))
    return 0 if result.returncode == 0 and len(values) == 960 and report['native']['completed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())

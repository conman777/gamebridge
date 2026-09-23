#!/usr/bin/env python3
"""Read macOS scheduling metadata for only the owned GameBridge CS2 process.

Does not read process memory, collect stacks, or change thread priorities.
Only networking thread names and aggregate counts are emitted.
"""
import argparse
import ctypes as c
import json
from pathlib import Path
import re
import subprocess
import time


class ThreadInfo(c.Structure):
    # Xcode SDK sys/proc_info.h: struct proc_threadinfo.
    _fields_ = [('user_time', c.c_uint64), ('system_time', c.c_uint64)] + [
        (name, c.c_int32) for name in
        ('cpu_usage', 'policy', 'run_state', 'flags', 'sleep_time',
         'current_priority', 'priority', 'max_priority')
    ] + [('name', c.c_char * 64)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('pid', type=int)
    parser.add_argument('--seconds', type=int, choices=range(1, 31), default=10)
    parser.add_argument('--scheduler-lab', action='store_true', help='Require the isolated compiler-scheduling Wine runtime')
    parser.add_argument('--game-control-lab', action='store_true', help='Require the unique combined-diagnostic CS2 app host')
    parser.add_argument('--network-lab', action='store_true', help='Require the isolated socket timing Wine runtime')
    parser.add_argument('--native-wake-lab', action='store_true', help='Require the isolated address-wait renderer runtime')
    parser.add_argument('--metal-timing-lab', action='store_true', help='Require the isolated Metal call timing runtime')
    args = parser.parse_args()
    if args.pid <= 0:
        parser.error('A positive CS2 process ID is required')
    if sum((args.scheduler_lab, args.network_lab, args.game_control_lab, args.native_wake_lab, args.metal_timing_lab)) > 1:
        parser.error('Choose one runtime')
    root = Path(__file__).resolve().parents[2]
    expected = root / ('work/gamebridge-data/prefixes/steam/drive_c/Program Files (x86)/'
                       'Steam/steamapps/common/Counter-Strike Global Offensive/game/bin/win64/cs2.exe')
    runtime_app = 'Wine Network Timing.app' if args.network_lab else ('Wine Scheduler Test.app' if args.scheduler_lab else 'Wine Metal Lab.app')
    if args.native_wake_lab:
        runtime_app = 'Wine Native Wake.app'
    if args.metal_timing_lab:
        runtime_app = 'Wine Metal Timing.app'
    expected_host = root / ('work/gamebridge-metal-lab/runtime/' + runtime_app + '/'
                            'Contents/Resources/wine/lib/wine/x86_64-unix/wine')
    if args.game_control_lab:
        expected_host = root / ('work/gamebridge-metal-lab/runtime/Wine Game Control.app/'
                                'Contents/Resources/GameBridge CS2 Host.app/Contents/MacOS/wine')
    expected_command = r'C:\Program Files (x86)\Steam\steamapps\common\Counter-Strike Global Offensive\game\bin\win64\cs2.exe'
    lib = c.CDLL('/usr/lib/libproc.dylib', use_errno=True)
    lib.proc_pidpath.argtypes = [c.c_int, c.c_void_p, c.c_uint32]
    lib.proc_pidpath.restype = c.c_int
    lib.proc_pidinfo.argtypes = [c.c_int, c.c_int, c.c_uint64, c.c_void_p, c.c_int]
    lib.proc_pidinfo.restype = c.c_int

    def is_owned_game():
        buf = c.create_string_buffer(4096)
        n = lib.proc_pidpath(args.pid, buf, len(buf))
        if n <= 0 or Path(buf.value.decode()).resolve() != expected_host.resolve():
            return False
        command = subprocess.run(['/bin/ps', '-ww', '-p', str(args.pid), '-o', 'comm='],
                                 capture_output=True, text=True, timeout=5)
        return command.returncode == 0 and command.stdout.strip() == expected_command

    if not is_owned_game():
        parser.error('The PID does not identify the owned GameBridge CS2 executable')
    modules = subprocess.run(['/usr/sbin/lsof', '-nP', '-a', '-p', str(args.pid),
                              '-Fn', '--', str(expected)],
                             capture_output=True, text=True, timeout=10)
    if modules.returncode or 'n' + str(expected) not in modules.stdout.splitlines():
        parser.error('The process does not have the owned CS2 executable open')
    samples = []
    for index in range(args.seconds):
        if not is_owned_game():
            break
        ids = (c.c_uint64 * 4096)()
        # XNU bsd/sys/proc_info_private.h: PROC_PIDLISTTHREADIDS (28).
        # Paired with public PROC_PIDTHREADID64INFO (15), validated on this Mac.
        n = lib.proc_pidinfo(args.pid, 28, 0, ids, c.sizeof(ids))
        if n <= 0 or n >= c.sizeof(ids) or n % 8:
            raise RuntimeError('Unable to obtain a complete thread ID list')
        summary = {}
        network = []
        for tid in ids[:n // 8]:
            info = ThreadInfo()
            if lib.proc_pidinfo(args.pid, 15, tid, c.byref(info), c.sizeof(info)) != c.sizeof(info):
                continue  # A thread can exit during collection.
            summary[str(info.priority)] = summary.get(str(info.priority), 0) + 1
            name = bytes(info.name).split(b'\0', 1)[0].decode('utf-8', 'replace')
            if re.search(r'network|socket|packet|steamnet', name, re.I):
                network.append({'tid': tid, 'name': name,
                                'base_priority': info.priority,
                                'current_priority': info.current_priority,
                                'policy': info.policy, 'run_state': info.run_state,
                                'cpu_usage': info.cpu_usage,
                                'user_time_ns': info.user_time,
                                'system_time_ns': info.system_time})
        samples.append({'sample': index, 'monotonic_seconds': time.monotonic(),
                        'thread_count': sum(summary.values()),
                        'base_priority_counts': summary, 'network_threads': network})
        if index + 1 < args.seconds:
            time.sleep(1)
    print(json.dumps({'pid': args.pid, 'requested_samples': args.seconds,
                      'samples': samples,
                      'limitations': 'Periodic thread metadata is not a trace of waits or packet timing.'}, indent=2))
    return 0 if len(samples) == args.seconds else 1


if __name__ == '__main__':
    raise SystemExit(main())

"""Cross-compile self-authored PE64 fixtures; no guest CRT or global install."""
import os
import argparse
from pathlib import Path
import subprocess

source = Path(__file__).resolve().parent
workspace = source.parents[2]
lab = workspace / 'work/gamebridge-pe-lab'
zig_root = workspace / 'work/gamebridge-toolchain/zig-aarch64-macos-0.16.0'
output = lab / 'fixtures'
output.mkdir(parents=True, exist_ok=True)
env = os.environ.copy()
env.update(ZIG_GLOBAL_CACHE_DIR=str(lab / 'zig-global-cache'),
           ZIG_LOCAL_CACHE_DIR=str(lab / 'zig-local-cache'))
names = ['hello', 'slist', 'directories', 'wsprintf', 'wsprintf_unmappable', 'format_message', 'mutex', 'mutex_shutdown', 'sleep_threads', 'invalid_handle', 'memory', 'file_mapping', 'simd', 'sse42', 'cpu_features', 'thread_tls', 'seh', 'seh_details', 'seh_order', 'window', 'd3d11_clear', 'd3d11_triangle', 'd3d11_validation', 'd3d11_exports', 'd3d11_disabled', 'd3d11_unsupported', 'd3d11_export_stub']
names.append('rpc_uuid')
parser = argparse.ArgumentParser()
parser.add_argument('--only', choices=names, nargs='+')
args = parser.parse_args()
with (lab / 'fixture-build.log').open('w') as log:
    for name in (args.only or names):
        command = [str(zig_root / 'zig'), 'cc', '-target', 'x86_64-windows-gnu',
                   '-O2', '-mcpu=baseline', '-ffreestanding', '-fno-stack-protector',
                   '-fms-extensions', '-fexceptions', '-fasync-exceptions', '-nostdlib', '-isystem',
                   str(zig_root / 'lib/libc/include/any-windows-any'),
                   '-Wl,--entry,entry', '-Wl,--subsystem,console', str(source / (name + '.c')),
                   '-lkernel32', '-lntdll', '-luser32', '-lgdi32', '-o', str(output / (name + '.exe'))]
        if name == 'd3d11_export_stub':
            command[command.index('-Wl,--entry,entry')] = '-Wl,--entry,DllMain'
            command.append('-shared')
            command[command.index('-o') + 1] = str(output / 'gamebridge_export_stub.dll')
        log.write(repr(command) + '\n')
        log.flush()
        result = subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT)
        print(name + ': build exit=' + str(result.returncode), flush=True)
        if result.returncode:
            raise SystemExit(result.returncode)

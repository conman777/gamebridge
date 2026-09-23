"""Build the authored mapping control; never launches CS2 or Steam."""
import os
from pathlib import Path
import subprocess
source = Path(__file__).resolve().parent
workspace = source.parents[2]
lab = workspace / 'work/gamebridge-pe-lab'
zig = workspace / 'work/gamebridge-toolchain/zig-aarch64-macos-0.16.0'
env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(lab / 'zig-global-cache'), ZIG_LOCAL_CACHE_DIR=str(lab / 'zig-local-cache'))
command = [str(zig / 'zig'), 'cc', '-target', 'x86_64-windows-gnu', '-O2', '-mcpu=baseline', '-ffreestanding', '-fno-stack-protector', '-nostdlib', '-isystem', str(zig / 'lib/libc/include/any-windows-any'), str(source / 'file_mapping.c'), '-lkernel32', '-Wl,--entry,entry', '-o', str(lab / 'fixtures/file_mapping.exe')]
with (lab / 'file-mapping-build.log').open('w') as log:
    subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
print('Authored file mapping fixture built')

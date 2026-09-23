"""Build authored dependency/initializer controls only; does not execute a game."""
import os
from pathlib import Path
import struct
import subprocess
source = Path(__file__).resolve().parent
workspace = source.parents[2]
lab = workspace / 'work/gamebridge-pe-lab'
zig = workspace / 'work/gamebridge-toolchain/zig-aarch64-macos-0.16.0'
out = lab / 'fixtures'
out.mkdir(parents=True, exist_ok=True)
env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(lab / 'zig-global-cache'), ZIG_LOCAL_CACHE_DIR=str(lab / 'zig-local-cache'))
base = [str(zig / 'zig'), 'cc', '-target', 'x86_64-windows-gnu', '-O2', '-mcpu=baseline',
        '-ffreestanding', '-fno-stack-protector', '-nostdlib', '-isystem', str(zig / 'lib/libc/include/any-windows-any')]
with (lab / 'dll-lifecycle-build.log').open('w') as log:
    for name in ['dll_lifecycle_dep', 'dll_lifecycle_parent', 'dll_lifecycle_fail', 'dll_lifecycle_tls',
                 'dll_lifecycle_lowbase', 'dll_lifecycle_noexports', 'dll_lifecycle']:
        is_dll = name != 'dll_lifecycle'
        command = base + [str(source / (name + '.c')), '-lkernel32', '-Wl,--entry,' + ('DllMain' if is_dll else 'entry')]
        if is_dll:
            command += ['-shared', '-Wl,--out-implib,' + str(out / (name + '.lib'))]
        if name == 'dll_lifecycle_lowbase':
            command += ['-Wl,--image-base,0x10000000']
        if name in ['dll_lifecycle_parent', 'dll_lifecycle_fail', 'dll_lifecycle_noexports']:
            command += [str(out / 'dll_lifecycle_dep.lib')]
        command += ['-o', str(out / (name + ('.dll' if is_dll else '.exe')))]
        subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    for name in ['dll_lifecycle_dep', 'dll_lifecycle_parent', 'dll_lifecycle_fail', 'dll_lifecycle_noexports']:
        image = (out / (name + '.dll')).read_bytes()
        pe = struct.unpack_from('<I', image, 0x3c)[0]
        rva, size = struct.unpack_from('<II', image, pe + 24 + 112 + 5 * 8)
        assert rva and size >= 8, (name, rva, size)
    parent = (out / 'dll_lifecycle_parent.dll').read_bytes()
    assert parent.count(b'dll_lifecycle_dep.dll\0') == 1
    (out / 'dll_lifecycle_missing.dll').write_bytes(parent.replace(b'dll_lifecycle_dep.dll\0', b'dll_lifecycle_abs.dll\0'))
    assert parent.count(b'DependencyValue\0') == 1
    (out / 'dll_lifecycle_missing_export.dll').write_bytes(parent.replace(b'DependencyValue\0', b'DependencyBogus\0'))
    image = (out / 'dll_lifecycle_tls.dll').read_bytes()
    pe = struct.unpack_from('<I', image, 0x3c)[0]
    optional = pe + 24
    assert struct.unpack_from('<H', image, optional)[0] == 0x20b
    rva, size = struct.unpack_from('<II', image, optional + 112 + 9 * 8)
    assert rva and size == 40, (rva, size)
    image = (out / 'dll_lifecycle_noexports.dll').read_bytes()
    pe = struct.unpack_from('<I', image, 0x3c)[0]
    assert struct.unpack_from('<II', image, pe + 24 + 112) == (0, 0), 'no-export control must have no export directory'
    assert struct.unpack_from('<I', image, pe + 24 + 16)[0] != 0, 'no-export control must have a real entrypoint'
    image = (out / 'dll_lifecycle_lowbase.dll').read_bytes()
    pe = struct.unpack_from('<I', image, 0x3c)[0]
    assert struct.unpack_from('<Q', image, pe + 24 + 24)[0] == 0x10000000, 'low-base control must stay below virtual handles'
print('Authored DLL lifecycle fixtures built')

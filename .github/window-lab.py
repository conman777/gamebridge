"""Isolated hosted experiment using the original DXMT public Unix driver API."""
from pathlib import Path
import hashlib
import json
import os
import shutil
import subprocess
import sys

if (sys.argv[1:] != ['--execute'] or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted'
        or os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('GAMEBRIDGE_SAFE_MODE')):
    sys.exit('Specify a temporary hosted runner.')

base = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
provider = base / 'lab/runtimes/native-wine-fex-compat'
app = base / 'download/GameBridge Experimental.app/Contents'
check = app / 'MacOS/gamebridge-check'
fixtures = app / 'Resources/Diagnostics'
prep = [check, 'run-exe', fixtures/'platform.exe', base/'data', '--provider-root', provider,
        '--execute', '--allow-experimental']
subprocess.run(prep, check=True, timeout=120)
preview = subprocess.check_output([check, 'inspect-exe', fixtures/'platform.exe', base/'data', '--provider-root', provider])
prefix = Path(json.loads(preview)['prefix']).resolve(strict=True)
if base not in prefix.parents:
    raise ValueError('Invalid disposable prefix')
src = base / 'dxmt/src'
original = src / 'winemetal/unix/winemetal_unix.c'
for path, expected in [(original, '689129bc59b2055be5e025a1e75a3b248a9930af354d6c942d7d4a36be329dbf'),
                       (src/'winemetal/winemetal.h', 'e0850140c77b90507ffe4db24b583c5abafa31033da75c96e6d0f1c090ecce54')]:
    if hashlib.sha256(path.read_bytes()).hexdigest() != expected:
        raise ValueError('Incorrect DXMT build input')
code = original.read_text()
scratch = base / 'scratch'
scratch.mkdir()
# Keep the original installation read-only. Use the existing DXBC compiler and
# shader cache in the library next to the test driver.
(scratch/'wine').symlink_to(provider/'wine')
output = scratch/'dxmt/aarch64-unix'
output.mkdir(parents=True)
shutil.copytree(provider/'dxmt/aarch64-windows', scratch/'dxmt/aarch64-windows')
core = output/'airconv.so'
shutil.copyfile(provider/'dxmt/aarch64-unix/winemetal.so', core)
binary = output/'winemetal.so'
link = provider/'wine/lib/wine/aarch64-unix'
env = {k:os.environ[k] for k in ('HOME', 'TMPDIR', 'USER', 'LANG') if k in os.environ}
manifest = json.loads((provider/'provider.json').read_text())
env.update(manifest['environment'])
env.update({key:':'.join(str(provider / piece) for piece in values)
            for key, values in manifest['relativeEnvironment'].items()})
env.update(WINEPREFIX=str(prefix), PATH='/usr/bin:/bin:/usr/sbin:/sbin', WINEDEBUG='-all,err+module,warn+module',
           WINEDLLPATH=str(scratch/'dxmt')+':'+str(provider/'wine/lib/wine'),
           FEX_HOSTFEATURES='disableafp', FEX_VECTORTSOENABLED='0', FEX_MEMCPYSETTSOENABLED='0',
           FEX_HALFBARRIERTSOENABLED='1', FEX_X87REDUCEDPRECISION='1')
# Keep the shipped test unchanged. A pass still needs all four signatures.

# Instrument the fixture's vertex constant table. It has exactly one float4
# binding and a single table entry. These copies only apply to that fixture.
for index, mode in enumerate(('inspect', 'bytes', 'copy-constant', 'snapshot-table', 'bind-copy', 'managed-constant')):
    print('VARIANT', mode, flush=True)
    candidate = '#define MODE ' + str(index) + '\n' + code
    candidate = candidate.replace('struct unixcall_mtldevice_newbuffer *params = obj;',
        'static int printed; if (!printed++) fprintf(stderr, "TEST_DRIVER ' + mode + '\\n");\n  struct unixcall_mtldevice_newbuffer *params = obj;', 1)
    start = '    switch ((enum WMTRenderCommandType)next->type) {'
    candidate = candidate.replace(start, '''    static _Thread_local id<MTLBuffer> table, data;
''' + start)
    bind = '      [encoder setVertexBuffer:(id<MTLBuffer>)body->buffer offset:body->offset atIndex:body->index];'
    candidate = candidate.replace(bind, '''      if (body->index == 29) table = (id<MTLBuffer>)body->buffer;
''' + bind)
    marker = '      [encoder useResource:(id<MTLResource>)body->resource\n'
    candidate = candidate.replace(marker, r'''      if ([(id)body->resource respondsToSelector:@selector(contents)] && (body->stages & MTLRenderStageVertex)) {
        data = (id<MTLBuffer>)body->resource;
        fprintf(stderr, "DATA length=%lu mode=%lu read=%d\n", data.length, data.storageMode, (int)body->usage);
      }
''' + marker)
    offset = '      [encoder setVertexBufferOffset:body->offset atIndex:body->index];'
    candidate = candidate.replace(offset, r'''      if (body->index == 29 && table && table.contents && body->offset+8 <= table.length) {
        uint64_t address = *(uint64_t *)((char *)table.contents + body->offset);
        BOOL matched = data && data.contents && address >= data.gpuAddress &&
                       address-data.gpuAddress+16 <= data.length;
        void *cpu = matched ? (char *)data.contents + (address-data.gpuAddress) : NULL;
        fprintf(stderr, "TABLE %lu matched=%d offset=%llu clock=%.2f\n", (unsigned long)body->offset,
                matched, matched ? address-data.gpuAddress : 0ull, matched ? *(float *)cpu : -1.0f);
        if (MODE != 0 && matched) {
          id<MTLBuffer> fresh = nil;
          if (MODE == 2 || MODE == 4 || MODE == 5) {
            fresh = [encoder.device newBufferWithBytes:cpu length:16
                  options:MODE == 5 ? MTLResourceStorageModeManaged : MTLResourceStorageModeShared];
            [encoder useResource:fresh usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
            address = fresh.gpuAddress;
          }
          if (MODE == 3 || MODE == 4) {
            id<MTLBuffer> temp = [encoder.device newBufferWithBytes:&address length:8 options:MTLResourceStorageModeShared];
            [encoder setVertexBuffer:temp offset:0 atIndex:29];
            [temp release];
          } else {
            [encoder setVertexBytes:&address length:8 atIndex:29];
          }
          [fresh release];
          break;
        }
      }
''' + offset)
    file = original.with_name('research.m')
    file.write_text(candidate)
    opts = ['clang', '-O2', '-fblocks', '-fno-objc-arc', '-DNDEBUG', '-arch', 'arm64', '-dynamiclib',
            '-mmacosx-version-min=14.0', '-I'+str(src/'airconv'), file, link/'winemac.so', link/'ntdll.so',
            core, '-lsqlite3', '-Wl,-headerpad_max_install_names', '-Wl,-install_name,@loader_path/research.so',
            '-o', binary]
    for library in ('Foundation','Metal','MetalFX','CoreFoundation','QuartzCore','ColorSync','Cocoa','CoreGraphics'):
        opts.extend(['-framework',library])
    subprocess.run(opts, check=True)
    subprocess.run(['install_name_tool', '-id', '@loader_path/winemetal.so', '-change', '@loader_path/winemetal.so', '@loader_path/airconv.so',
                    '-change', '@loader_path/winemac.so', '@loader_path/../../wine/lib/wine/aarch64-unix/winemac.so',
                    '-change', '@loader_path/ntdll.so', '@loader_path/../../wine/lib/wine/aarch64-unix/ntdll.so',
                    binary], check=True)
    subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none', binary], check=True)
    if mode == 'inspect':
        subprocess.run(['otool', '-L', binary], check=True)
    try:
        proc = subprocess.run([env['WINELOADER'], fixtures/'present11.exe'], env=env, cwd=scratch,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=50)
    except subprocess.TimeoutExpired:
        print('Timeout', flush=True)
        continue
    text = proc.stdout.decode(errors='replace')
    print(text[-3100:], flush=True)
    if 'TEST_DRIVER '+mode not in text:
        sys.exit('The test did not load the new library')
    if proc.returncode == 0 and 'PASS present dx11 bits=64 frames=4' in text:
        print('COMPLETED', mode, flush=True)

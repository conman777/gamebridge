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


for index, mode in enumerate(('reference', 'rebind', 'double', 'bytes', 'whole')):
    print('VARIANT', mode, flush=True)
    candidate = '#import <objc/runtime.h>\n#define MODE ' + str(index) + '\nstatic char gbTableKey;\n' + code
    candidate = candidate.replace('struct unixcall_mtldevice_newbuffer *params = obj;',
        'static int printed; if (!printed++) fprintf(stderr, "TEST_DRIVER ' + mode + '\\n");\n  struct unixcall_mtldevice_newbuffer *params = obj;', 1)
    bind = '      [encoder setVertexBuffer:(id<MTLBuffer>)body->buffer offset:body->offset atIndex:body->index];'
    candidate = candidate.replace(bind, '''      if (body->index == 29) {
        objc_setAssociatedObject(encoder, &gbTableKey, (id)body->buffer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      }
''' + bind)
    offset = '      [encoder setVertexBufferOffset:body->offset atIndex:body->index];'
    candidate = candidate.replace(offset, r'''      if (body->index == 29) {
        id<MTLBuffer> table = objc_getAssociatedObject(encoder, &gbTableKey);
        if (table && table.contents && body->offset < table.length) {
          NSUInteger length = MIN(table.length - body->offset, 14 * sizeof(uint64_t));
          fprintf(stderr, "TABLE offset=%lu size=%lu\n", (unsigned long)body->offset, (unsigned long)length);
          if (MODE == 1) {
            [encoder setVertexBuffer:table offset:body->offset atIndex:body->index];
            break;
          }
          if (MODE == 2)
            [encoder setVertexBufferOffset:body->offset atIndex:body->index];
          if (MODE == 3) {
            [encoder setVertexBytes:(char *)table.contents+body->offset length:length atIndex:body->index];
            break;
          }
          if (MODE == 4) {
            id<MTLBuffer> snapshot = [encoder.device newBufferWithBytes:(char *)table.contents+body->offset
                                                length:length options:MTLResourceStorageModeShared];
            [encoder setVertexBuffer:snapshot offset:0 atIndex:body->index];
            [snapshot release];
            break;
          }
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
    if mode == 'reference':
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

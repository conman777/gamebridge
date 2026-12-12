from pathlib import Path
import json
import os
import subprocess
import sys

if (sys.argv[1:] != ['--execute'] or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted'
        or os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('GAMEBRIDGE_SAFE_MODE')):
    sys.exit('Specify a temporary hosted runner.')

base = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
provider = base / 'lab/runtimes' / os.environ['ENGINE']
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
import shutil
subprocess.run([provider/'wine/bin/wineserver', '-w'], env=dict(os.environ, WINEPREFIX=str(prefix)), timeout=45, check=True)
copy = base / 'isolated'
shutil.copytree(provider, copy)
provider = copy
env = {k:os.environ[k] for k in ('HOME', 'TMPDIR', 'USER', 'LANG') if k in os.environ}
manifest = json.loads((provider/'provider.json').read_text())
env.update(manifest['environment'])
env.update({key:':'.join(str(provider / piece) for piece in values)
            for key, values in manifest['relativeEnvironment'].items()})
env.update(WINEPREFIX=str(prefix), PATH='/usr/bin:/bin:/usr/sbin:/sbin', WINEDEBUG='-all,err+module',
           FEX_HOSTFEATURES='disableafp', FEX_VECTORTSOENABLED='0', FEX_MEMCPYSETTSOENABLED='0',
           FEX_HALFBARRIERTSOENABLED='1', FEX_X87REDUCEDPRECISION='1')
rosetta = manifest['rosettaRequired']
if rosetta:
    for key in list(env):
        if key.startswith('FEX_'):
            del env[key]
    env['ROSETTA_ADVERTISE_AVX'] = '1'
unix = provider / 'wine/lib/wine' / ('x86_64-unix' if rosetta else 'aarch64-unix')
binary = unix / 'winemetal.so'
core = unix / 'airconv.so'
binary.rename(core)
src = base / 'mullion/src'
file = src / 'winemetal/unix/winemetal_unix.c'
text = file.read_text()
# macOS 15 CI ships the 26.2 SDK. Declare the later method for
# compilation. The upstream availability guard still excludes the call.
if subprocess.check_output(["sw_vers", "-productVersion"], text=True).startswith("15."):
    text = text.replace('#import <Metal/Metal.h>', '#import <Metal/Metal.h>\n@protocol GBPlacementSparse\n- (BOOL)supportsPlacementSparse;\n@end')
    text = text.replace('[device supportsPlacementSparse]', '[(id<GBPlacementSparse>)device supportsPlacementSparse]')
mesh = '      [encoder setMeshBytes:body->bytes.ptr length:body->length atIndex:body->index];'
assert text.count(mesh) == 1
file.write_text(text.replace(mesh, '''      fprintf(stderr, "MESH slot=%u target=%u responds=%d family=%d length=%u\\n",
          (unsigned)body->index, (unsigned)SM50_BINDING_INDEX_RASTER_SCALE,
          (int)[encoder respondsToSelector:@selector(setMeshBytes:length:atIndex:)],
          (int)[encoder.device supportsFamily:MTLGPUFamilyApple7], (unsigned)body->length);
      if (body->index == SM50_BINDING_INDEX_RASTER_SCALE && ![encoder.device supportsFamily:MTLGPUFamilyApple7]) break;
''' + mesh) + '''\n__attribute__((constructor)) static void gb_check(void) { fprintf(stderr, "GB_HOST_LOADED\\n"); }\n''')
classes = ['MullionMetalView', 'MullionMetalHost', 'WMTListenerHold', 'WMTSharedNameKeeper',
           'MullionMetal4Encoder', 'MullionMetal4Parts', 'MullionMetal4Buffer']
opts = ['/usr/bin/clang', '-O2', '-fblocks', '-fno-objc-arc', '-DNDEBUG', '-arch', 'x86_64' if rosetta else 'arm64',
        '-dynamiclib', '-mmacosx-version-min=15.0', '-I' + str(src/'airconv'), '-I' + str(src.parent/'include'),
        '-I' + str(src.parent/'libs'), '-x', 'objective-c', file, '-x', 'none', unix / 'winemac.so', unix / 'ntdll.so',
        core, '-lsqlite3', '-Wl,-headerpad_max_install_names', '-Wl,-install_name,@loader_path/research.so',
        '-Wl,-rpath,@loader_path', '-Wl,-rpath,@loader_path/../..', '-o', binary]
opts.extend('-D' + name + '=GB' + name for name in classes)
for fw in ['Foundation','Metal','MetalFX','CoreFoundation','QuartzCore','ColorSync','Cocoa','CoreGraphics','IOKit']:
    opts.extend(['-framework',fw])
def run():
    failed = False
    subprocess.run(opts, check=True)
    subprocess.run(['install_name_tool', '-change','@rpath/winemetal.so','@loader_path/airconv.so',
                    '-change', 'winemac.so', '@loader_path/winemac.so', '-change', 'ntdll.so', '@loader_path/ntdll.so',
                    '-id','@loader_path/winemetal.so',binary], check=True)
    subprocess.run(['otool','-L',binary], check=True)
    subprocess.run(['codesign','--force','--sign','-','--timestamp=none',binary],check=True)
    names = ['readback11','present11']
    if rosetta:
        names += ['readback11-x86','present11-x86']
    for name in names:
        print('PROBE', name, flush=True)
        try:
            result = subprocess.run([provider/'wine/bin/wine', fixtures/(name + '.exe')], cwd=base,
                env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            failed |= result.returncode != 0
            lines = result.stdout.decode(errors='replace').splitlines()
            print('Result', result.returncode, flush=True)
            print('\n'.join(lines[:33] + lines[33:][-12:]), flush=True)
        except subprocess.TimeoutExpired:
            failed = True
            print('Timed out', flush=True)
    return failed


if run() and subprocess.check_output(['sw_vers', '-productVersion'], text=True).startswith('15.'):
    print('TRY REBIND', flush=True)
    source = '#import <objc/runtime.h>\nstatic char gb_vertex_constants, gb_fragment_constants;\n' + file.read_text()
    for stage in ['Vertex', 'Fragment']:
        key = 'gb_' + stage.lower() + '_constants'
        bind = '      [encoder set' + stage + 'Buffer:(id<MTLBuffer>)body->buffer offset:body->offset atIndex:body->index];'
        offset = '      [encoder set' + stage + 'BufferOffset:body->offset atIndex:body->index];'
        assert bind in source and offset in source
        remember = '      if (body->index == SM50_BINDING_INDEX_CONSTANT_BUFFER)\n        objc_setAssociatedObject(encoder, &' + key + ', (id)body->buffer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);\n'
        update = '      if (body->index == SM50_BINDING_INDEX_CONSTANT_BUFFER) {\n        id<MTLBuffer> table = objc_getAssociatedObject(encoder, &' + key + ');\n        if (table) {\n          [encoder set' + stage + 'Buffer:table offset:body->offset atIndex:body->index];\n          break;\n        }\n      }\n'
        source = source.replace(bind, remember+bind, 1).replace(offset,update+offset,1)
    file.write_text(source)
    run()

"""Run variants of the window fixture, with no games, accounts or stores."""
from pathlib import Path
import os
import subprocess
import sys

if (sys.argv[1:] != ['--execute'] or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted'
        or os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('GAMEBRIDGE_SAFE_MODE')):
    sys.exit('Specify a temporary hosted runner.')

base = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
engine = os.environ['ENGINE']
provider = base / 'lab/runtimes' / engine
check = base / 'download/GameBridge Experimental.app/Contents/MacOS/gamebridge-check'
code = Path('GameBridge/EnginePrototype/wine-fex/d3d11-stress.c').read_text()
code = code.replace('const float background[]', 'float background[]').replace(
    'ID3D11DeviceContext_ClearRenderTargetView(context', 'background[0] = (5.0f + count) / 255.0f; ID3D11DeviceContext_ClearRenderTargetView(context'
).replace('DWORD hash =', 'if (map.pData) fprintf(stderr, "CORNER frame=%u rgba=%08lx pitch=%u\\n", frame, *(DWORD *)map.pData, map.RowPitch); DWORD hash =')
ring = code.replace('ID3D11Texture2D *readback = NULL;', 'ID3D11Texture2D *readback[SAMPLES] = {0};').replace(
    'CHECK(ID3D11Device_CreateTexture2D(device, &readback_desc, NULL, &readback));',
    'for (unsigned j=0; j<SAMPLES; ++j) CHECK(ID3D11Device_CreateTexture2D(device, &readback_desc, NULL, &readback[j]));'
).replace('back, readback, ready, signatures, count', 'back, readback[count], ready, signatures, count').replace(
    'RELEASE(ID3D11Texture2D, readback);', 'for (unsigned j=0; j<SAMPLES; ++j) RELEASE(ID3D11Texture2D, readback[j]);')
def resize(source, x, y):
    return source.replace('WIDTH = 320, HEIGHT = 180', f'WIDTH = {x}, HEIGHT = {y}')
cases = {'ring': ring, 'ring-aligned': resize(ring, 256, 192), 'ring-small': resize(ring, 64, 64),
         'single': code, 'ring-page': resize(ring, 32, 32),
         'ring-unbind': ring.replace('CHECK(check_scene(', 'ID3D11DeviceContext_OMSetRenderTargets(context, 0, NULL, NULL); CHECK(check_scene(')}
for bits in (['x86_64', 'i686'] if engine.startswith('wine-rosetta-') else ['x86_64']):
    for variant, contents in cases.items():
        name = bits + '-' + variant
        work = base / name
        work.mkdir()
        source = work / 'fixture.c'
        source.write_text(contents)
        program = work / (name + '.exe')
        subprocess.run([base / 'release/mingw/bin' / (bits+'-w64-mingw32-clang'),
                        '-O2', '-DGB_PRESENT_CHECK', source, '-ld3d11', '-ld3dcompiler',
                        '-ldxguid', '-luser32', '-o', program], cwd=work, check=True)
        data = base / 'data'
        old_logs = set((data / 'logs').glob('*.log'))
        print(name, flush=True)
        try:
            result = subprocess.run([check, 'run-exe', program, data, '--provider-root', provider, '--share-with', base / 'test.exe',
                                     '--renderer', 'dx11', '--allow-experimental', '--execute'],
                                    cwd=work, timeout=65, stdin=subprocess.DEVNULL)
            print(name, result.returncode, flush=True)
        except subprocess.TimeoutExpired:
            print(name, 'timeout', flush=True)
        for log in set((data / 'logs').glob('*.log')) - old_logs:
            with log.open('rb') as f:
                f.seek(max(0, log.stat().st_size-8192))
                print('\n'.join(f.read().decode(errors='replace').splitlines()[-14:]), flush=True)

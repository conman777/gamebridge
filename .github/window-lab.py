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
viewport = code.replace('ID3D11DeviceContext_DrawInstanced(context', '''
        viewport.Width = WIDTH * 0.75f;
        viewport.TopLeftX = (WIDTH / 16.0f) * count;
        ID3D11DeviceContext_RSSetViewports(context, 1, &viewport);
        ID3D11DeviceContext_DrawInstanced(context''')
zero = code.replace('elapsed = 0.25 * count;', 'elapsed = 1.0 + 0.25 * count;')
cases = {'viewport': viewport.replace('clock.x *', '0.25 *'),
         'first-nonzero': zero,
         'constant': code.replace('clock.x *', '1.0 *'),
         'reduced': viewport.replace('clock.x *', '0.25 *').replace('WIDTH = 320, HEIGHT = 180', 'WIDTH = 160, HEIGHT = 96')}
for bits in ['x86_64']:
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

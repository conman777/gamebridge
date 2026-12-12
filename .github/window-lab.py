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
cases = {
    'standard': code,
    'paced': code.replace('HRESULT hr = ID3D11DeviceContext_Map', 'Sleep(100); HRESULT hr = ID3D11DeviceContext_Map'),
    'flip': code.replace('DXGI_SWAP_EFFECT_DISCARD', 'DXGI_SWAP_EFFECT_FLIP_DISCARD'),
    'aligned': code.replace('WIDTH = 320, HEIGHT = 180', 'WIDTH = 256, HEIGHT = 192'),
    'immutable': code[:code.index('        D3D11_MAPPED_SUBRESOURCE mapped;')] + '''
        float uniform[4] = {(float)elapsed, 0, 0, 0};
        D3D11_SUBRESOURCE_DATA data = { .pSysMem = uniform };
        RELEASE(ID3D11Buffer, buffer);
        buffer = NULL;
        buffer_desc.Usage = D3D11_USAGE_IMMUTABLE;
        buffer_desc.CPUAccessFlags = 0;
        CHECK(ID3D11Device_CreateBuffer(device, &buffer_desc, &data, &buffer));
        ID3D11DeviceContext_VSSetConstantBuffers(context, 0, 1, &buffer);
''' + code[code.index('        ID3D11DeviceContext_OMSetRenderTargets'):],
}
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
        data = work / 'data'
        print(name, flush=True)
        try:
            result = subprocess.run([check, 'run-exe', program, data, '--provider-root', provider,
                                     '--renderer', 'dx11', '--allow-experimental', '--execute'],
                                    cwd=work, timeout=65, stdin=subprocess.DEVNULL)
            print(name, result.returncode, flush=True)
        except subprocess.TimeoutExpired:
            print(name, 'timeout', flush=True)
        for log in (data / 'logs').glob('*.log'):
            with log.open('rb') as f:
                f.seek(max(0, log.stat().st_size-8192))
                print('\n'.join(f.read().decode(errors='replace').splitlines()[-14:]), flush=True)

"""Collect development-only observations, separately from release validation."""
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys


def main():
    if (sys.argv[1:] != ['--execute'] or os.environ.get('GITHUB_ACTIONS') != 'true'
            or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted' or os.environ.get('GAMEBRIDGE_SAFE_MODE')):
        sys.exit('This experiment requires an isolated, explicitly selected GitHub-hosted runner.')
    root = Path(os.environ['RUNNER_TEMP']).resolve(strict=True) / 'trial'
    if root.is_symlink() or not root.is_dir():
        sys.exit('Missing temporary experiment directory.')
    tools = runpy.run_path(str(Path(__file__).resolve().parents[1] / 'GameBridge/Tools/compatibility-lab.py'))
    wine = root / 'Wine Staging.app/Contents/Resources/wine/bin/wine'
    legacy = ['present8-x86', 'present9-x86', 'present9']
    for case in legacy:
        bits = 32 if case.endswith('-x86') else 64
        cpu = 'i686' if bits == 32 else 'x86_64'
        api = '8' if case.startswith('present8') else '9'
        flags = ['-DGB_DX' + api, '-ld3d' + api, '-luser32']
        tools['CASES'][case] = (cpu, 'legacy-window.c', 'automatic', flags, f'PASS present dx{api} bits={bits} frames=4 pixels=24576')
        subprocess.run([root / 'mingw/bin' / (cpu + '-w64-mingw32-clang'), '-O2', '-Wall',
                        Path(__file__).with_name('legacy-window.c'), *flags, '-o', root / 'programs' / (case + '.exe')],
                       check=True, timeout=60)
    common = ['dx10', 'dx10-x86', 'readback11', 'readback11-x86', 'present11', 'present11-x86']
    variants = {
        'wined3d': ['wine-vulkan', 'wine-vulkan-x86'] + legacy + common,
        'wined3d-gl': legacy,
        'dxvk': ['dx8', 'dx9', 'dx9-x64'] + legacy + common,
        'vkd3d-proton': ['readback12', 'present12'],
    }
    observations = {'gameplayVerified': False, 'engines': {}}
    receipt = root / 'observations.json'
    for engine, cases in variants.items():
        results = observations['engines'][engine] = {}
        target = root / engine
        target.mkdir()
        # Isolate each renderer in a new prefix. Only compiled fixtures and
        # private copies of pinned DLLs are ever supplied to Wine.
        env = {k: os.environ[k] for k in ('HOME', 'TMPDIR', 'LANG') if k in os.environ}
        env.update(PATH='/usr/bin:/bin', WINEPREFIX=str(target / 'prefix'), WINEDEBUG='-all,err+module,err+vulkan',
                   WINESERVER=str(wine.with_name('wineserver')), WINELOADER=str(wine),
                   WINEDLLPATH=str(wine.parent.parent / 'lib/wine'), WINE_D3D_CONFIG='renderer=vulkan',
                   WINEDLLOVERRIDES='mscoree,mshtml=', MVK_CONFIG_LOG_LEVEL='1', ROSETTA_ADVERTISE_AVX='1')
        if engine == 'wined3d-gl':
            env['WINE_D3D_CONFIG'] = 'renderer=gl'
        subprocess.run([wine, 'wineboot', '-u'], stdin=subprocess.DEVNULL, cwd=target,
                       env=env, check=True, timeout=120)
        for case in cases:
            bits = 'i386' if tools['CASES'][case][0] == 'i686' else 'x86_64'
            work = target / case
            work.mkdir()
            program = shutil.copyfile(root / 'programs' / (case + '.exe'), work / (case + '.exe'))
            child = dict(env)
            if not engine.startswith('wined3d'):
                source = root / f'{engine}-v12.0-{bits}' / (bits + '-windows')
                dlls = ['dxgi', 'd3d11', 'd3d10core'] + (['d3d8', 'd3d9'] if engine == 'dxvk' else ['d3d12', 'd3d12core'])
                for name in dlls:
                    shutil.copyfile(source / (name + '.dll'), work / (name + '.dll'))
                child['WINEDLLOVERRIDES'] += ';' + ','.join(dlls) + '=n'
                child.update(DXVK_LOG_LEVEL='info', DXVK_LOG_PATH=str(work), VKD3D_DEBUG='warn')
            log = work / 'test.log'
            try:
                with log.open('xb') as out:
                    subprocess.run([wine, program], cwd=work, env=child, check=True, stdin=subprocess.DEVNULL,
                                   stdout=out, stderr=subprocess.STDOUT, timeout=45)
                tools['read_metrics'](case, log.read_text(errors='replace'))
                status = 'passed'
            except (subprocess.CalledProcessError, subprocess.TimeoutExpired, ValueError) as exc:
                status = type(exc).__name__
            results[case] = status
            print(engine, case, status, flush=True)
            for file in work.glob('*.log'):
                with file.open('rb') as stream:
                    stream.seek(max(file.stat().st_size - 4096, 0))
                    lines = stream.read().decode(errors='replace').splitlines()
                print('\n'.join(lines[-12:]), flush=True)
            receipt.write_text(json.dumps(observations, indent=2) + '\n')
    # A valid run needs an actual Vulkan device in both guest architectures.
    # Other APIs are measurements. The release workflow separately enforces
    # passing checks on every shipping provider.
    if any(observations['engines']['wined3d'][case] != 'passed' for case in ('wine-vulkan', 'wine-vulkan-x86')):
        sys.exit('Windows Vulkan device enumeration failed')


if __name__ == '__main__':
    main()

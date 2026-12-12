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
env = {k:os.environ[k] for k in ('HOME', 'TMPDIR', 'USER', 'LANG') if k in os.environ}
manifest = json.loads((provider/'provider.json').read_text())
env.update(manifest['environment'])
env.update({key:':'.join(str(provider / piece) for piece in values)
            for key, values in manifest['relativeEnvironment'].items()})
env.update(WINEPREFIX=str(prefix), PATH='/usr/bin:/bin:/usr/sbin:/sbin', WINEDEBUG='-all,err+module,warn+module',
           FEX_HOSTFEATURES='disableafp', FEX_VECTORTSOENABLED='0', FEX_MEMCPYSETTSOENABLED='0',
           FEX_HALFBARRIERTSOENABLED='1', FEX_X87REDUCEDPRECISION='1')
driver = base / 'moltenvk-v12.0-universal/libMoltenVK.dylib'
icd = base / 'test.json'
icd.write_text(json.dumps({'file_format_version': '1.0.0', 'ICD': {'library_path': str(driver), 'api_version': '1.4.0'}}))
rosetta = manifest['rosettaRequired']
if rosetta:
    for key in list(env):
        if key.startswith('FEX_'):
            del env[key]
    env['ROSETTA_ADVERTISE_AVX'] = '1'
else:
    env['VK_DRIVER_FILES'] = str(icd)
    env['WINE_VULKAN_ENABLE_PORTABILITY'] = '1'
env.update(MVK_CONFIG_LOG_LEVEL='1', VK_LOADER_DEBUG='error,warn',
           WINEDEBUG='-all,err+module,err+vulkan,err+wined3d,err+winediag,err+ddraw')
ddraw = ['ddraw-x86', 'ddraw'] if rosetta else ['ddraw']
three_d = ['present9', 'present9-x86', 'present8-x86'] if rosetta else ['present9']
for renderer, plots, config in (
        ('gdi', ddraw, {}),
        ('gl', three_d, {}),
        ('vulkan', ddraw + three_d, {'MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS':'0'}),
        ('vulkan', three_d, {'MVK_CONFIG_USE_MTLHEAP':'0', 'MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS':'0',
                             'MVK_CONFIG_DEFERRED_PIPELINES':'0'})):
    print('GRAPHICS', renderer, config, flush=True)
    child = dict(env, WINE_D3D_CONFIG='renderer=' + renderer, **config)
    for name in plots:
        fixture = base / (name + '.exe')
        print('TRY', name, renderer, flush=True)
        try:
            result = subprocess.run([provider/'wine/bin/wine', fixture], cwd=base,
                env=child, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=40)
            lines = result.stdout.decode(errors='replace').splitlines()
            print('Result', result.returncode, flush=True)
            print('\n'.join(lines[:5] + lines[5:][-8:]), flush=True)
            if b'GPU Hang' in result.stdout:
                break
        except subprocess.TimeoutExpired:
            print('Timed out', flush=True)
            break

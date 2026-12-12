from pathlib import Path
import json
import os
import subprocess
import sys

if (sys.argv[1:] != ['--execute'] or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted'
        or os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('GAMEBRIDGE_SAFE_MODE')):
    sys.exit('Specify a temporary hosted runner.')

base = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
provider = base / 'lab/runtimes/native-wine-fex-mullion'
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
env.update(VK_DRIVER_FILES=str(icd), WINE_D3D_CONFIG='renderer=vulkan', MVK_CONFIG_LOG_LEVEL='2',
           VK_LOADER_DEBUG='error,warn', WINEDEBUG='-all,err+module,err+vulkan,err+wined3d')
for portability in ['1', '0']:
    env['WINE_VULKAN_ENABLE_PORTABILITY'] = portability
    for name in ('wine-vulkan', 'dx9-x64', 'present9'):
        fixture = (base if name == 'present9' else fixtures) / (name + '.exe')
        print('NATIVE', name, portability, flush=True)
        try:
            result = subprocess.run([provider/'wine/bin/wine', fixture], cwd=base,
                env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=45)
            lines = result.stdout.decode(errors='replace').splitlines()
            print('Result', result.returncode, flush=True)
            print('\n'.join(lines[:9] + lines[9:][-14:]), flush=True)
        except subprocess.TimeoutExpired:
            print('Timed out', flush=True)

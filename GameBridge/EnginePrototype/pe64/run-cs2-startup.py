"""Bounded real-CS2 startup diagnostics in the task-owned game clone."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import time

parser = argparse.ArgumentParser()
parser.add_argument('--profile', choices=['debug', 'release'], default='debug')
parser.add_argument('--cpu', choices=['jit', 'iced'], default='jit')
parser.add_argument('--timeout', type=int, default=20)
parser.add_argument('--max-api', type=int, default=10000)
parser.add_argument('--trace-string', action='store_true', help='Enable bounded CS2 string-search CPU diagnostics')
parser.add_argument('--no-chain', action='store_true', help='Compare JIT execution without direct block chaining')
parser.add_argument('--static-tls', action='store_true', help='Enable the tested experimental DLL static TLS implementation')
parser.add_argument('--gui', action='store_true', help='Show this exact engine/game in a window, under the same wall-clock deadline; the API cap only applies to headless runs')
args = parser.parse_args()
if not 1 <= args.timeout <= 60 or not 1 <= args.max_api <= 100000:
    parser.error('Diagnostic limits exceeded')
workspace = Path(__file__).resolve().parents[3]
lab = workspace / 'work/gamebridge-pe-lab'
startup = lab / 'cs2-startup'
clone = json.loads((startup / 'clone.json').read_text())
game = Path(clone['destination'])
exe = game / 'game/bin/win64/cs2.exe'
original = Path(clone['source']) / 'game/bin/win64/cs2.exe'
bottle = startup / 'bottle'
assert exe.is_relative_to(bottle / 'drive_c')
def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()
assert sha(exe) == sha(original), 'Game executable differs from the installed original'
run = startup / 'runs' / datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%S.%fZ')
run.mkdir(parents=True)
engine = run / 'wie'
shutil.copy2(lab / 'target' / args.profile / 'wie', engine)
metal_bridge = run / 'libgamebridge_metal.dylib'
shutil.copy2(lab / 'metal-shaders/results/libgamebridge_metal.dylib', metal_bridge)
env = {k: v for k, v in os.environ.items() if not k.startswith(('WIE_', 'WINE', 'DXVK_', 'DXMT_'))}
settings = {'WIE_ROOT': str(bottle), 'WIE_CPU': args.cpu, 'WIE_MPROTECT': '0',
            'WIE_D3D11_EXPERIMENTAL': '1', 'WIE_FILE_MAPPING_DIAGNOSTICS': '1', 'WIE_RUNTIME_PROFILE': '1', 'WIE_API_TRACE': '1',
            'RUST_LOG': 'warn,wie=debug,wie_runtime=debug,wie_winapi=debug'}
if args.trace_string:
    settings['WIE_CS2_STRING_TRACE'] = '1'
if args.no_chain:
    settings['WIE_JIT_CHAIN'] = '0'
if args.static_tls:
    settings['WIE_STATIC_TLS_EXPERIMENTAL'] = '1'
env.update(settings)
command = [str(engine), 'run', str(exe), '--root', str(bottle), '--max-api', str(args.max_api)]
if args.gui:
    command.append('--gui')
record = {'command': command, 'environment': settings, 'cpu': args.cpu, 'profile': args.profile,
          'gui_requested': args.gui,
          'engine_sha256': sha(engine), 'game_exe_sha256': sha(exe),
          'metal_bridge_sha256': sha(metal_bridge),
          'complete': False, 'game_interface_verified': False}
(run / 'result.json').write_text(json.dumps(record, indent=2) + '\n')
started = time.monotonic()
with (run / 'startup.log').open('w') as output:
    process = subprocess.Popen(command, env=env, cwd=game / 'game', stdin=subprocess.DEVNULL,
                               stdout=output, stderr=subprocess.STDOUT)
    try:
        code = process.wait(timeout=args.timeout)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
        code = 'timeout'
record.update(complete=True, returncode=code, seconds=round(time.monotonic() - started, 3),
              original_exe_unchanged=sha(original) == record['game_exe_sha256'])
(run / 'result.json').write_text(json.dumps(record, indent=2) + '\n')
(startup / 'latest-run.json').write_text(json.dumps({'path': str(run / 'result.json')}, indent=2) + '\n')
print('Diagnostic exit:', code)
print('Result:', run / 'result.json')
lines = (run / 'startup.log').read_text().splitlines()
interesting = [line for line in lines if any(term in line for term in ('Error:', 'DLL load rejected', 'unsupported API', 'game interface', 'termination='))]
print('\n'.join(interesting[-12:]))

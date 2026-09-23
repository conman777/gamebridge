"""Run only authored DLL lifecycle controls on both CPU engines; never starts CS2."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import subprocess

source = Path(__file__).resolve().parent
workspace = source.parents[2]
lab = workspace / 'work/gamebridge-pe-lab'
parser = argparse.ArgumentParser()
parser.add_argument('--profile', choices=['debug', 'release'], default='debug')
args = parser.parse_args()
output = lab / 'results' / ('dll-lifecycle-' + datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%S.%fZ'))
inputs = output / 'inputs'
inputs.mkdir(parents=True)
files = [lab / 'target' / args.profile / 'wie', lab / 'fixtures/dll_lifecycle.exe',
         *sorted((lab / 'fixtures').glob('dll_lifecycle_*.dll'))]
hashes = {}
for path in files:
    data = path.read_bytes()
    (inputs / path.name).write_bytes(data)
    (inputs / path.name).chmod(0o755 if path.name == 'wie' else 0o644)
    hashes[path.name] = hashlib.sha256(data).hexdigest()
(output / 'engine.patch').write_bytes(subprocess.check_output(['git', 'diff'], cwd=lab / 'wie'))
results = []
for cpu in ['jit', 'iced']:
    bottle = output / cpu / 'bottle'
    install = bottle / 'drive_c/Program Files/DllLifecycle'
    install.mkdir(parents=True)
    for path in inputs.iterdir():
        if path.name != 'wie': (install / path.name).write_bytes(path.read_bytes())
    env = {key: value for key, value in os.environ.items() if not key.startswith('WIE_')}
    env.update(WIE_CPU=cpu, WIE_MPROTECT='0', WIE_ROOT=str(bottle), RUST_LOG='warn')
    command = [str(inputs / 'wie'), 'run', '--max-api', '2000', '--root', str(bottle), str(install / 'dll_lifecycle.exe')]
    try:
        run = subprocess.run(command, cwd=lab, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30)
        text, code = run.stdout, run.returncode
    except subprocess.TimeoutExpired as error:
        text = error.stdout or b''
        if isinstance(text, bytes): text = text.decode(errors='replace')
        code = None
    (output / (cpu + '.log')).write_text(text)
    passed = code == 0 and 'GAMEBRIDGE_DLL_LIFECYCLE_OK' in text
    results.append(dict(cpu=cpu, command=command, exit_code=code, passed=passed))
record = dict(scope='authored DLL lifecycle only', profile=args.profile, input_sha256=hashes, results=results,
              passed=all(row['passed'] for row in results), steam_or_cs2_launched=False)
(output / 'results.json').write_text(json.dumps(record, indent=2) + '\n')
print(json.dumps(dict(output=str(output), results=results, passed=record['passed']), indent=2))
raise SystemExit(0 if record['passed'] else 1)

"""Inspect only a freshly installed engine on a temporary hosted test machine."""
from pathlib import Path
import hashlib
import os
import sys
import json
import subprocess
import time

if (sys.argv[1:] != ['--execute'] or os.getenv('RUNNER_ENVIRONMENT') != 'github-hosted' or
        os.getenv('GITHUB_ACTIONS') != 'true' or os.getenv('GAMEBRIDGE_SAFE_MODE')):
    sys.exit('An isolated hosted runner is required')
root = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
base = root/'lab'
engine = base/'runtimes/wine-rosetta-mullion'
check = root/'download/GameBridge Experimental.app/Contents/MacOS/gamebridge-check'
manifest = json.loads((engine/'provider.json').read_text())
inventory = {row['path']:row['sha256'] for row in manifest['components']}
watched = {row['sourcePath'] for row in manifest['prefixComponents']}
assert len(watched) == 10 and not any((engine/key).is_symlink() for key in watched)
originals = {key:(engine/key).read_bytes() for key in sorted(watched)}
seen = {}
start = time.monotonic()
for key, data in originals.items():
    assert hashlib.sha256(data).hexdigest() == inventory[key]
    file = engine/key
    if os.environ['MODE'] == 'readonly':
        file.chmod(file.stat().st_mode & ~0o222)
    print('BASE', key, file.stat().st_ino, file.stat().st_nlink, oct(file.stat().st_mode), len(data),flush=True)
    seen[key] = inventory[key]

def snapshot():
    for key, data in originals.items():
        file = engine/key
        now = file.read_bytes()
        digest = hashlib.sha256(now).hexdigest()
        if seen[key] == digest:
            continue
        seen[key] = digest
        stat = file.stat()
        print('CHANGED', round(time.monotonic()-start), key, digest, stat.st_ino, stat.st_nlink, len(now),flush=True)
        ranges = []
        for i in range(0,min(len(data),len(now)),4096):
            before,after = data[i:i+4096], now[i:i+4096]
            if before != after:
                first = next((j for j,(a,b) in enumerate(zip(before,after)) if a!=b),len(before))
                ranges.append((hex(i+first),sum(a!=b for a,b in zip(before,after)),after.count(0)))
        print('DIFFERENCES', len(ranges),ranges[:12],flush=True)

with subprocess.Popen([check,'check-engine',base,'--provider-root',engine,'--execute','--allow-experimental']) as child:
    while child.poll() is None:
        logs = list(Path(os.environ.get('TMPDIR','/tmp')).glob('GameBridgeCheck-*/logs/*.log'))
        current = sorted(set(p.name.split('-',1)[1].rsplit('-',1)[0] for p in logs))
        if current != seen.get('log'):
            print('STEPS',round(time.monotonic()-start),current,flush=True)
            seen['log'] = current
            snapshot()
        time.sleep(1)
    print('RESULT',child.returncode,flush=True)
snapshot()
for key,digest in inventory.items():
    if hashlib.sha256((engine/key).read_bytes()).hexdigest()!=digest:
        print('FINAL MISMATCH',key,flush=True)
sys.exit(child.returncode)

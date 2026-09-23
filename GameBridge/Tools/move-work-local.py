"""One-time, same-volume relocation of this project's generated working data.

Uses rename only (never copy/delete), retaining existing paths through symlinks.
Does not inspect Steam account files. Metadata totals and known development/game
artifacts verify that the move preserved the local tree.
"""
from datetime import datetime, timezone
import argparse
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument('--apply', action='store_true')
parser.add_argument('--preserve-cloud-only', action='store_true',
                    help='Keep unavailable iCloud files in a recovery folder; move all resident data')
args = parser.parse_args()
workspace = Path(__file__).absolute().parents[2]
destination = Path('/Users/conordart/Library/Application Support/GameBridge/Development/2026-09-06-cs2')
receipt_path = workspace / 'GameBridge/local-storage-migration.json'
recovery = workspace / 'icloud-recovery'
pairs = [(workspace / 'work', destination / 'work'),
         (workspace / 'GameBridge/.build', destination / 'swift-build')]

def identity(path):
    value = path.stat()
    return {'device': value.st_dev, 'inode': value.st_ino}

def inventory(root):
    result = {'files': 0, 'directories': 0, 'symlinks': 0,
              'logical_bytes': 0, 'allocated_bytes': 0, 'dataless_files': 0}
    todo = [root]
    while todo:
        with os.scandir(todo.pop()) as entries:
            for entry in entries:
                info = entry.stat(follow_symlinks=False)
                if stat.S_ISLNK(info.st_mode):
                    result['symlinks'] += 1
                elif stat.S_ISDIR(info.st_mode):
                    result['directories'] += 1
                    todo.append(entry.path)
                elif stat.S_ISREG(info.st_mode):
                    result['files'] += 1
                    result['logical_bytes'] += info.st_size
                    result['allocated_bytes'] += info.st_blocks * 512
                    result['dataless_files'] += bool(getattr(info, 'st_flags', 0) & 0x40000000)
    return result

def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        while block := stream.read(1024 * 1024):
            value.update(block)
    return value.hexdigest()

cloud_only = []
for directory, dirs, files in os.walk(workspace / 'work', followlinks=False):
    for name in files:
        path = Path(directory) / name
        info = path.lstat()
        if stat.S_ISREG(info.st_mode) and info.st_flags & 0x40000000:
            cloud_only.append({'relative': str(path.relative_to(workspace / 'work')),
                               'bytes': info.st_size, 'inode': info.st_ino})
if cloud_only and not args.preserve_cloud_only:
    raise SystemExit(f'{len(cloud_only)} cloud-only files need materialization or explicit preservation')
if cloud_only and recovery.exists():
    raise SystemExit('Recovery directory already exists; refusing to overwrite it')
preserved_cloud = []
if not cloud_only and (recovery / 'pending-files.json').exists():
    preserved_cloud = json.loads((recovery / 'pending-files.json').read_text())
    for row in preserved_cloud:
        old = workspace / 'work' / row['relative']
        saved = recovery / 'work' / row['relative']
        assert old.is_symlink() and old.resolve() == saved
        row['placeholder_present'] = saved.exists()
        if saved.exists():
            assert saved.lstat().st_ino == row['inode']

if any(source.is_symlink() for source, _ in pairs):
    raise SystemExit('A source is already a link; inspect the existing receipt before rerunning.')
if any(target.exists() or target.is_symlink() for _, target in pairs):
    raise SystemExit('Destination already exists; refusing to overwrite it.')
assert workspace / 'work/gamebridge-pe-lab' != destination / 'work/gamebridge-pe-lab'
nearest = destination
while not nearest.exists():
    nearest = nearest.parent
for source, _ in pairs:
    assert identity(source)['device'] == identity(nearest)['device'], 'A same-volume rename is required'
record = {'started_utc': datetime.now(timezone.utc).isoformat(),
          'method': 'same-volume rename, followed by compatibility symlink',
          'source_workspace': str(workspace), 'local_root': str(destination),
          'complete': False, 'directories': [],
          'cloud_recovery': {'directory': str(recovery), 'files': len(cloud_only + preserved_cloud),
                             'bytes': sum(row['bytes'] for row in cloud_only + preserved_cloud),
                             'unverified_placeholders': sum(not row.get('placeholder_present', True) for row in preserved_cloud)}}
for source, target in pairs:
    info = inventory(source)
    if info['dataless_files'] and not args.preserve_cloud_only:
        raise SystemExit(f'{source.name}: {info["dataless_files"]} cloud-only files; materialization needed before moving')
    record['directories'].append({'source': str(source), 'destination': str(target),
                                 'before_identity': identity(source), 'before': info})
known = [
    'gamebridge-pe-lab/target/debug/wie',
    'gamebridge-pe-lab/metal-shaders/results/libgamebridge_metal.dylib',
    'gamebridge-pe-lab/wie/crates/wie-cpu/src/jit/mod.rs',
    'gamebridge-pe-lab/cs2-startup/bottle/drive_c/GameBridge/CS2/game/bin/win64/cs2.exe',
    'gamebridge-data/prefixes/steam/drive_c/Program Files (x86)/Steam/steamapps/common/Counter-Strike Global Offensive/game/bin/win64/cs2.exe',
]
record['artifact_sha256'] = {name: digest(workspace / 'work' / name) for name in known}
print(json.dumps(record, indent=2), flush=True)
if not args.apply:
    raise SystemExit(0)
if cloud_only:
    recovery.mkdir()
    (recovery / 'pending-files.json').write_text(json.dumps(cloud_only, indent=2) + '\n')
    (recovery / 'README.txt').write_text(
        'These files could not be downloaded: macOS returned Need authenticator and Finder reported iCloud syncing paused.\n'
        'The large project folders were moved to local Application Support. These small cloud-only originals remain here to prevent data loss.\n'
        'Do not delete this folder until all files are downloaded and restored to the local work directory.\n')
    for row in cloud_only:
        source = workspace / 'work' / row['relative']
        target = recovery / 'work' / row['relative']
        target.parent.mkdir(parents=True, exist_ok=True)
        os.rename(source, target)
        try:
            source.symlink_to(target)
        except BaseException:
            os.rename(target, source)
            raise
        assert target.lstat().st_ino == row['inode']
    for row, (source, _) in zip(record['directories'], pairs):
        row['before_cloud_preservation'] = row['before']
        row['before'] = inventory(source)
        assert row['before']['dataless_files'] == 0
destination.mkdir(parents=True, exist_ok=True)
source_link = destination / 'GameBridge'
if source_link.is_symlink():
    assert source_link.resolve() == workspace / 'GameBridge'
else:
    assert not source_link.exists()
    source_link.symlink_to(workspace / 'GameBridge', target_is_directory=True)
receipt_path.write_text(json.dumps(record, indent=2) + '\n')
for row, (source, target) in zip(record['directories'], pairs):
    temporary_link = source.with_name(source.name + '-local-migration-link')
    assert not temporary_link.exists() and not temporary_link.is_symlink()
    temporary_link.symlink_to(target, target_is_directory=True)
    try:
        subprocess.run(['/private/tmp/gamebridge-coordinated-move', str(source), str(target)], check=True)
    except BaseException:
        temporary_link.unlink()
        raise
    try:
        os.replace(temporary_link, source)
    except BaseException:
        os.rename(target, source)
        temporary_link.unlink()
        raise
    row['after_identity'] = identity(target)
    row['after'] = inventory(target)
    row['link_bytes'] = source.lstat().st_size
    assert row['before_identity'] == row['after_identity'], 'Directory identity changed'
    assert row['before'] == row['after'], 'Directory contents changed during the move'
    assert source.is_symlink() and source.resolve() == target
    row['verified'] = True
    receipt_path.write_text(json.dumps(record, indent=2) + '\n')
for name, expected in record['artifact_sha256'].items():
    assert digest(destination / 'work' / name) == expected, 'Artifact changed: ' + name
record.update(complete=True, finished_utc=datetime.now(timezone.utc).isoformat())
receipt_path.write_text(json.dumps(record, indent=2) + '\n')
(destination / 'migration-receipt.json').write_text(json.dumps(record, indent=2) + '\n')
print('Verified local relocation:', destination, flush=True)

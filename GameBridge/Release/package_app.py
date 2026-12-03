#!/usr/bin/env python3
"""Package only the GUI, CLI and declared resources; never launch executables."""
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import sys
import tempfile
import uuid
import zipfile

from generate_icon import create_icon
from release_common import ReleaseError, contained_file, regular_files, sha256, write_json


def plain_destination(path):
    path = Path(os.path.abspath(path))
    for ancestor in [path, *path.parents]:
        if ancestor.is_symlink() and str(ancestor) not in ('/tmp', '/var'):
            raise ReleaseError(f'Output/cache directory cannot traverse a symlink: {ancestor}')
    return path


def check_paths(project, scratch, output):
    project = Path(project).resolve(strict=True)
    scratch, output = plain_destination(scratch), plain_destination(output)
    for path in (scratch, output):
        for forbidden in (project / '.build', project.parent / 'work'):
            if path == forbidden or forbidden in path.parents:
                raise ReleaseError('The existing .build/work locations are not packaging destinations')
    if scratch == output or scratch in output.parents or output in scratch.parents:
        raise ReleaseError('Scratch and artifact directories must be separate')


def bundle(project, binaries, app, mode):
    project, binaries, app = Path(project), Path(binaries), Path(app)
    if app.exists() or app.is_symlink():
        raise ReleaseError('Bundle destination already exists; use a new staging directory')
    resources = app / 'Contents/Resources'
    executables = app / 'Contents/MacOS'
    resources.mkdir(parents=True)
    executables.mkdir()
    for name in ('GameBridge', 'gamebridge-check'):
        source = contained_file(binaries, name)
        shutil.copyfile(source, executables / name)
        (executables / name).chmod(0o755)
    shutil.copyfile(project / 'Info.plist', app / 'Contents/Info.plist')
    create_icon(resources / 'GameBridge.icns')
    inventory = json.loads((project / 'Release/distribution-inventory.json').read_text())
    notices = resources / 'Notices'
    notices.mkdir()
    for item in inventory['noticeCopies']:
        source = contained_file(project, item['source'])
        destination = item['destination']
        if '/' in destination or '\\' in destination or destination in ('', '.', '..'):
            raise ReleaseError('Notice destination must be a plain filename')
        shutil.copyfile(source, notices / destination)
        item['sha256'] = sha256(source)
    shutil.copyfile(project / 'Release/THIRD-PARTY-NOTICES.md', resources / 'THIRD-PARTY-NOTICES.md')
    write_json(resources / 'distribution-inventory.json', inventory)
    write_json(resources / 'build-configuration.json', {'schemaVersion': 1, 'mode': mode, 'architecture': 'arm64'})
    if mode == 'development':
        root = project.parent.resolve()
        data = root / 'work/gamebridge-data'
        lab = root / 'work/gamebridge-metal-lab'
        wine = lab / 'runtime/Wine Metal Lab.app/Contents/Resources/wine/bin/wine'
        if wine.is_file() and data.is_dir():
            (resources / 'Development.plist').write_bytes(plistlib.dumps({
                'dataDirectory': str(data), 'wineExecutable': str(wine),
                'shaderCache': str(lab / 'cs2-shader-cache')}))


def app_manifest(app):
    app = Path(app).resolve(strict=True)
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    configuration = json.loads((app / 'Contents/Resources/build-configuration.json').read_text())
    return {'schemaVersion': 1, 'kind': 'gamebridge-application',
            'bundleIdentifier': info['CFBundleIdentifier'], 'version': info['CFBundleShortVersionString'],
            'build': info['CFBundleVersion'], 'mode': configuration['mode'],
            'architecture': configuration['architecture'],
            'files': [{'path': file.relative_to(app).as_posix(), 'sha256': sha256(file),
                       'executable': bool(file.stat().st_mode & 0o111)} for file in regular_files(app)]}


def archive(app, destination):
    app, destination = Path(app).resolve(strict=True), Path(destination)
    if destination.exists() or destination.is_symlink():
        raise ReleaseError('Archive destination already exists')
    manifest_path = destination.parent / 'GameBridge.manifest.json'
    if manifest_path.exists():
        raise ReleaseError('Companion manifest destination already exists')
    write_json(manifest_path, app_manifest(app))
    epoch = max(315532800, int(os.environ.get('SOURCE_DATE_EPOCH', '315532800')))
    timestamp = datetime.fromtimestamp(epoch, timezone.utc).timetuple()[:6]
    with zipfile.ZipFile(destination, 'x', compression=zipfile.ZIP_DEFLATED, compresslevel=9) as output:
        for file in [*regular_files(app), manifest_path]:
            if file == manifest_path:
                name = 'GameBridge.manifest.json'
            else:
                name = 'GameBridge.app/' + file.relative_to(app).as_posix()
            info = zipfile.ZipInfo(name, date_time=timestamp)
            info.create_system = 3
            info.external_attr = (stat.S_IFREG | (0o755 if file.stat().st_mode & 0o111 else 0o644)) << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            output.writestr(info, file.read_bytes())


def publish(app, archive_path, output):
    output = plain_destination(output)
    output.mkdir(parents=True, exist_ok=True)
    sources = [Path(app), Path(archive_path), Path(archive_path).parent / 'GameBridge.manifest.json']
    if not all(source.exists() and not source.is_symlink() for source in sources):
        raise ReleaseError('The complete staged app/archive/manifest is required')
    # Candidates live on the destination volume. Keep previous output if promotion fails.
    stage = Path(tempfile.mkdtemp(prefix='.promote-', dir=output))
    backup = output / ('.previous-' + uuid.uuid4().hex)
    backup.mkdir()
    promoted, previous = [], []
    try:
        for source in sources:
            candidate = stage / source.name
            if source.is_dir(): shutil.copytree(source, candidate)
            else: shutil.copyfile(source, candidate)
        for source in sources:
            destination = output / source.name
            if destination.exists() or destination.is_symlink():
                if destination.is_symlink():
                    raise ReleaseError(f'Existing artifact is a symlink: {destination.name}')
                destination.rename(backup / source.name)
                previous.append(source.name)
            (stage / source.name).rename(destination)
            promoted.append(source.name)
    except Exception:
        try:
            for name in reversed(promoted):
                path = output / name
                if path.is_dir(): shutil.rmtree(path)
                else: path.unlink()
            for name in previous:
                (backup / name).rename(output / name)
        except OSError as error:
            raise ReleaseError(f'Promotion rollback incomplete; previous artifacts retained at {backup}') from error
        raise
    else:
        shutil.rmtree(backup)
    finally:
        shutil.rmtree(stage, ignore_errors=True)
        if backup.exists() and not any(backup.iterdir()): backup.rmdir()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    check = commands.add_parser('check-paths')
    for name in ('project', 'scratch', 'output'): check.add_argument('--' + name, type=Path, required=True)
    package = commands.add_parser('bundle')
    for name in ('project', 'binaries', 'app'): package.add_argument('--' + name, type=Path, required=True)
    package.add_argument('--mode', choices=('release', 'development'), required=True)
    zipped = commands.add_parser('archive')
    zipped.add_argument('--app', type=Path, required=True)
    zipped.add_argument('--archive', type=Path, required=True)
    promoted = commands.add_parser('publish')
    for name in ('app', 'archive', 'output'): promoted.add_argument('--' + name, type=Path, required=True)
    args = parser.parse_args()
    if args.command == 'check-paths': check_paths(args.project, args.scratch, args.output)
    elif args.command == 'bundle': bundle(args.project, args.binaries, args.app, args.mode)
    elif args.command == 'archive': archive(args.app, args.archive)
    else: publish(args.app, args.archive, args.output)


if __name__ == '__main__':
    try: main()
    except (ReleaseError, OSError, ValueError, KeyError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)

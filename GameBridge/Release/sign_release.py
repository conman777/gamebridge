#!/usr/bin/env python3
"""Plan Developer ID signing/notarization; explicit --execute runs that exact work.

No publication and no app/runtime/Steam/game launch is implemented here. The
original app is preserved; signing produces a separate staged candidate.
"""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from package_app import archive, plain_destination, publish
from release_common import ReleaseError
from validate_artifact import validate


def signing_paths(app, output):
    app = Path(app).resolve(strict=False)
    output = plain_destination(output).resolve(strict=False)
    candidate = (output / 'GameBridge.app').resolve(strict=False)
    if output == app or app in output.parents:
        raise ReleaseError('Signing output cannot be inside the input app')
    if candidate == app or candidate in app.parents:
        raise ReleaseError('Signing output app cannot contain or replace the input app')
    return app, output


def plan(app, identity, output, profile=None):
    app, output = signing_paths(app, output)
    validate(app, 'release')
    if not identity.strip() or identity.startswith('-') or any(ord(character) < 32 for character in identity):
        raise ReleaseError('Supply a real Developer ID Application identity; ad-hoc signing is not distribution signing')
    if profile is not None and (not profile.strip() or profile.startswith('-') or any(ord(character) < 32 for character in profile)):
        raise ReleaseError('Notary Keychain profile must be a nonempty ordinary name')
    commands = [
        ['/usr/bin/codesign', '--force', '--sign', identity, '--timestamp', '--options', 'runtime', '<staged-app>/Contents/MacOS/gamebridge-check'],
        ['/usr/bin/codesign', '--force', '--sign', identity, '--timestamp', '--options', 'runtime', '<staged-app>'],
        ['/usr/bin/codesign', '--verify', '--strict', '<staged-app>/Contents/MacOS/gamebridge-check'],
        ['/usr/bin/codesign', '--verify', '--strict', '<staged-app>']]
    if profile:
        commands.extend([
            ['/usr/bin/xcrun', 'notarytool', 'submit', '<staged-archive>', '--keychain-profile', profile, '--wait', '--output-format', 'json'],
            ['/usr/bin/xcrun', 'stapler', 'staple', '<staged-app>'],
            ['/usr/bin/xcrun', 'stapler', 'validate', '<staged-app>'],
            ['/usr/sbin/spctl', '--assess', '--type', 'execute', '--verbose=2', '<staged-app>']])
    return {'operation': 'sign-and-notarize' if profile else 'sign', 'input': str(app),
            'output': str(output), 'commands': commands, 'publishes': False, 'launchesApp': False}


def copy_without_xattrs(source, destination):
    shutil.copyfile(source, destination)
    Path(destination).chmod(Path(source).stat().st_mode & 0o777)
    return destination


def execute(app, output, specification):
    # Recheck canonical paths before mkdir/copy, including direct API callers.
    app, output = signing_paths(app, output)
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.sign-', dir=output) as directory:
        stage = Path(directory)
        staged_app, staged_archive = stage / 'GameBridge.app', stage / 'GameBridge.zip'
        shutil.copytree(app, staged_app, copy_function=copy_without_xattrs)
        # Re-signing invalidates an earlier notarization ticket (stapler(1)).
        ticket = staged_app / 'Contents/CodeResources'
        if ticket.exists(): ticket.unlink()
        replacements = {'<staged-app>': str(staged_app), '<staged-archive>': str(staged_archive)}
        commands = [[next((arg.replace(key, value) for key, value in replacements.items() if key in arg), arg)
                     for arg in command] for command in specification['commands']]
        for command in commands[:4]: subprocess.run(command, check=True, timeout=120)
        archive(staged_app, staged_archive)
        if specification['operation'] == 'sign-and-notarize':
            submission = subprocess.check_output(commands[4], timeout=3600)
            receipt = json.loads(submission)
            if receipt.get('status') != 'Accepted':
                raise ReleaseError(f"Notarization was not accepted (submission {receipt.get('id', 'unknown')})")
            for command in commands[5:]: subprocess.run(command, check=True, timeout=180)
            staged_archive.unlink()
            (stage / 'GameBridge.manifest.json').unlink()
            archive(staged_app, staged_archive)
        validate(staged_app, 'release', stage / 'GameBridge.manifest.json')
        publish(staged_app, staged_archive, output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--identity', required=True, help='Developer ID Application identity name/hash')
    parser.add_argument('--notary-profile', help='Existing notarytool Keychain profile; no passwords in arguments')
    parser.add_argument('--execute', action='store_true', help='Explicitly sign, contact Apple if requested, staple and write candidate output')
    args = parser.parse_args()
    specification = plan(args.app, args.identity, args.output, args.notary_profile)
    if args.execute: execute(args.app, args.output, specification)
    print(json.dumps(dict(specification, executed=args.execute), sort_keys=True))


if __name__ == '__main__':
    try: main()
    except (ReleaseError, OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)

#!/usr/bin/env python3
"""Prepare/sign/verify app updates. Never replace an app, extract or publish files."""
import argparse
from datetime import datetime, timedelta, timezone
import hashlib
import json
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
from urllib.parse import urlparse
import zipfile

from package_app import app_manifest
from release_common import ReleaseError, iso_date, relative_path, sha256, write_json
from update_metadata import sign, verify
from validate_artifact import validate


BUNDLE_ID = 'org.gamebridge.GameBridge'
MAX_ARCHIVE_BYTES = 1024 * 1024 * 1024
MAX_FILE_BYTES = 512 * 1024 * 1024
MAX_METADATA_BYTES = 16 * 1024 * 1024
REQUIRED_FILES = {'Contents/Info.plist', 'Contents/MacOS/GameBridge',
                  'Contents/MacOS/gamebridge-check', 'Contents/Resources/GameBridge.icns',
                  'Contents/Resources/build-configuration.json',
                  'Contents/Resources/distribution-inventory.json',
                  'Contents/Resources/THIRD-PARTY-NOTICES.md'}


def digest_valid(value):
    return isinstance(value, str) and re.fullmatch(r'[0-9a-f]{64}', value) is not None


def numeric(value, pattern, label):
    if not isinstance(value, str) or re.fullmatch(pattern, value) is None:
        raise ReleaseError('Invalid application ' + label)
    return value


def validate_bundle_manifest(manifest):
    expected = {'schemaVersion', 'kind', 'bundleIdentifier', 'version', 'build', 'mode', 'architecture', 'files'}
    if not isinstance(manifest, dict) or set(manifest) != expected:
        raise ReleaseError('Unexpected application manifest fields')
    if (type(manifest['schemaVersion']) is not int or manifest['schemaVersion'] != 1
            or manifest['kind'] != 'gamebridge-application' or manifest['bundleIdentifier'] != BUNDLE_ID
            or manifest['mode'] != 'release' or manifest['architecture'] != 'arm64'):
        raise ReleaseError('Unexpected application manifest identity, mode or architecture')
    numeric(manifest['version'], r'[0-9]+\.[0-9]+\.[0-9]+', 'version')
    numeric(manifest['build'], r'[0-9]+', 'build')
    files = manifest['files']
    if not isinstance(files, list) or not files or len(files) > 100000:
        raise ReleaseError('Application manifest requires a bounded file inventory')
    names = set()
    for item in files:
        if not isinstance(item, dict) or set(item) != {'path', 'sha256', 'executable'}:
            raise ReleaseError('Unexpected application file inventory fields')
        path = item['path']
        relative_path(path)
        if path in names or not digest_valid(item['sha256']) or type(item['executable']) is not bool:
            raise ReleaseError('Duplicate application file or invalid checksum/mode')
        if (path not in REQUIRED_FILES and path != 'Contents/CodeResources'
                and not path.startswith('Contents/_CodeSignature/')
                and not path.startswith('Contents/Resources/Notices/')):
            raise ReleaseError('Undeclared application resource in update manifest')
        if item['executable'] != (path in ('Contents/MacOS/GameBridge', 'Contents/MacOS/gamebridge-check')):
            raise ReleaseError('Unexpected executable in application update')
        names.add(path)
    if not REQUIRED_FILES.issubset(names):
        raise ReleaseError('Application update manifest is missing required files')
    return manifest


def verify_payload(value, now=None):
    expected = {'schemaVersion', 'kind', 'issuedAt', 'expiresAt', 'bundleIdentifier',
                'version', 'build', 'architecture', 'minOS', 'bundleManifest', 'archiveURL', 'archiveSHA256'}
    if not isinstance(value, dict) or set(value) != expected:
        raise ReleaseError('Unexpected application update fields')
    if (type(value['schemaVersion']) is not int or value['schemaVersion'] != 1
            or value['kind'] != 'application' or value['bundleIdentifier'] != BUNDLE_ID
            or value['architecture'] != 'arm64'):
        raise ReleaseError('Unexpected application update identity or architecture')
    manifest = validate_bundle_manifest(value['bundleManifest'])
    for field in ('bundleIdentifier', 'version', 'build', 'architecture'):
        if value[field] != manifest[field]:
            raise ReleaseError('Application update and bundle manifest disagree: ' + field)
    numeric(value['minOS'], r'[0-9]+(?:\.[0-9]+){0,2}', 'minimum OS')
    url = value['archiveURL']
    if not isinstance(url, str) or any(ord(c) <= 32 or ord(c) == 127 for c in url):
        raise ReleaseError('Invalid application archive URL')
    parsed = urlparse(url)
    if parsed.scheme != 'https' or not parsed.hostname or parsed.username or parsed.password or parsed.fragment:
        raise ReleaseError('Application archive URL must use HTTPS without credentials/fragment')
    try: parsed.port
    except ValueError as error: raise ReleaseError('Invalid application archive URL port') from error
    if not digest_valid(value['archiveSHA256']):
        raise ReleaseError('Invalid application archive SHA-256')
    now = now or datetime.now(timezone.utc)
    issued, expires = iso_date(value['issuedAt']), iso_date(value['expiresAt'])
    if issued > now + timedelta(minutes=5) or expires <= now or expires <= issued:
        raise ReleaseError('Application update is expired, future-dated or has an invalid interval')
    return value


def verify_archive(archive, value, now=None):
    """Check exact ZIP inventory, bytes and modes by streaming; never extract it."""
    value = verify_payload(value, now)
    archive = Path(archive)
    if archive.stat().st_size > MAX_ARCHIVE_BYTES or sha256(archive) != value['archiveSHA256']:
        raise ReleaseError('Application archive size or SHA-256 mismatch')
    manifest = value['bundleManifest']
    declared = {'GameBridge.app/' + item['path']: item for item in manifest['files']}
    expected_names = set(declared) | {'GameBridge.manifest.json'}
    inspected = {}
    with zipfile.ZipFile(archive) as zipped:
        members = zipped.infolist()
        names = [member.filename for member in members]
        if len(names) != len(set(names)) or set(names) != expected_names:
            raise ReleaseError('Application archive has duplicate, missing or unlisted members')
        if sum(member.file_size for member in members) > MAX_ARCHIVE_BYTES:
            raise ReleaseError('Application archive expands beyond the size limit')
        for member in members:
            relative_path(member.filename)
            mode = member.external_attr >> 16
            if (member.create_system != 3 or not stat.S_ISREG(mode) or member.flag_bits & 1
                    or member.file_size > MAX_FILE_BYTES or mode & (stat.S_ISUID | stat.S_ISGID | stat.S_ISVTX)):
                raise ReleaseError('Application archive must contain bounded ordinary files only')
            capture = member.filename in ('GameBridge.manifest.json', 'GameBridge.app/Contents/Info.plist',
                                          'GameBridge.app/Contents/Resources/build-configuration.json')
            if capture and member.file_size > MAX_METADATA_BYTES:
                raise ReleaseError('Oversized application metadata in archive')
            hasher, chunks, total = hashlib.sha256(), [], 0
            with zipped.open(member) as stream:
                while chunk := stream.read(1024 * 1024):
                    total += len(chunk)
                    if total > member.file_size or total > MAX_FILE_BYTES:
                        raise ReleaseError('Application archive member exceeds its declared size')
                    hasher.update(chunk)
                    if capture: chunks.append(chunk)
            if total != member.file_size:
                raise ReleaseError('Application archive member is truncated')
            if member.filename in declared:
                item = declared[member.filename]
                if hasher.hexdigest() != item['sha256'] or bool(mode & 0o111) != item['executable']:
                    raise ReleaseError('Application archive file checksum/executable mode mismatch')
            elif mode & 0o111:
                raise ReleaseError('Application companion manifest must not be executable')
            if capture: inspected[member.filename] = b''.join(chunks)
    if json.loads(inspected['GameBridge.manifest.json']) != manifest:
        raise ReleaseError('Application archive companion does not match authenticated manifest')
    info = plistlib.loads(inspected['GameBridge.app/Contents/Info.plist'])
    for source, field in (('CFBundleIdentifier', 'bundleIdentifier'), ('CFBundleShortVersionString', 'version'),
                          ('CFBundleVersion', 'build'), ('LSMinimumSystemVersion', 'minOS')):
        if info.get(source) != value[field]:
            raise ReleaseError('Application archive Info.plist disagrees with update: ' + field)
    configuration = json.loads(inspected['GameBridge.app/Contents/Resources/build-configuration.json'])
    if configuration != {'schemaVersion': 1, 'mode': 'release', 'architecture': value['architecture']}:
        raise ReleaseError('Application update archive is not a clean release candidate')
    return value


def payload(app, archive, url, issued, expires, now=None):
    validate(app, mode='release')
    manifest = app_manifest(app)
    info = plistlib.loads((Path(app) / 'Contents/Info.plist').read_bytes())
    value = {'schemaVersion': 1, 'kind': 'application', 'issuedAt': issued, 'expiresAt': expires,
             'bundleIdentifier': manifest['bundleIdentifier'], 'version': manifest['version'],
             'build': manifest['build'], 'architecture': manifest['architecture'],
             'minOS': info.get('LSMinimumSystemVersion'), 'bundleManifest': manifest,
             'archiveURL': url, 'archiveSHA256': sha256(archive)}
    return verify_archive(archive, value, now)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    preparing = commands.add_parser('prepare')
    for name in ('app', 'archive', 'output'): preparing.add_argument('--' + name, type=Path, required=True)
    for name in ('url', 'issued-at', 'expires-at'): preparing.add_argument('--' + name, required=True)
    signing = commands.add_parser('sign')
    for name in ('payload', 'key', 'public-key', 'output'): signing.add_argument('--' + name, type=Path, required=True)
    signing.add_argument('--openssl', help='Explicit OpenSSL backend executable (overrides macOS CryptoKit default)')
    signing.add_argument('--backend', choices=('cryptokit', 'openssl'))
    signing.add_argument('--execute', action='store_true', help='Explicitly read private key, sign and write metadata')
    checking = commands.add_parser('verify')
    for name in ('metadata', 'public-key'): checking.add_argument('--' + name, type=Path, required=True)
    checking.add_argument('--archive', type=Path, help='Also verify local ZIP hash and exact bundle inventory')
    checking.add_argument('--openssl', help='Explicit OpenSSL backend executable')
    checking.add_argument('--backend', choices=('cryptokit', 'openssl'))
    args = parser.parse_args()
    if args.command == 'prepare':
        if args.output.exists() or args.output.is_symlink(): raise ReleaseError('Payload output already exists')
        value = payload(args.app, args.archive, args.url, args.issued_at, args.expires_at)
        write_json(args.output, value)
        report = {'prepared': str(args.output), 'signed': False, 'archiveVerified': True}
    elif args.command == 'sign':
        report = sign(json.loads(args.payload.read_text()), args.key, args.public_key, args.output,
                      args.openssl, args.execute, validator=verify_payload, operation='sign-application-update',
                      backend=args.backend)
    else:
        value = verify(json.loads(args.metadata.read_text()), args.public_key, args.openssl,
                       validator=verify_payload, backend=args.backend)
        if args.archive is not None: verify_archive(args.archive, value)
        report = {'metadataVerified': True, 'archiveVerified': args.archive is not None,
                  'bundleIdentifier': value['bundleIdentifier'], 'version': value['version'],
                  'build': value['build'], 'replacesApp': False}
    print(json.dumps(report, sort_keys=True))


if __name__ == '__main__':
    try: main()
    except (ReleaseError, OSError, ValueError, KeyError, TypeError, zipfile.BadZipFile,
            RuntimeError, subprocess.SubprocessError, plistlib.InvalidFileException) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)

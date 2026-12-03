#!/usr/bin/env python3
"""Prepare/sign/verify authenticated runtime updates; never install or publish them.

macOS uses the installed Swift toolchain and system CryptoKit. An explicit
--openssl override selects an OpenSSL build supporting Ed25519 pkeyutl -rawin.
"""
import argparse
import base64
from datetime import datetime, timedelta, timezone
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tarfile
from urllib.parse import urlparse

from package_provider import validate_manifest, verify_archive
from ed25519_backend import PUBLIC_DER_PREFIX, select_backend, signing_commands, sign_message, verify_message
from release_common import ReleaseError, canonical_json, iso_date, sha256, write_json


def payload(manifest, archive, url, issued, expires):
    manifest = validate_manifest(manifest)
    verify_archive(archive, manifest)
    parsed = urlparse(url)
    if parsed.scheme != 'https' or not parsed.hostname or parsed.username or parsed.password or parsed.fragment:
        raise ReleaseError('Update archiveURL must be an HTTPS URL without credentials/fragment')
    if iso_date(expires) <= iso_date(issued):
        raise ReleaseError('Update expiry must follow issue time')
    return {'schemaVersion': 1, 'issuedAt': issued, 'expiresAt': expires, 'provider': manifest,
            'archiveURL': url, 'archiveSHA256': sha256(archive)}


def public_bytes(file):
    with Path(file).open('rb') as stream: data = stream.read(33)
    if len(data) != 32:
        raise ReleaseError('Trusted Ed25519 public key must contain exactly 32 raw bytes')
    return data


def verify_payload(value, now=None):
    if set(value) != {'schemaVersion', 'issuedAt', 'expiresAt', 'provider', 'archiveURL', 'archiveSHA256'}:
        raise ReleaseError('Unexpected runtime update fields')
    if type(value['schemaVersion']) is not int or value['schemaVersion'] != 1: raise ReleaseError('Unsupported update schema')
    validate_manifest(value['provider'])
    parsed = urlparse(value['archiveURL'])
    if parsed.scheme != 'https' or not parsed.hostname or parsed.username or parsed.password or parsed.fragment:
        raise ReleaseError('Invalid update archive URL')
    digest = value['archiveSHA256']
    if not isinstance(digest, str) or len(digest) != 64 or any(c not in '0123456789abcdef' for c in digest):
        raise ReleaseError('Invalid update archive SHA-256')
    now = now or datetime.now(timezone.utc)
    issued, expires = iso_date(value['issuedAt']), iso_date(value['expiresAt'])
    if issued > now + timedelta(minutes=5) or expires <= now or expires <= issued:
        raise ReleaseError('Update metadata is expired, future-dated or has an invalid validity interval')
    return value


def sign(value, key, public_key, destination, openssl=None, execute=False,
         validator=verify_payload, operation='sign-runtime-update', backend=None):
    key_bytes = public_bytes(public_key)
    message = canonical_json(validator(value))
    if len(message) > 16 * 1024 * 1024: raise ReleaseError('Oversized update payload')
    selected, executable = select_backend(openssl, backend)
    plan = {'operation': operation, 'algorithm': 'Ed25519', 'backend': selected,
            'keyID': hashlib.sha256(key_bytes).hexdigest(), 'destination': str(destination),
            'commands': signing_commands(key, public_key, selected, executable)}
    if not execute: return dict(plan, executed=False)
    destination = Path(destination)
    if destination.exists() or destination.is_symlink(): raise ReleaseError('Signed metadata already exists')
    signature = sign_message(message, key, key_bytes, selected, executable)
    envelope = {'payload': base64.b64encode(message).decode('ascii'),
                'signature': base64.b64encode(signature).decode('ascii'), 'keyID': plan['keyID']}
    write_json(destination, envelope)
    return dict(plan, executed=True)


def verify(envelope, public_key, openssl=None, now=None, validator=verify_payload, backend=None):
    if set(envelope) != {'payload', 'signature', 'keyID'}:
        raise ReleaseError('Unexpected update envelope fields')
    key_bytes = public_bytes(public_key)
    if envelope['keyID'] != hashlib.sha256(key_bytes).hexdigest():
        raise ReleaseError('Update keyID is not the explicitly trusted public key')
    try:
        message = base64.b64decode(envelope['payload'], validate=True)
        signature = base64.b64decode(envelope['signature'], validate=True)
    except (ValueError, TypeError) as error:
        raise ReleaseError('Invalid base64 update envelope') from error
    if len(signature) != 64 or len(message) > 16 * 1024 * 1024:
        raise ReleaseError('Invalid signature length or oversized update payload')
    selected, executable = select_backend(openssl, backend)
    verify_message(message, signature, key_bytes, selected, executable)
    value = json.loads(message)
    if canonical_json(value) != message:
        raise ReleaseError('Update payload must use canonical JSON')
    return validator(value, now)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    prepare = commands.add_parser('prepare')
    for name in ('provider', 'archive', 'output'): prepare.add_argument('--' + name, type=Path, required=True)
    for name in ('url', 'issued-at', 'expires-at'): prepare.add_argument('--' + name, required=True)
    signing = commands.add_parser('sign')
    for name in ('payload', 'key', 'public-key', 'output'): signing.add_argument('--' + name, type=Path, required=True)
    signing.add_argument('--openssl', help='Explicit OpenSSL backend executable (overrides macOS CryptoKit default)')
    signing.add_argument('--backend', choices=('cryptokit', 'openssl'))
    signing.add_argument('--execute', action='store_true', help='Explicitly read private key, sign and write output')
    checking = commands.add_parser('verify')
    checking.add_argument('--metadata', type=Path, required=True)
    checking.add_argument('--public-key', type=Path, required=True)
    checking.add_argument('--openssl', help='Explicit OpenSSL backend executable')
    checking.add_argument('--backend', choices=('cryptokit', 'openssl'))
    args = parser.parse_args()
    if args.command == 'prepare':
        if args.output.exists(): raise ReleaseError('Payload output already exists')
        value = payload(json.loads(args.provider.read_text()), args.archive, args.url, args.issued_at, args.expires_at)
        write_json(args.output, verify_payload(value))
        print(json.dumps({'prepared': str(args.output), 'signed': False}))
    elif args.command == 'sign':
        print(json.dumps(sign(json.loads(args.payload.read_text()), args.key, args.public_key,
                              args.output, args.openssl, args.execute, backend=args.backend), sort_keys=True))
    else:
        value = verify(json.loads(args.metadata.read_text()), args.public_key, args.openssl, backend=args.backend)
        print(json.dumps({'verified': True, 'providerID': value['provider']['id'],
                          'version': value['provider']['version']}, sort_keys=True))


if __name__ == '__main__':
    try: main()
    except (ReleaseError, OSError, ValueError, KeyError, TypeError, tarfile.TarError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)

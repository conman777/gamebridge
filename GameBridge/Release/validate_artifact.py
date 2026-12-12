#!/usr/bin/env python3
"""Read-only app-package validation. Signature verification never launches the app."""
import argparse
import json
from pathlib import Path
import plistlib
import re
import struct
import subprocess
import sys

from build_decoder import SOURCE_SHA256 as ZSTD_SHA256
import build_dxmt
import build_mullion
from package_app import app_manifest
from release_common import ReleaseError, regular_files, sha256


HOST_FILES = {'wine/bin/wineserver', build_dxmt.LIBRARY, build_mullion.LIBRARY, *('wine/lib/wine/aarch64-unix/' + name
              for name in ('ntdll.so', 'win32u.so', 'winemac.so', 'winevulkan.so'))}


PROBES = {name + '.exe': (0x14c if name in ('wow64', 'dx8', 'dx9') or name.endswith('-x86') else 0x8664)
          for name in ('platform', 'wow64', 'vectors', 'modules', 'modules-x86', 'ddraw', 'ddraw-x86', 'wine-vulkan', 'wine-vulkan-x86',
                       'dx8', 'present8-x86', 'dx9', 'present9-x86', 'dx9-x64', 'present9', 'dx10', 'dx10-x86',
                       'readback11', 'readback11-x86', 'present11', 'present11-x86', 'readback12', 'present12')}


def validate_probes(resources, inventory):
    directory = resources / 'Diagnostics'
    receipt = directory / 'probes.json'
    if sha256(receipt) != inventory.get('probeReceiptSHA256'):
        raise ReleaseError('Diagnostic receipt mismatch')
    entries = json.loads(receipt.read_text())
    if set(entries) != set(PROBES):
        raise ReleaseError('Unexpected Windows diagnostic list')
    allowed = {'Contents/Resources/Diagnostics/probes.json'}
    for name, machine in PROBES.items():
        file = directory / name
        if file.is_symlink() or file.stat().st_mode & 0o111 or not 256 <= file.stat().st_size <= 2_000_000:
            raise ReleaseError('Unexpected diagnostic file permissions or size: ' + name)
        data = file.read_bytes()
        offset = struct.unpack_from('<I', data, 60)[0]
        if (sha256(file) != entries[name] or data[:2] != b'MZ' or offset < 64 or offset + 24 > len(data) or
                struct.unpack_from('<IH', data, offset) != (0x4550, machine) or
                struct.unpack_from('<H', data, offset + 22)[0] & 0x2002 != 2):
            raise ReleaseError('Wrong Windows diagnostic architecture or identity: ' + name)
        allowed.add('Contents/Resources/Diagnostics/' + name)
    return allowed


def validate_host(resources, inventory):
    if inventory.get('dxmtHost') != dict(revision=build_dxmt.REVISION, sourceSHA256=build_dxmt.SOURCE_SHA256, license='MIT'):
        raise ReleaseError('Unexpected Metal host source')
    if inventory.get('mullionHost') != dict(revision=build_mullion.REVISION, sourceSHA256=build_mullion.SOURCE_SHA256, license=build_mullion.LICENSE):
        raise ReleaseError('Unexpected Mullion host source')
    receipt = resources / 'WineHost' / 'host.json'
    if sha256(receipt) != inventory['wineHost'].get('manifestSHA256'):
        raise ReleaseError('Wine host receipt mismatch')
    entries = json.loads(receipt.read_text())
    if set(entries) != HOST_FILES:
        raise ReleaseError('Unrecognized Wine host component list')
    allowed = {'Contents/Resources/WineHost/host.json'}
    for path, item in entries.items():
        binary = receipt.parent / Path(path).name
        info = binary.stat()
        if (binary.is_symlink() or not binary.is_file() or not info.st_mode & 0o111 or
                item.get('executable') is not True or info.st_size != item.get('bytes') or sha256(binary) != item.get('sha256')):
            raise ReleaseError('Invalid Wine host file: ' + path)
        header = binary.read_bytes()[:32]
        if len(header) != 32 or struct.unpack_from('<II', header) != (0xfeedfacf, 0x0100000c):
            raise ReleaseError('Wine host must be arm64: ' + path)
        subprocess.run(['/usr/bin/codesign', '--verify', '--strict', binary], check=True)
        allowed.add('Contents/Resources/WineHost/' + binary.name)
    return allowed


def validate_rosetta_tools(app, inventory):
    tools = inventory.get('rosettaTools', {})
    if tools.get('zstdSourceSHA256') != ZSTD_SHA256:
        raise ReleaseError('Missing or unexpected decoder source')
    path = 'Contents/MacOS/gamebridge-unpack'
    binary = app / path
    if (binary.is_symlink() or not binary.is_file() or not binary.stat().st_mode & 0o111 or
            not 4096 <= binary.stat().st_size <= 64 * 1024 * 1024 or sha256(binary) != tools.get('decoderSHA256')):
        raise ReleaseError('Invalid optional engine component: ' + path)
    with binary.open('rb') as f:
        magic, cpu, _, kind = struct.unpack('<IIII', f.read(16))
    if magic != 0xfeedfacf or cpu != 0x0100000c or kind != 2:
        raise ReleaseError('Incompatible optional engine component: ' + path)
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', binary], check=True)
    return {path}


def validate(app, mode='release', manifest=None, *, experimental=False):
    app = Path(app).resolve(strict=True)
    files = regular_files(app)
    if any(file.is_symlink() for file in files):
        raise ReleaseError('Application bundle cannot contain symlinks')
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    identity = 'org.gamebridge.GameBridge' + ('.experimental' if experimental else '')
    if info.get('CFBundleIdentifier') != identity:
        raise ReleaseError('Unexpected application identity')
    if not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', str(info.get('CFBundleShortVersionString', ''))):
        raise ReleaseError('Application needs a three-part numeric version')
    if not re.fullmatch(r'[0-9]+', str(info.get('CFBundleVersion', ''))):
        raise ReleaseError('Application build must be numeric')
    resources = app / 'Contents/Resources'
    configuration = json.loads((resources / 'build-configuration.json').read_text())
    if configuration != {'schemaVersion': 1, 'mode': mode, 'architecture': 'arm64'}:
        raise ReleaseError('Unexpected build configuration')
    inventory = json.loads((resources / 'distribution-inventory.json').read_text())
    if inventory.get('schemaVersion') != 1 or inventory.get('runtimeBundled') is not False:
        raise ReleaseError('This app packager does not ship a bundled runtime')
    allowed = {'Contents/Info.plist', 'Contents/MacOS/GameBridge', 'Contents/MacOS/gamebridge-check',
               'Contents/Resources/GameBridge.icns', 'Contents/Resources/build-configuration.json',
               'Contents/Resources/distribution-inventory.json', 'Contents/Resources/THIRD-PARTY-NOTICES.md'}
    if experimental and 'wineHost' not in inventory:
        raise ReleaseError('Missing experimental Wine host receipt')
    if 'wineHost' in inventory:
        if not experimental or mode != 'release':
            raise ReleaseError('Wine host files require the opt-in experimental package')
        if (inventory.get('application', {}).get('license') != 'MIT' or
                sha256(resources / 'THIRD-PARTY-NOTICES.md') != inventory.get('noticesSHA256')):
            raise ReleaseError('Experimental license or dependency notices do not match the inventory')
        allowed.update(validate_host(resources, inventory))
        allowed.update(validate_probes(resources, inventory))
        allowed.update(validate_rosetta_tools(app, inventory))
    for notice in inventory['noticeCopies']:
        name = notice['destination']
        if '/' in name or '\\' in name or name in ('', '.', '..'):
            raise ReleaseError('Invalid notice filename')
        allowed.add('Contents/Resources/Notices/' + name)
        if sha256(resources / 'Notices' / name) != notice['sha256']:
            raise ReleaseError('Packaged notice checksum mismatch')
    if mode == 'development': allowed.add('Contents/Resources/Development.plist')
    found = {file.relative_to(app).as_posix() for file in files}
    required = allowed - {'Contents/Resources/Development.plist'}
    if not required.issubset(found): raise ReleaseError('Application package is missing declared files')
    for file in files:
        relative = file.relative_to(app).as_posix()
        if (relative not in allowed and relative != 'Contents/CodeResources'
                and not relative.startswith('Contents/_CodeSignature/')):
            raise ReleaseError(f'Undeclared file in app package: {relative}')
        if mode == 'release' and relative != 'Contents/CodeResources' and not relative.startswith('Contents/_CodeSignature/'):
            data = file.read_bytes()
            if any(marker in data for marker in (b'/Users/', b'/home/', b'work/gamebridge-', b'Application Support/GameBridge/Development')):
                raise ReleaseError(f'Development/private path embedded in release file: {relative}')
    for name in ('GameBridge', 'gamebridge-check'):
        binary = app / 'Contents/MacOS' / name
        header = binary.read_bytes()[:32]
        if len(header) != 32 or struct.unpack_from('<II', header) != (0xfeedfacf, 0x0100000c):
            raise ReleaseError(f'{name} must be a native arm64 Mach-O executable')
        if struct.unpack_from('<I', header, 12)[0] != 2 or not binary.stat().st_mode & 0o111:
            raise ReleaseError(f'{name} is not an executable product')
    icon = (resources / 'GameBridge.icns').read_bytes()
    if len(icon) < 16 or icon[:4] != b'icns' or struct.unpack_from('>I', icon, 4)[0] != len(icon):
        raise ReleaseError('Invalid generated application icon')
    offset = 8
    while offset < len(icon):
        if len(icon) - offset < 8: raise ReleaseError('Truncated application icon entry')
        size = struct.unpack_from('>I', icon, offset + 4)[0]
        if size < 33 or offset + size > len(icon) or icon[offset + 8:offset + 16] != b'\x89PNG\r\n\x1a\n':
            raise ReleaseError('Invalid application icon image entry')
        offset += size
    if manifest is not None:
        if json.loads(Path(manifest).read_text()) != app_manifest(app):
            raise ReleaseError('Signed artifact companion manifest does not match the bundle')
    return {'valid': True, 'mode': mode, 'fileCount': len(files),
            'manifestVerified': manifest is not None, 'releaseReady': inventory.get('releaseReady') is True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--mode', choices=('release', 'development'), default='release')
    parser.add_argument('--manifest', type=Path)
    parser.add_argument('--experimental', action='store_true')
    parser.add_argument('--verify-signature', action='store_true')
    args = parser.parse_args()
    report = validate(args.app, args.mode, args.manifest, experimental=args.experimental)
    if args.verify_signature:
        for path in (args.app / 'Contents/MacOS/gamebridge-check', args.app):
            subprocess.run(['/usr/bin/codesign', '--verify', '--strict', str(path)], check=True, timeout=60)
    report['signatureVerified'] = args.verify_signature
    print(json.dumps(report, sort_keys=True))


if __name__ == '__main__':
    try: main()
    except (ReleaseError, OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)

#!/usr/bin/env python3
"""Create an inventoried flat provider.tar.xz; never execute or install a runtime."""
import argparse
import io
import hashlib
import json
import lzma
import os
from pathlib import Path
import re
import sys
import tarfile
import tempfile
import unicodedata
import zlib
from urllib.parse import urlparse

from package_app import plain_destination
from release_common import ReleaseError, canonical_json, contained_file, regular_files, relative_path, sha256, write_json


CONSTANT_ENVIRONMENT = {'WINELOADERNOEXEC', 'WINE_GAMEBRIDGE_PORTABLE', 'WINEDLLOVERRIDES',
                        'FEX_TSOENABLED', 'FEX_ENABLEAVX', 'FEX_MAXINST', 'DXMT_LOG_LEVEL'}
RELATIVE_ENVIRONMENT = {'WINELOADER', 'WINESERVER', 'WINEDLLPATH', 'DYLD_FALLBACK_LIBRARY_PATH',
                        'FEX_ROOTFS', 'FEX_LD_LIBRARY_PATH', 'FEX_APP_CONFIG', 'FEX_INSTALL_PREFIX'}
MAX_ARCHIVE_BYTES = 4 * 1024 ** 3
MAX_MEMBER_BYTES = 512 * 1024 * 1024
MAX_METADATA_BYTES = 16 * 1024 * 1024
DECODE_CHUNK_BYTES = 1024 * 1024
MAX_XZ_MEMORY_BYTES = 128 * 1024 * 1024


class BoundedProviderTarInfo(tarfile.TarInfo):
    """Check raw headers before stdlib extension parsing allocates their bodies.

    _proc_member and _proc_gnusparse_* are stdlib private hooks, inspected on
    supported Python 3.9/3.12; focused fixtures exercise their early rejection.
    """
    def _proc_member(self, archive):
        if self.type == tarfile.GNUTYPE_SPARSE:
            raise ReleaseError('Sparse provider archives are unsupported')
        if self.size < 0:
            raise ReleaseError('Update archive has a negative member size')
        extensions = (tarfile.XHDTYPE, tarfile.XGLTYPE, tarfile.SOLARIS_XHDTYPE,
                      tarfile.GNUTYPE_LONGNAME, tarfile.GNUTYPE_LONGLINK)
        if self.type in extensions:
            total = getattr(archive, '_provider_metadata_bytes', 0) + self.size
            depth = getattr(archive, '_provider_extension_depth', 0) + 1
            if self.size > MAX_METADATA_BYTES or total > MAX_METADATA_BYTES or depth > 16:
                raise ReleaseError('Update archive metadata exceeds its byte/depth limits')
            archive._provider_metadata_bytes, archive._provider_extension_depth = total, depth
            position = archive.fileobj.tell()
            raw = archive.fileobj.read(self.size)
            if len(raw) != self.size:
                raise ReleaseError('Update archive metadata is truncated')
            if self.type in (tarfile.XHDTYPE, tarfile.XGLTYPE, tarfile.SOLARIS_XHDTYPE):
                offset = 0
                while offset < len(raw) and raw[offset] != 0:
                    space = raw.find(b' ', offset, min(offset + 24, len(raw)))
                    number = raw[offset:space] if space >= 0 else b''
                    if not number or not number.isdigit():
                        raise ReleaseError('Update archive has malformed PAX metadata')
                    length = int(number)
                    end = offset + length
                    if length < 5 or end > len(raw) or raw[end - 1:end] != b'\n':
                        raise ReleaseError('Update archive has malformed PAX metadata')
                    key, equals, value = raw[space + 1:end - 1].partition(b'=')
                    if not key or not equals:
                        raise ReleaseError('Update archive has malformed PAX metadata')
                    if key.startswith(b'GNU.sparse.'):
                        raise ReleaseError('Sparse provider archives are unsupported')
                    # stdlib advances the next-header offset from the raw size
                    # before applying global PAX values. A global size override
                    # could otherwise leave skipped body bytes unauthenticated.
                    if self.type == tarfile.XGLTYPE and key == b'size':
                        raise ReleaseError('Global PAX size overrides are unsupported')
                    if key in (b'size', b'uid', b'gid', b'mtime', b'atime', b'ctime') and len(value) > 64:
                        raise ReleaseError('Update archive has oversized numeric PAX metadata')
                    offset = end
                if any(raw[offset:]):
                    raise ReleaseError('Update archive has nonzero PAX padding')
            padding = (-self.size) % tarfile.BLOCKSIZE
            data = archive.fileobj.read(padding)
            archive.fileobj.seek(position)
            if len(data) != padding or any(data):
                raise ReleaseError('Update archive has invalid metadata padding')
            try: return super()._proc_member(archive)
            finally: archive._provider_extension_depth -= 1
        if not self.isfile():
            raise ReleaseError('Update archives must contain unique regular files only')
        if self.size > MAX_MEMBER_BYTES:
            raise ReleaseError('Update archive exceeds the native package byte limits')
        return super()._proc_member(archive)

    def _proc_gnusparse_00(self, *args, **kwargs):
        raise ReleaseError('Sparse provider archives are unsupported')

    def _proc_gnusparse_01(self, *args, **kwargs):
        raise ReleaseError('Sparse provider archives are unsupported')

    def _proc_gnusparse_10(self, *args, **kwargs):
        raise ReleaseError('Sparse provider archives are unsupported')


def decode_archive(source, output):
    """Decode exactly one checksummed compression stream into bounded scratch."""
    signature = source.read(6)
    source.seek(0)
    if signature == b'\xfd7zXZ\x00':
        decoder = lzma.LZMADecompressor(format=lzma.FORMAT_XZ, memlimit=MAX_XZ_MEMORY_BYTES)
        gzip = False
    elif signature.startswith(b'\x1f\x8b'):
        decoder = zlib.decompressobj(wbits=31)
        gzip = True
    else:
        raise ReleaseError('Update archives must use xz or gzip compression')
    decoded_bytes = compressed_bytes = 0
    pending, needs_input = b'', True
    try:
        while not decoder.eof:
            if needs_input:
                pending = source.read(65536)
                compressed_bytes += len(pending)
                if compressed_bytes > MAX_ARCHIVE_BYTES:
                    raise ReleaseError('Update archive exceeds the compressed byte limit')
                if not pending: raise ReleaseError('Update archive compression stream is truncated')
            data = decoder.decompress(pending, max_length=DECODE_CHUNK_BYTES)
            decoded_bytes += len(data)
            if decoded_bytes > MAX_ARCHIVE_BYTES:
                raise ReleaseError('Update archive exceeds the decoded byte limit')
            output.write(data)
            if gzip:
                pending = decoder.unconsumed_tail
                needs_input = not pending and len(data) < DECODE_CHUNK_BYTES
            else:
                pending, needs_input = b'', decoder.needs_input
        # eof is reached only after the decoder validates its encoded checksum.
        if decoder.unused_data or source.read(1):
            raise ReleaseError('Update archive contains trailing compressed data')
    except (zlib.error, lzma.LZMAError, EOFError) as error:
        raise ReleaseError('Update archive compression/checksum is invalid') from error
    output.seek(0)
    return decoded_bytes


def validate_manifest(manifest):
    if type(manifest.get('schemaVersion')) is not int or manifest['schemaVersion'] != 1:
        raise ReleaseError('Provider schemaVersion must be 1')
    for name in ('id', 'name', 'version', 'architecture', 'minOS'):
        if not isinstance(manifest.get(name), str) or not manifest[name].strip():
            raise ReleaseError(f'Provider {name} must be nonempty text')
    if len(manifest['id']) > 100 or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]*', manifest['id']):
        raise ReleaseError('Provider ID must be a portable identifier')
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]*', manifest['version']):
        raise ReleaseError('Provider version must be safe in an archive filename')
    if manifest['architecture'] not in ('arm64', 'x86_64', 'universal'):
        raise ReleaseError('Unsupported provider architecture')
    if not re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,2}', manifest['minOS']):
        raise ReleaseError('Provider minOS must be a numeric dotted version')
    if type(manifest.get('rosettaRequired')) is not bool:
        raise ReleaseError('rosettaRequired must be Boolean')
    if type(manifest.get('experimental', False)) is not bool:
        raise ReleaseError('experimental must be Boolean')
    components = manifest.get('components')
    if not isinstance(components, list) or not components or len(components) > 100_000:
        raise ReleaseError('Provider needs a complete component inventory')
    indexed = {}
    for component in components:
        if not isinstance(component, dict): raise ReleaseError('Invalid provider component')
        name = component.get('path')
        relative_path(name)
        if name == 'provider.json' or name in indexed:
            raise ReleaseError('Reserved or duplicated component path')
        if not re.fullmatch(r'[0-9a-f]{64}', str(component.get('sha256', ''))):
            raise ReleaseError('Every component needs a lower-case SHA-256')
        if type(component.get('executable', False)) is not bool:
            raise ReleaseError('Component executable must be Boolean')
        indexed[name] = component
    for key in ('wineRelativePath', 'wineserverRelativePath'):
        name = manifest.get(key)
        relative_path(name)
        if name not in indexed or indexed[name].get('executable') is not True:
            raise ReleaseError(f'{key} must name an inventoried executable')
    licenses = manifest.get('licenseRelativePaths', [])
    if not isinstance(licenses, list): raise ReleaseError('licenseRelativePaths must be an array')
    for name in licenses:
        relative_path(name)
        if name not in indexed: raise ReleaseError('License path is not inventoried')
    environment = manifest.get('environment', {})
    if not isinstance(environment, dict) or not set(environment).issubset(CONSTANT_ENVIRONMENT):
        raise ReleaseError('Unsupported provider environment keys')
    for value in environment.values():
        if (not isinstance(value, str) or len(value.encode('utf-8')) > 4096
                or any(unicodedata.category(character) in ('Cc', 'Cf', 'Cs') for character in value)):
            raise ReleaseError('Invalid provider environment value')
    relative_environment = manifest.get('relativeEnvironment', {})
    if not isinstance(relative_environment, dict) or not set(relative_environment).issubset(RELATIVE_ENVIRONMENT):
        raise ReleaseError('Unsupported relative environment keys')
    singular = {'WINELOADER', 'WINESERVER', 'FEX_ROOTFS', 'FEX_APP_CONFIG', 'FEX_INSTALL_PREFIX'}
    for key, values in relative_environment.items():
        if (not isinstance(values, list) or not values or len(values) > 32
                or key in singular and len(values) != 1):
            raise ReleaseError('Relative environment values must be nonempty path arrays')
        for value in values:
            relative_path(value)
            if ':' in value or not (value in indexed or any(name.startswith(value + '/') for name in indexed)):
                raise ReleaseError('Relative environment path is not an inventoried file/directory')
    capabilities = manifest.get('graphicsCapabilities', [])
    if (not isinstance(capabilities, list)
            or any(not isinstance(value, str) or len(value) > 100
                   or value in ('.', '..') or not re.fullmatch(r'[A-Za-z0-9._-]+', value) for value in capabilities)
            or len(set(capabilities)) != len(capabilities)):
        raise ReleaseError('Invalid graphics capability list')
    targets = set()
    prefix_components = manifest.get('prefixComponents', [])
    if not isinstance(prefix_components, list): raise ReleaseError('prefixComponents must be an array')
    dxmt32 = ('d3d11.dll', 'dxgi.dll', 'd3d10core.dll', 'winemetal.dll')
    for entry in prefix_components:
        if not isinstance(entry, dict): raise ReleaseError('Invalid prefix component')
        source, target = entry.get('sourcePath'), entry.get('targetPath')
        relative_path(source); relative_path(target)
        graphics32 = any(source == backend + '/i386-windows/' + dll and target == 'drive_c/windows/syswow64/' + dll
                         for backend, names in (('vkd3d', ('d3d8.dll', 'd3d9.dll')), ('dxmt', dxmt32)) for dll in names)
        if (source not in indexed or not (graphics32 or target.startswith('drive_c/windows/system32/'))
                or len(target.split('/')) != 4 or not target.lower().endswith('.dll') or target.lower() in targets):
            raise ReleaseError('Invalid/duplicate prefix component mapping')
        targets.add(target.lower())
    registry_entries = manifest.get('registryEntries', [])
    if not isinstance(registry_entries, list): raise ReleaseError('registryEntries must be an array')
    for entry in registry_entries:
        translators = {r'HKLM\Software\Microsoft\Wow64\amd64': 'libarm64ecfex.dll',
                       r'HKLM\Software\Microsoft\Wow64\x86': 'libwow64fex.dll'}
        if (not isinstance(entry, dict) or not isinstance(entry.get('key'), str) or entry['key'] not in translators
                or entry.get('valueName') not in (None, '') or entry.get('type') != 'REG_SZ'
                or entry.get('value') != translators[entry['key']]
                or 'drive_c/windows/system32/' + entry['value'] not in targets):
            raise ReleaseError('Unsupported native provider registry entry')
    if manifest.get('id') == 'native-wine-fex-dxmt':
        required = {'dxmt-d3d10-metal-x86': dxmt32, 'dxmt-d3d11-metal-x86': dxmt32,
                    'dxvk-d3d8-metal-x86': ('d3d8.dll', 'd3d9.dll'), 'dxvk-d3d9-metal-x86': ('d3d9.dll',)}
        for capability, names in required.items():
            if capability in capabilities and (not any(item['value'] == 'libwow64fex.dll' for item in registry_entries)
                    or any('drive_c/windows/syswow64/' + dll not in targets for dll in names)):
                raise ReleaseError('Missing 32-bit components for ' + capability)
    source = manifest.get('sourceURL')
    if source is not None:
        if not isinstance(source, str): raise ReleaseError('Provider sourceURL must use HTTPS')
        parsed = urlparse(source)
        if parsed.scheme != 'https' or not parsed.hostname: raise ReleaseError('Provider sourceURL must use HTTPS')
    return manifest


def verify_archive(path, manifest):
    validate_manifest(manifest)
    expected = {item['path']: item for item in manifest['components']}
    found = set()
    total_bytes = 0
    # Validate the complete compressed stream first, including footer/checksum.
    # TemporaryFile is private bounded scratch, never an extraction destination.
    with Path(path).open('rb') as source, tempfile.TemporaryFile() as plain:
        decoded_bytes = decode_archive(source, plain)
        with tarfile.open(fileobj=plain, mode='r:', tarinfo=BoundedProviderTarInfo) as archive:
            for member in archive:
                if not member.isfile() or member.name in found:
                    raise ReleaseError('Update archives must contain unique regular files only')
                if member.name != 'provider.json' and member.name not in expected:
                    raise ReleaseError('Update archive contains an unlisted component')
                total_bytes += member.size
                if member.issparse() or member.size < 0 or member.size > MAX_MEMBER_BYTES or total_bytes > MAX_ARCHIVE_BYTES:
                    raise ReleaseError('Update archive exceeds the native package byte limits')
                found.add(member.name)
                with archive.extractfile(member) as stream:
                    if member.name == 'provider.json':
                        if member.size > MAX_METADATA_BYTES or json.load(stream) != manifest:
                            raise ReleaseError('Update archive provider.json does not match supplied manifest')
                    else:
                        digest = hashlib.sha256()
                        for chunk in iter(lambda: stream.read(1024 * 1024), b''): digest.update(chunk)
                        item = expected[member.name]
                        if digest.hexdigest() != item['sha256'] or bool(member.mode & 0o111) != item.get('executable', False):
                            raise ReleaseError('Update archive component integrity/mode mismatch')
                # Padding is not part of a member's authenticated bytes.
                plain.seek(member.offset_data + member.size)
                padding = (-member.size) % tarfile.BLOCKSIZE
                data = plain.read(padding)
                if len(data) != padding or any(data):
                    raise ReleaseError('Update archive has invalid file padding')
            # next() also stops on malformed later headers or plain EOF. Require
            # two zero end blocks and zero-only aligned trailing padding.
            end = archive.offset
            if decoded_bytes - end < 2 * tarfile.BLOCKSIZE or decoded_bytes % tarfile.BLOCKSIZE:
                raise ReleaseError('Update archive has missing or misaligned tar end padding')
            plain.seek(end)
            while data := plain.read(DECODE_CHUNK_BYTES):
                if any(data): raise ReleaseError('Update archive has nonzero trailing tar data')
    if found != set(expected) | {'provider.json'}:
        raise ReleaseError('Update archive is missing declared components')


def inspect_provider(source, metadata):
    source = Path(source).resolve(strict=True)
    files = [file for file in regular_files(source) if file.relative_to(source).as_posix() != 'provider.json']
    forbidden = {'userdata', 'steamapps', 'appcache', 'prefixes', 'drive_c', 'logs', 'downloads', '.git', '.build'}
    for file in files:
        relative = file.relative_to(source)
        if (any(part.lower() in forbidden for part in relative.parts)
                or file.name.lower() in ('steam.exe', 'cs2.exe', 'loginusers.vdf', '.ds_store')
                or file.suffix.lower() == '.log'
                or file.name.lower().startswith('ssfn')):
            raise ReleaseError('Provider source contains Steam/game/prefix/account files')
        if file.is_symlink() and Path(os.readlink(file)).is_absolute():
            raise ReleaseError('Provider file symlinks must have relative internal targets')
    manifest = dict(metadata, schemaVersion=1,
                    components=[{'path': file.relative_to(source).as_posix(), 'sha256': sha256(file),
                                 'executable': bool(file.stat().st_mode & 0o111)} for file in files])
    validate_manifest(manifest)
    return manifest, files


def package(source, output, metadata):
    source, output = Path(source).resolve(strict=True), plain_destination(output)
    if source == output.resolve() or source in output.resolve().parents:
        raise ReleaseError('Provider output must be outside its source directory')
    manifest, files = inspect_provider(source, metadata)
    output.mkdir(parents=True, exist_ok=True)
    destination = output / f"{manifest['id']}-{manifest['version']}.tar.xz"
    manifest_path = output / 'provider.json'
    receipt_path = output / 'package-receipt.json'
    if any(path.exists() or path.is_symlink() for path in (destination, manifest_path, receipt_path)):
        raise ReleaseError('Provider output already exists; choose a new version/output directory')
    epoch = int(os.environ.get('SOURCE_DATE_EPOCH', '0'))
    if epoch < 0: raise ReleaseError('SOURCE_DATE_EPOCH cannot be negative')
    with tempfile.NamedTemporaryFile(prefix='.provider-', dir=output, delete=False) as handle:
        temporary = Path(handle.name)
    try:
        with tarfile.open(temporary, 'w:xz', format=tarfile.USTAR_FORMAT) as archive:
            data = canonical_json(manifest) + b'\n'
            info = tarfile.TarInfo('provider.json')
            info.mode, info.mtime, info.size = 0o644, epoch, len(data)
            archive.addfile(info, io.BytesIO(data))
            for file in files:
                name = file.relative_to(source).as_posix()
                # Emit safe file symlinks as regular files so extraction never creates links.
                info = tarfile.TarInfo(name)
                info.mode = 0o755 if file.stat().st_mode & 0o111 else 0o644
                info.mtime, info.size = epoch, file.stat().st_size
                with file.open('rb') as incoming: archive.addfile(info, incoming)
        verify_archive(temporary, manifest)
        temporary.chmod(0o644)
        temporary.rename(destination)
        write_json(manifest_path, manifest)
        receipt = {'schemaVersion': 1, 'archive': destination.name, 'archiveSHA256': sha256(destination),
                   'bytes': destination.stat().st_size, 'provider': manifest,
                   'runtimeExecuted': False, 'sourceInventoryVerified': False}
        write_json(receipt_path, receipt)
        return receipt
    except Exception:
        for path in (destination, manifest_path, receipt_path):
            if path.exists(): path.unlink()
        raise
    finally:
        temporary.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, required=True, help='Curated runtime files only; no prefix/Steam/game folders')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--id', required=True)
    parser.add_argument('--name', required=True)
    parser.add_argument('--version', required=True)
    parser.add_argument('--architecture', choices=('arm64', 'x86_64', 'universal'), required=True)
    parser.add_argument('--min-os', required=True)
    parser.add_argument('--wine', required=True, help='Relative executable path')
    parser.add_argument('--wineserver', required=True, help='Relative executable path')
    parser.add_argument('--rosetta-required', action='store_true')
    parser.add_argument('--experimental', action='store_true')
    parser.add_argument('--source-url')
    parser.add_argument('--license', action='append', default=[], help='Relative full license/notice path; repeatable')
    parser.add_argument('--metadata-json', type=Path, help='Optional environment, relativeEnvironment, graphicsCapabilities, prefixComponents and registryEntries')
    args = parser.parse_args()
    metadata = {'id': args.id, 'name': args.name, 'version': args.version,
                'architecture': args.architecture, 'minOS': args.min_os,
                'wineRelativePath': args.wine, 'wineserverRelativePath': args.wineserver,
                'rosettaRequired': args.rosetta_required, 'experimental': args.experimental,
                'licenseRelativePaths': args.license}
    if args.source_url: metadata['sourceURL'] = args.source_url
    if args.metadata_json:
        extra = json.loads(args.metadata_json.read_text())
        allowed = {'environment', 'relativeEnvironment', 'graphicsCapabilities', 'prefixComponents', 'registryEntries'}
        if not isinstance(extra, dict) or not set(extra).issubset(allowed):
            raise ReleaseError('Unexpected fields in optional provider metadata')
        metadata.update(extra)
    print(json.dumps(package(args.source, args.output, metadata), sort_keys=True))


if __name__ == '__main__':
    try: main()
    except (ReleaseError, OSError, ValueError, KeyError, TypeError, tarfile.TarError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)

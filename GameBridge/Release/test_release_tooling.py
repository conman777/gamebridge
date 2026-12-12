"""Synthetic release/provider fixtures; no builds, runtime, app or credential use."""
import base64
from datetime import datetime, timedelta, timezone
import hashlib
import gzip
import io
import json
import lzma
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from generate_icon import png
from ed25519_backend import select_backend, sign_message, verify_message
from application_update import payload as app_update_payload, verify_archive as verify_app_archive
from application_update import verify_payload as verify_app_payload
from package_app import app_manifest, archive, check_paths, publish
from package_provider import inspect_provider, package, validate_manifest, verify_archive
import package_provider
from release_common import ReleaseError, canonical_json, write_json
from sign_release import plan
from update_metadata import payload, sign, verify, verify_payload
from update_metadata import PUBLIC_DER_PREFIX
from build_decoder import SOURCE_SHA256 as ZSTD_SHA256, build as build_decoder
from validate_artifact import validate, validate_rosetta_tools
import build_dxmt
import build_mullion


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def test_untrusted_decoder_source_rejected_before_extracting_or_compiling(self):
        source = self.root / 'zstd.tar.gz'
        source.write_bytes(bytes(2564432))
        with patch('subprocess.run') as child, patch('tarfile.open') as archive:
            with self.assertRaisesRegex(ValueError, 'Unverified zstd source'):
                build_decoder(source, self.root / 'gamebridge-unpack')
            archive.assert_not_called()
            child.assert_not_called()

    def test_mullion_checks_source_before_extracting_or_compiling(self):
        source = self.root / 'mullion.tar.gz'
        source.write_bytes(b'changed')
        with patch('subprocess.run') as compiler, patch('tarfile.open') as archive:
            with self.assertRaisesRegex(ValueError, 'Wrong build input checksum'):
                build_mullion.prepare(source, self.root)
            archive.assert_not_called()
            compiler.assert_not_called()

    def test_mullion_extracts_only_expected_regular_files(self):
        source = self.root / 'input.tar.gz'
        output = self.root / 'chosen'
        with tarfile.open(source, 'w:gz') as archive:
            header = tarfile.TarInfo('./library')
            header.size = 4
            archive.addfile(header, io.BytesIO(b'file'))
            link = tarfile.TarInfo('redirect')
            link.type = tarfile.SYMTYPE
            link.linkname = '../outside'
            archive.addfile(link)
        for path, size in [('redirect', 4), ('library', 3), ('missing', 4)]:
            with self.assertRaises(ValueError):
                build_mullion.select(source, {path: output}, size)
            self.assertFalse(output.exists())
        build_mullion.select(source, {'library': output}, 4)
        self.assertEqual(output.read_bytes(), b'file')

    def test_dxmt_requires_pinned_source_and_compiler_before_building(self):
        source = self.root / 'dxmt.tar.gz'
        source.write_bytes(b'not a source archive')
        (self.root / 'provider.json').write_bytes(b'{}')
        with patch('subprocess.run') as compiler, patch('tarfile.open') as archive:
            with self.assertRaisesRegex(ValueError, 'Unverified DXMT build input'):
                build_dxmt.prepare(source, self.root)
            with self.assertRaisesRegex(ValueError, 'provider.json'):
                build_dxmt.build(source, self.root, self.root, self.root / 'winemetal.so')
            archive.assert_not_called()
            compiler.assert_not_called()

    def test_decoder_requires_a_signed_arm64_executable_with_a_known_digest(self):
        def fixture(name, cpu, kind):
            file = self.root / 'Contents' / name
            file.parent.mkdir(parents=True, exist_ok=True)
            data = struct.pack('<IIII', 0xfeedfacf, cpu, 0, kind) + bytes(4096)
            file.write_bytes(data)
            file.chmod(0o755)
            return hashlib.sha256(data).hexdigest()
        decoder = 'MacOS/gamebridge-unpack'
        receipt = {'zstdSourceSHA256': ZSTD_SHA256,
                   'decoderSHA256': fixture(decoder, 0x0100000c, 2)}
        with patch('subprocess.run') as codesign:
            self.assertEqual(len(validate_rosetta_tools(self.root, {'rosettaTools': receipt})), 1)
            self.assertEqual(codesign.call_count, 1)
            wrong = fixture(decoder, 0x01000007, 2)
            with self.assertRaisesRegex(ReleaseError, 'Invalid optional'):
                validate_rosetta_tools(self.root, {'rosettaTools': receipt})
            receipt['decoderSHA256'] = wrong
            with self.assertRaisesRegex(ReleaseError, 'Incompatible'):
                validate_rosetta_tools(self.root, {'rosettaTools': receipt})

    def application(self):
        app = self.root / 'GameBridge.app'
        resources = app / 'Contents/Resources'
        binaries = app / 'Contents/MacOS'
        resources.mkdir(parents=True)
        binaries.mkdir()
        info = {'CFBundleIdentifier': 'org.gamebridge.GameBridge', 'CFBundleShortVersionString': '0.3.0',
                'CFBundleVersion': '3', 'LSMinimumSystemVersion': '14.0'}
        (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        for name in ('GameBridge', 'gamebridge-check'):
            executable = binaries / name
            executable.write_bytes(struct.pack('<IIIIIIII', 0xfeedfacf, 0x0100000c, 0, 2, 0, 0, 0, 0))
            executable.chmod(0o755)
        image = png(32)
        entry = b'icp5' + struct.pack('>I', len(image) + 8) + image
        (resources / 'GameBridge.icns').write_bytes(b'icns' + struct.pack('>I', len(entry) + 8) + entry)
        (resources / 'THIRD-PARTY-NOTICES.md').write_text('Synthetic notices')
        write_json(resources / 'build-configuration.json', {'schemaVersion': 1, 'mode': 'release', 'architecture': 'arm64'})
        write_json(resources / 'distribution-inventory.json', {'schemaVersion': 1, 'runtimeBundled': False, 'noticeCopies': [], 'releaseReady': False})
        return app

    def provider(self):
        source = self.root / 'provider-source'
        (source / 'bin').mkdir(parents=True)
        (source / 'licenses').mkdir()
        for name in ('wine', 'wineserver'):
            (source / 'bin' / name).write_bytes(b'Not a runnable runtime: ' + name.encode())
            (source / 'bin' / name).chmod(0o755)
        (source / 'licenses/NOTICE').write_text('Synthetic runtime notice')
        metadata = {'id': 'fixture-provider', 'name': 'Fixture', 'version': '1.0',
                    'architecture': 'arm64', 'minOS': '14.0', 'rosettaRequired': False,
                    'wineRelativePath': 'bin/wine', 'wineserverRelativePath': 'bin/wineserver',
                    'licenseRelativePaths': ['licenses/NOTICE'], 'experimental': True}
        return source, metadata

    def test_release_rejects_development_configuration_and_extra_game_files(self):
        app = self.application()
        validate(app)
        development = app / 'Contents/Resources/Development.plist'
        development.write_bytes(plistlib.dumps({'dataDirectory': '/Users/synthetic/private'}))
        with self.assertRaises(ReleaseError): validate(app)
        development.unlink()
        (app / 'Contents/Resources/game.exe').write_bytes(b'fixture')
        with self.assertRaises(ReleaseError): validate(app)

    def test_companion_manifest_detects_mutated_executable(self):
        app = self.application()
        companion = self.root / 'companion.json'
        write_json(companion, app_manifest(app))
        validate(app, manifest=companion)
        executable = app / 'Contents/MacOS/GameBridge'
        executable.write_bytes(executable.read_bytes() + b'changed code')
        with self.assertRaises(ReleaseError): validate(app, manifest=companion)

    def test_experimental_identity_alone_cannot_pass_as_a_complete_build(self):
        app = self.application()
        plist = app / 'Contents/Info.plist'
        info = plistlib.loads(plist.read_bytes())
        info['CFBundleIdentifier'] += '.experimental'
        plist.write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(ReleaseError, 'host receipt'):
            validate(app, experimental=True)
        inventory = app / 'Contents/Resources/distribution-inventory.json'
        data = json.loads(inventory.read_text())
        data.update(wineHost={}, application={'license': 'MIT'}, noticesSHA256='0' * 64)
        write_json(inventory, data)
        with self.assertRaisesRegex(ReleaseError, 'dependency notices'):
            validate(app, experimental=True)

    def test_release_rejects_wrong_architecture_and_private_resource_path(self):
        app = self.application()
        executable = app / 'Contents/MacOS/gamebridge-check'
        original = executable.read_bytes()
        executable.write_bytes(struct.pack('<II', 0xfeedfacf, 0x01000007) + original[8:])
        with self.assertRaises(ReleaseError): validate(app)
        executable.write_bytes(original)
        (app / 'Contents/Resources/THIRD-PARTY-NOTICES.md').write_text('/Users/synthetic/private')
        with self.assertRaises(ReleaseError): validate(app)

    def test_packaging_uses_deterministic_entry_times_and_executable_modes(self):
        app = self.application()
        output = self.root / 'archive'
        output.mkdir()
        destination = output / 'GameBridge.zip'
        with patch.dict(os.environ, {'SOURCE_DATE_EPOCH': '315532800'}): archive(app, destination)
        with zipfile.ZipFile(destination) as zipped:
            item = zipped.getinfo('GameBridge.app/Contents/MacOS/gamebridge-check')
            self.assertEqual(item.date_time, (1980, 1, 1, 0, 0, 0))
            self.assertTrue((item.external_attr >> 16) & 0o111)
            self.assertIn('GameBridge.manifest.json', zipped.namelist())

    def test_symlinked_cache_destination_is_rejected_before_writes(self):
        project = self.root / 'project'
        project.mkdir()
        outside = self.root / 'outside'
        outside.mkdir()
        (project / '.build').symlink_to(outside, target_is_directory=True)
        with self.assertRaises(ReleaseError): check_paths(project, project / '.build/cache', project / 'dist')
        self.assertFalse((outside / 'cache').exists())

    def test_failed_promotion_restores_previous_complete_output(self):
        app = self.application()
        stage = self.root / 'stage'
        output = self.root / 'output'
        stage.mkdir(); output.mkdir()
        archive(app, stage / 'GameBridge.zip')
        (output / 'GameBridge.app').mkdir()
        (output / 'GameBridge.app/previous').write_text('preserve')
        (output / 'GameBridge.zip').write_text('previous archive')
        original = Path.rename
        def fail_archive(path, destination):
            if path.name == 'GameBridge.zip' and path.parent.name.startswith('.promote-'):
                raise OSError('Synthetic promotion failure')
            return original(path, destination)
        with patch.object(Path, 'rename', fail_archive):
            with self.assertRaises(OSError): publish(app, stage / 'GameBridge.zip', output)
        self.assertEqual((output / 'GameBridge.app/previous').read_text(), 'preserve')
        self.assertEqual((output / 'GameBridge.zip').read_text(), 'previous archive')

    def test_signing_plan_performs_no_external_operation(self):
        app = self.application()
        with patch('subprocess.run', side_effect=AssertionError('Unexpected external call')):
            specification = plan(app, 'Developer ID Application: Synthetic', self.root / 'signed', 'synthetic-profile')
        self.assertFalse(specification['publishes'])
        self.assertFalse(specification['launchesApp'])
        self.assertFalse((self.root / 'signed').exists())

    def test_signing_plan_rejects_output_inside_source_without_mutation(self):
        app = self.application()
        original = app_manifest(app)
        destinations = (app, app / 'Contents/Resources/signing',
                        app / 'Contents/Resources/../Resources/signing')
        with patch('subprocess.run', side_effect=AssertionError('Unexpected external call')):
            with patch('subprocess.check_output', side_effect=AssertionError('Unexpected external call')):
                for output in destinations:
                    with self.assertRaises(ReleaseError):
                        plan(app, 'Developer ID Application: Synthetic', output)
        self.assertEqual(app_manifest(app), original)
        self.assertFalse((app / 'Contents/Resources/signing').exists())

    def test_signing_plan_rejects_output_app_containing_source_without_mutation(self):
        app = self.application()
        nested_app = app / 'staging/GameBridge.app'
        nested_app.mkdir(parents=True)
        shutil.move(app / 'Contents', nested_app / 'Contents')
        original = app_manifest(nested_app)
        parent_listing = {path.relative_to(self.root).as_posix() for path in self.root.rglob('*')}
        with patch('subprocess.run', side_effect=AssertionError('Unexpected external call')):
            with patch('subprocess.check_output', side_effect=AssertionError('Unexpected external call')):
                for output in (self.root, self.root / 'temporary/..'):
                    with self.assertRaises(ReleaseError):
                        plan(nested_app, 'Developer ID Application: Synthetic', output)
        self.assertEqual(app_manifest(nested_app), original)
        self.assertEqual({path.relative_to(self.root).as_posix() for path in self.root.rglob('*')}, parent_listing)

    def test_provider_symlink_is_dereferenced_and_manifest_matches_archive(self):
        source, metadata = self.provider()
        (source / 'bin/wine-alias').symlink_to('wine')
        receipt = package(source, self.root / 'provider-package', metadata)
        archive_path = self.root / 'provider-package' / receipt['archive']
        verify_archive(archive_path, receipt['provider'])
        with tarfile.open(archive_path, 'r:xz') as packaged:
            self.assertTrue(all(member.isfile() for member in packaged))
        self.assertEqual((source / 'bin/wine-alias').read_bytes(), (source / 'bin/wine').read_bytes())
        self.assertFalse((source / 'provider.json').exists())

    def test_provider_rejects_escaping_symlinks_and_account_tree(self):
        source, metadata = self.provider()
        (self.root / 'outside-file').write_text('unrelated')
        link = source / 'escape'
        link.symlink_to('../outside-file')
        with self.assertRaises(ReleaseError): inspect_provider(source, metadata)
        link.unlink()
        (source / 'userdata').mkdir()
        (source / 'userdata/login').write_text('synthetic')
        with self.assertRaises(ReleaseError): inspect_provider(source, metadata)

    def gzip_provider(self, source, manifest, files, name, changed=False):
        source = source.resolve()
        path = self.root / name
        with tarfile.open(path, 'w:gz') as archive:
            content = canonical_json(manifest)
            member = tarfile.TarInfo('provider.json')
            member.size, member.mode = len(content), 0o644
            archive.addfile(member, io.BytesIO(content))
            for index, file in enumerate(files):
                content = file.read_bytes() + (b'changed' if changed and index == 0 else b'')
                member = tarfile.TarInfo(file.relative_to(source).as_posix())
                member.size = len(content)
                member.mode = 0o755 if file.stat().st_mode & 0o111 else 0o644
                archive.addfile(member, io.BytesIO(content))
        return path

    def test_native_gzip_archive_enters_update_payload_using_actual_compression(self):
        source, metadata = self.provider()
        manifest, files = inspect_provider(source, metadata)
        path = self.gzip_provider(source, manifest, files, 'native-with-misleading-suffix.tar.xz')
        value = payload(manifest, path, 'https://updates.example.test/provider.tar.gz',
                        '2026-10-11T12:00:00Z', '2026-10-12T12:00:00Z')
        self.assertEqual(value['provider'], manifest)
        self.assertEqual(value['archiveSHA256'], hashlib.sha256(path.read_bytes()).hexdigest())

    def test_gzip_archive_keeps_component_integrity_and_regular_file_contract(self):
        source, metadata = self.provider()
        manifest, files = inspect_provider(source, metadata)
        path = self.gzip_provider(source, manifest, files, 'tampered-native.tar.gz', changed=True)
        with self.assertRaisesRegex(ReleaseError, 'integrity/mode mismatch'):
            verify_archive(path, manifest)
        link_archive = self.root / 'linked-native.tar.gz'
        with tarfile.open(link_archive, 'w:gz') as archive:
            member = tarfile.TarInfo(files[0].relative_to(source.resolve()).as_posix())
            member.type, member.linkname = tarfile.SYMTYPE, '../outside'
            archive.addfile(member)
        with self.assertRaisesRegex(ReleaseError, 'regular files'):
            verify_archive(link_archive, manifest)
        self.assertFalse((self.root / 'outside').exists())

    def test_update_archive_rejects_unsupported_and_over_limit_input(self):
        source, metadata = self.provider()
        manifest, files = inspect_provider(source, metadata)
        with self.assertRaisesRegex(ReleaseError, 'compression'):
            verify_archive(files[0], manifest)
        path = self.root / 'oversized-native.tar.gz'
        # Only a header is needed: reject its declared size before reading data.
        with tarfile.open(path, 'w:gz') as archive:
            member = tarfile.TarInfo(files[0].relative_to(source.resolve()).as_posix())
            member.size, member.mode = 512 * 1024 * 1024 + 1, 0o755
            archive.fileobj.write(member.tobuf())
        with self.assertRaisesRegex(ReleaseError, 'byte limits'):
            verify_archive(path, manifest)

    def test_archive_metadata_size_is_rejected_before_stdlib_allocation(self):
        source, metadata = self.provider()
        manifest, _ = inspect_provider(source, metadata)
        for type_, hook in ((tarfile.XHDTYPE, '_proc_pax'), (tarfile.XGLTYPE, '_proc_pax'),
                            (tarfile.GNUTYPE_LONGNAME, '_proc_gnulong'), (tarfile.GNUTYPE_LONGLINK, '_proc_gnulong')):
            member = tarfile.TarInfo('metadata')
            member.type, member.size = type_, package_provider.MAX_METADATA_BYTES + 1
            path = self.root / ('oversized-metadata-' + type_.decode() + '.tar.gz')
            path.write_bytes(gzip.compress(member.tobuf() + b'\x00' * 1024))
            with patch.object(tarfile.TarInfo, hook, side_effect=AssertionError('Metadata body must not allocate')):
                with self.assertRaisesRegex(ReleaseError, 'metadata exceeds'):
                    verify_archive(path, manifest)

    def test_archive_sparse_headers_are_rejected_before_sparse_processing(self):
        source, metadata = self.provider()
        manifest, _ = inspect_provider(source, metadata)
        member = tarfile.TarInfo('bin/wine')
        member.type = tarfile.GNUTYPE_SPARSE
        path = self.root / 'sparse.tar.gz'
        path.write_bytes(gzip.compress(member.tobuf() + b'\x00' * 1024))
        with patch.object(tarfile.TarInfo, '_proc_sparse', side_effect=AssertionError('Sparse map must not allocate')):
            with self.assertRaisesRegex(ReleaseError, 'Sparse'):
                verify_archive(path, manifest)

    def test_archive_metadata_recursion_and_malformed_records_are_bounded(self):
        source, metadata = self.provider()
        manifest, _ = inspect_provider(source, metadata)
        empty = tarfile.TarInfo('metadata')
        empty.type, empty.size = tarfile.XHDTYPE, 0
        nested = self.root / 'nested-metadata.gz'
        nested.write_bytes(gzip.compress(empty.tobuf() * 17 + b'\x00' * 1024))
        with self.assertRaisesRegex(ReleaseError, 'metadata exceeds'): verify_archive(nested, manifest)
        malformed = tarfile.TarInfo('metadata')
        content = b'0 path=invalid\n'
        malformed.type, malformed.size = tarfile.XHDTYPE, len(content)
        path = self.root / 'malformed-pax.gz'
        path.write_bytes(gzip.compress(malformed.tobuf() + content + b'\x00' * ((-len(content)) % 512 + 1024)))
        with patch.object(tarfile.TarInfo, '_proc_pax', side_effect=AssertionError('Malformed PAX must not enter parser')):
            with self.assertRaisesRegex(ReleaseError, 'malformed PAX'): verify_archive(path, manifest)

    def test_archive_global_pax_size_cannot_hide_unhashed_body_blocks(self):
        source, metadata = self.provider()
        (source / 'bin/wine').write_bytes(b'A')
        manifest, files = inspect_provider(source, metadata)
        plain = io.BytesIO()
        with tarfile.open(fileobj=plain, mode='w:') as archive:
            content = canonical_json(manifest)
            member = tarfile.TarInfo('provider.json')
            member.size = len(content)
            archive.addfile(member, io.BytesIO(content))
            for file in files:
                if file.name == 'wine': continue
                content = file.read_bytes()
                member = tarfile.TarInfo(file.relative_to(source.resolve()).as_posix())
                member.size, member.mode = len(content), file.stat().st_mode & 0o777
                archive.addfile(member, io.BytesIO(content))
            archive.fileobj.write(tarfile.TarInfo.create_pax_global_header({'size': '1'}))
            member = tarfile.TarInfo('bin/wine')
            member.size, member.mode = 1024, 0o755
            archive.addfile(member, io.BytesIO(b'A' + b'\x00' * 511 + b'Hidden unchecked body block'.ljust(512, b'X')))
        # The stdlib parser uses the global size for extraction while skipping
        # the raw header's 1024 bytes when finding the next header.
        with tarfile.open(fileobj=io.BytesIO(plain.getvalue()), mode='r:') as archive:
            member = archive.getmember('bin/wine')
            self.assertEqual(member.size, 1)
            self.assertEqual(archive.extractfile(member).read(), b'A')
        path = self.root / 'global-size.tar.gz'
        path.write_bytes(gzip.compress(plain.getvalue()))
        with self.assertRaisesRegex(ReleaseError, 'Global PAX size'): verify_archive(path, manifest)

    def test_archive_metadata_cumulative_sparse_and_padding_guards(self):
        source, metadata = self.provider()
        manifest, _ = inspect_provider(source, metadata)
        header = tarfile.TarInfo.create_pax_global_header({'comment': 'synthetic'})
        info = tarfile.TarInfo.frombuf(header[:512], 'utf-8', 'strict')
        cumulative = self.root / 'cumulative-metadata.gz'
        cumulative.write_bytes(gzip.compress(header * 2 + b'\x00' * 1024))
        with patch.object(package_provider, 'MAX_METADATA_BYTES', info.size + 1):
            with self.assertRaisesRegex(ReleaseError, 'metadata exceeds'): verify_archive(cumulative, manifest)
        sparse = self.root / 'pax-sparse.gz'
        sparse.write_bytes(gzip.compress(tarfile.TarInfo.create_pax_global_header({'GNU.sparse.map': '0,1'}) + b'\x00' * 1024))
        with patch.object(tarfile.TarInfo, '_proc_pax', side_effect=AssertionError('Sparse PAX must not enter parser')):
            with self.assertRaisesRegex(ReleaseError, 'Sparse'): verify_archive(sparse, manifest)
        malformed = bytearray(header)
        malformed[512 + info.size] = ord('X')
        padding = self.root / 'metadata-padding.gz'
        padding.write_bytes(gzip.compress(malformed + b'\x00' * 1024))
        with self.assertRaisesRegex(ReleaseError, 'metadata padding'): verify_archive(padding, manifest)

    def test_archive_streaming_reads_and_decoder_drain_keep_exact_bytes(self):
        source, metadata = self.provider()
        # Incompressible prefix forces several input reads; compressible suffix
        # forces max_length draining without requesting another input chunk.
        entropy = b''.join(hashlib.sha256(struct.pack('<I', i)).digest() for i in range(4096))
        (source / 'licenses/streaming-fixture').write_bytes(entropy + b'\x00' * (3 * 1024 * 1024))
        manifest, files = inspect_provider(source, metadata)
        gzip_path = self.gzip_provider(source, manifest, files, 'streaming.gz')
        plain = gzip.decompress(gzip_path.read_bytes())
        for encoding, data in (('gzip', gzip_path.read_bytes()), ('xz', lzma.compress(plain))):
            self.assertGreater(len(data), 65536)
            path = self.root / ('streaming-' + encoding)
            path.write_bytes(data)
            verify_archive(path, manifest)

    def test_archive_compression_checksums_eof_and_trailing_data_are_checked(self):
        source, metadata = self.provider()
        manifest, files = inspect_provider(source, metadata)
        original = self.gzip_provider(source, manifest, files, 'healthy.tar.gz')
        plain = gzip.decompress(original.read_bytes())
        for encoding, encoded in (('gzip', gzip.compress(plain)), ('xz', lzma.compress(plain, check=lzma.CHECK_CRC32))):
            # Single-block XZ CRC32 is immediately before the index. Its footer
            # records the index size in four-byte units, excluding one unit.
            check_offset = -8 if encoding == 'gzip' else -12 - (int.from_bytes(encoded[-8:-4], 'little') + 1) * 4 - 1
            changed = bytearray(encoded)
            changed[check_offset] ^= 1
            for failure, data in (('checksum', bytes(changed)),
                                  ('truncated', encoded[:-4]), ('trailing', encoded + b'Unexpected trailing bytes'),
                                  ('concatenated', encoded + encoded)):
                path = self.root / (encoding + '-' + failure)
                path.write_bytes(data)
                with self.assertRaises(ReleaseError, msg=encoding + ':' + failure):
                    verify_archive(path, manifest)

    def test_archive_tar_end_and_regular_member_padding_are_checked(self):
        source, metadata = self.provider()
        manifest, files = inspect_provider(source, metadata)
        original = self.gzip_provider(source, manifest, files, 'healthy.tar.gz')
        plain = gzip.decompress(original.read_bytes())
        with tarfile.open(fileobj=io.BytesIO(plain), mode='r:') as archive:
            entries = list(archive)
            end = archive.offset
            member = next(item for item in entries if item.name == 'bin/wine')
        changed = bytearray(plain)
        changed[member.offset_data + member.size] = ord('X')
        variants = {'member-padding': bytes(changed), 'nonzero-end': plain[:-1] + b'X',
                    'missing-end': plain[:end], 'single-end-block': plain[:end + 512], 'unaligned-end': plain[:-1],
                    'malformed-later-header': plain[:end] + b'X' * 512 + plain[end + 512:]}
        for name, data in variants.items():
            path = self.root / (name + '.gz')
            path.write_bytes(gzip.compress(data))
            with self.assertRaises(ReleaseError, msg=name): verify_archive(path, manifest)

    def test_archive_decoded_bytes_and_xz_decoder_memory_are_bounded(self):
        source, metadata = self.provider()
        manifest, files = inspect_provider(source, metadata)
        path = self.gzip_provider(source, manifest, files, 'healthy.tar.gz')
        with patch.object(package_provider, 'MAX_ARCHIVE_BYTES', 1024):
            with self.assertRaisesRegex(ReleaseError, 'decoded byte limit'): verify_archive(path, manifest)
        with patch.object(package_provider, 'MAX_ARCHIVE_BYTES', len(path.read_bytes()) - 1):
            with self.assertRaisesRegex(ReleaseError, 'compressed byte limit'): verify_archive(path, manifest)
        xz = self.root / 'healthy.tar.xz'
        xz.write_bytes(lzma.compress(gzip.decompress(path.read_bytes())))
        with patch.object(package_provider, 'MAX_XZ_MEMORY_BYTES', 1024):
            with self.assertRaisesRegex(ReleaseError, 'compression/checksum'): verify_archive(xz, manifest)

    def test_archive_normal_pax_long_paths_keep_exact_inventory_contract(self):
        source, metadata = self.provider()
        notice = source / 'licenses' / ('long-notice-' * 15 + '.txt')
        notice.write_text('Synthetic long-path notice')
        manifest, files = inspect_provider(source, metadata)
        path = self.gzip_provider(source, manifest, files, 'valid-pax.tar.gz')
        verify_archive(path, manifest)

    def test_archive_duplicate_missing_manifest_and_mode_changes_are_rejected(self):
        source, metadata = self.provider()
        manifest, files = inspect_provider(source, metadata)
        original = self.gzip_provider(source, manifest, files, 'inventory-original.gz')
        plain = gzip.decompress(original.read_bytes())
        with tarfile.open(fileobj=io.BytesIO(plain), mode='r:') as archive:
            entries = list(archive)
            end = archive.offset
        wine = next(item for item in entries if item.name == 'bin/wine')
        notice = next(item for item in entries if item.name == 'licenses/NOTICE')
        notice_end = notice.offset_data + ((notice.size + 511) // 512) * 512
        wine.mode = 0o644
        variants = {'duplicate': plain[:end] + plain[notice.offset:notice_end] + plain[end:],
                    'missing': plain[:notice.offset] + plain[notice_end:],
                    'manifest': plain.replace(b'"Fixture"', b'"FixturE"', 1),
                    'mode': plain[:wine.offset] + wine.tobuf() + plain[wine.offset_data:]}
        for name, data in variants.items():
            path = self.root / (name + '-inventory.gz')
            path.write_bytes(gzip.compress(data))
            with self.assertRaises(ReleaseError, msg=name): verify_archive(path, manifest)

    def test_native_provider_metadata_is_scoped_and_sources_are_inventoried(self):
        source, metadata = self.provider()
        metadata.update(environment={'WINELOADERNOEXEC': '1'}, relativeEnvironment={'WINELOADER': ['bin/wine']},
                        graphicsCapabilities=['dxmt-d3d11-metal'])
        inspect_provider(source, metadata)
        metadata['environment']['DYLD_INSERT_LIBRARIES'] = '/outside/library'
        with self.assertRaises(ReleaseError): inspect_provider(source, metadata)

    def test_malformed_and_stale_update_metadata_are_rejected(self):
        source, metadata = self.provider()
        receipt = package(source, self.root / 'provider-package', metadata)
        path = self.root / 'provider-package' / receipt['archive']
        value = payload(receipt['provider'], path, 'https://updates.example.test/provider.tar.xz',
                        '2026-10-11T12:00:00Z', '2026-10-12T12:00:00Z')
        now = datetime(2026, 10, 11, 13, tzinfo=timezone.utc)
        verify_payload(value, now)
        with self.assertRaises(ReleaseError): verify_payload(value, datetime(2026, 10, 13, tzinfo=timezone.utc))
        with self.assertRaises(ReleaseError): verify_payload(value, datetime(2026, 10, 10, tzinfo=timezone.utc))
        with self.assertRaises(ReleaseError): payload(receipt['provider'], path, 'http://updates.example.test/a',
                                                    '2026-10-11T12:00:00Z', '2026-10-12T12:00:00Z')

    def test_update_archive_rejects_unlisted_member_without_extracting(self):
        source, metadata = self.provider()
        manifest, _ = inspect_provider(source, metadata)
        path = self.root / 'malformed.tar.xz'
        with tarfile.open(path, 'w:xz') as packaged:
            member = tarfile.TarInfo('../outside')
            member.size = 4
            packaged.addfile(member, io.BytesIO(b'data'))
        with self.assertRaises(ReleaseError): verify_archive(path, manifest)
        self.assertFalse((self.root / 'outside').exists())

    def test_update_signing_plan_does_not_read_private_key_or_write_envelope(self):
        source, metadata = self.provider()
        manifest, _ = inspect_provider(source, metadata)
        now = datetime.now(timezone.utc)
        value = {'schemaVersion': 1, 'issuedAt': now.isoformat(), 'expiresAt': (now + timedelta(days=1)).isoformat(),
                 'provider': manifest, 'archiveURL': 'https://updates.example.test/runtime.tar.xz', 'archiveSHA256': '0' * 64}
        public_key = self.root / 'public.raw'
        public_key.write_bytes(bytes(range(32)))
        missing_private_key = self.root / 'not-created-private.pem'
        destination = self.root / 'signed-envelope.json'
        with patch('subprocess.check_output', side_effect=AssertionError('Unexpected external call')), \
             patch('subprocess.run', side_effect=AssertionError('Unexpected external call')), \
             patch('tempfile.TemporaryDirectory', side_effect=AssertionError('Unexpected scratch/cache creation')):
            report = sign(value, missing_private_key, public_key, destination)
        self.assertFalse(report['executed'])
        self.assertFalse(destination.exists())
        self.assertEqual(report['keyID'], hashlib.sha256(public_key.read_bytes()).hexdigest())

    def application_update(self):
        app = self.application()
        destination = self.root / 'GameBridge.zip'
        archive(app, destination)
        now = datetime.now(timezone.utc)
        value = app_update_payload(app, destination, 'https://updates.example.test/GameBridge.zip',
                                   now.isoformat(), (now + timedelta(days=1)).isoformat(), now)
        return app, destination, value, now

    def test_application_update_binds_identity_manifest_version_and_expiry(self):
        _, destination, value, now = self.application_update()
        verify_app_archive(destination, value, now)
        wrong_identity = dict(value, bundleIdentifier='org.other.App')
        with self.assertRaises(ReleaseError): verify_app_payload(wrong_identity, now)
        wrong_version = dict(value, version='0.4.0')
        with self.assertRaises(ReleaseError): verify_app_payload(wrong_version, now)
        with self.assertRaises(ReleaseError): verify_app_payload(value, now + timedelta(days=2))
        with self.assertRaises(ReleaseError): verify_app_payload(value, now - timedelta(minutes=10))
        with self.assertRaises(ReleaseError): verify_app_payload(dict(value, notarized=True), now)

    def test_application_update_rejects_tampered_archive_and_changed_bundle_manifest(self):
        app, destination, value, now = self.application_update()
        changed_manifest = json.loads(json.dumps(value))
        changed_manifest['bundleManifest']['files'][0]['sha256'] = '0' * 64
        with self.assertRaises(ReleaseError): verify_app_archive(destination, changed_manifest, now)
        executable = app / 'Contents/MacOS/GameBridge'
        executable.write_bytes(executable.read_bytes() + b'changed candidate bytes')
        modified = self.root / 'modified'
        modified.mkdir()
        archive(app, modified / 'GameBridge.zip')
        with self.assertRaises(ReleaseError): verify_app_archive(modified / 'GameBridge.zip', value, now)

    def test_application_update_rejects_traversal_even_with_matching_archive_hash(self):
        _, destination, value, now = self.application_update()
        with zipfile.ZipFile(destination, 'a') as packaged:
            item = zipfile.ZipInfo('../outside')
            item.create_system = 3
            item.external_attr = 0o100644 << 16
            packaged.writestr(item, b'fixture')
        changed = dict(value, archiveSHA256=hashlib.sha256(destination.read_bytes()).hexdigest())
        with self.assertRaises(ReleaseError): verify_app_archive(destination, changed, now)
        self.assertFalse((self.root / 'outside').exists())

    def test_application_update_signing_defaults_to_plan_without_private_key_access(self):
        _, _, value, _ = self.application_update()
        public_key = self.root / 'public.raw'
        public_key.write_bytes(bytes(range(32)))
        destination = self.root / 'app-update.json'
        with patch('subprocess.check_output', side_effect=AssertionError('Unexpected external call')), \
             patch('subprocess.run', side_effect=AssertionError('Unexpected external call')), \
             patch('tempfile.TemporaryDirectory', side_effect=AssertionError('Unexpected scratch/cache creation')):
            report = sign(value, self.root / 'absent-private.pem', public_key, destination,
                          validator=verify_app_payload, operation='sign-application-update')
        self.assertFalse(report['executed'])
        self.assertEqual(report['operation'], 'sign-application-update')
        self.assertFalse(destination.exists())

    def fixture_ed25519_keys(self, der=False):
        # A public RFC 8032 test-vector seed is synthetic fixture data, never a release key.
        seed = bytes.fromhex('9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60')
        private_der = bytes.fromhex('302e020100300506032b657004220420') + seed
        private_key = self.root / ('fixture-private.der' if der else 'fixture-private.pem')
        if der: private_key.write_bytes(private_der)
        else:
            private_key.write_text('-----BEGIN PRIVATE KEY-----\n' + base64.b64encode(private_der).decode() +
                                   '\n-----END PRIVATE KEY-----\n')
        public_key = self.root / 'fixture-public.raw'
        public_key.write_bytes(bytes.fromhex('d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a'))
        return private_key, public_key

    def test_application_update_signature_rejects_tampering_and_untrusted_identity(self):
        _, _, value, now = self.application_update()
        private_key, public_key = self.fixture_ed25519_keys()
        destination = self.root / 'app-update.json'
        report = sign(value, private_key, public_key, destination, execute=True,
             validator=verify_app_payload, operation='sign-application-update')
        if sys.platform == 'darwin': self.assertEqual(report['backend'], 'cryptokit')
        envelope = json.loads(destination.read_text())
        verify(envelope, public_key, now=now, validator=verify_app_payload)
        tampered_value = dict(value, archiveSHA256='0' * 64)
        tampered = dict(envelope, payload=base64.b64encode(canonical_json(tampered_value)).decode())
        with self.assertRaises(subprocess.SubprocessError):
            verify(tampered, public_key, now=now, validator=verify_app_payload)
        untrusted_key = self.root / 'untrusted.raw'
        untrusted_key.write_bytes(bytes(range(32)))
        with self.assertRaises(ReleaseError):
            verify(envelope, untrusted_key, now=now, validator=verify_app_payload)

    def test_system_crypto_accepts_public_rfc8032_signature_vector(self):
        private_key, public_key = self.fixture_ed25519_keys(der=True)
        selected, executable = select_backend()
        expected = bytes.fromhex('e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155'
                                 '5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b')
        verify_message(b'', expected, public_key.read_bytes(), selected, executable)
        # Repeated signing on this host yielded different valid bytes. Require
        # validity, not byte equality with the published test signature.
        signature = sign_message(b'', private_key, public_key.read_bytes(), selected, executable)
        self.assertEqual(len(signature), 64)
        verify_message(b'', signature, public_key.read_bytes(), selected, executable)

    def test_runtime_update_real_signature_rejects_tampering_and_wrong_signing_key(self):
        source, metadata = self.provider()
        manifest, _ = inspect_provider(source, metadata)
        now = datetime.now(timezone.utc)
        value = {'schemaVersion': 1, 'issuedAt': now.isoformat(), 'expiresAt': (now + timedelta(days=1)).isoformat(),
                 'provider': manifest, 'archiveURL': 'https://updates.example.test/runtime.tar.xz', 'archiveSHA256': '0' * 64}
        private_key, public_key = self.fixture_ed25519_keys()
        destination = self.root / 'runtime-update.json'
        sign(value, private_key, public_key, destination, execute=True)
        envelope = json.loads(destination.read_text())
        verify(envelope, public_key, now=now)
        tampered = dict(envelope, payload=base64.b64encode(canonical_json(dict(value, archiveSHA256='1' * 64))).decode())
        with self.assertRaises(subprocess.SubprocessError): verify(tampered, public_key, now=now)
        untrusted_key = self.root / 'untrusted.raw'
        untrusted_key.write_bytes(bytes(range(32)))
        rejected_output = self.root / 'rejected-update.json'
        with self.assertRaises(subprocess.SubprocessError):
            sign(value, private_key, untrusted_key, rejected_output, execute=True)
        self.assertFalse(rejected_output.exists())

    @unittest.skipUnless(sys.platform == 'darwin', 'Strict PKCS8 helper is a macOS backend')
    def test_cryptokit_rejects_wrong_algorithm_trailing_der_and_encrypted_pem(self):
        private_key, public_key = self.fixture_ed25519_keys(der=True)
        original = private_key.read_bytes()
        malformed = (original[:11] + b'\x6e' + original[12:], original + b'\x00',
                     b'-----BEGIN ENCRYPTED PRIVATE KEY-----\n' + base64.b64encode(original) +
                     b'\n-----END ENCRYPTED PRIVATE KEY-----\n')
        for data in malformed:
            private_key.write_bytes(data)
            with self.assertRaises(subprocess.SubprocessError):
                sign_message(b'fixture', private_key, public_key.read_bytes(), 'cryptokit', 'openssl')

    def test_explicit_openssl_signing_plan_preserves_override_without_tools(self):
        _, _, value, _ = self.application_update()
        _, public_key = self.fixture_ed25519_keys()
        with patch('subprocess.run', side_effect=AssertionError('Unexpected external call')), \
             patch('subprocess.check_output', side_effect=AssertionError('Unexpected external call')), \
             patch('tempfile.TemporaryDirectory', side_effect=AssertionError('Unexpected scratch/cache creation')):
            report = sign(value, self.root / 'absent-private.pem', public_key, self.root / 'unused.json',
                          openssl='/synthetic/openssl', validator=verify_app_payload)
        self.assertEqual(report['backend'], 'openssl')
        self.assertTrue(all(command[0] == '/synthetic/openssl' for command in report['commands']))
        self.assertFalse(report['executed'])

    def test_update_public_key_contract_rejects_spki_and_trailing_bytes_without_tools(self):
        _, _, value, _ = self.application_update()
        _, public_key = self.fixture_ed25519_keys()
        original = public_key.read_bytes()
        with patch('subprocess.run', side_effect=AssertionError('Unexpected external call')):
            for encoding in (PUBLIC_DER_PREFIX + original, original + b'\x00', original[:-1]):
                public_key.write_bytes(encoding)
                with self.assertRaises(ReleaseError):
                    sign(value, self.root / 'absent-private.pem', public_key, self.root / 'unused.json',
                         validator=verify_app_payload)


if __name__ == '__main__':
    unittest.main()

"""Synthetic source-materials fixtures. No native binaries/builds/accounts."""
import hashlib
import io
import json
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest.mock import patch

import prepare_native_sources as materials
from release_common import ReleaseError


class NativeSourceTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def test_source_inventory_excludes_vcs_and_refuses_escaping_links(self):
        source = self.root / 'source'
        (source / '.git').mkdir(parents=True)
        (source / '.git/config').write_text('Synthetic VCS configuration, must not copy')
        (source / 'LICENSE').write_text('Synthetic notice')
        (source / 'code.c').write_text('int fixture;')
        (source / 'generated.o').write_bytes(b'Synthetic object, must not copy')
        found = {name for name, _ in materials.source_files(source)}
        self.assertEqual(found, {'LICENSE', 'code.c'})
        (self.root / 'outside').write_text('Synthetic outside file')
        (source / 'escape').symlink_to('../outside')
        with self.assertRaises(ReleaseError): materials.source_files(source)
        self.assertEqual((self.root / 'outside').read_text(), 'Synthetic outside file')

    def test_output_overlap_is_rejected_before_inventory_or_writes(self):
        lab = self.root / 'lab'
        lab.mkdir()
        (lab / 'preserve').write_text('Original')
        with patch.object(materials, 'inventory', side_effect=AssertionError('Unexpected source read')):
            for output in (lab, lab / 'new-output', self.root):
                with self.assertRaises(ReleaseError): materials.prepare(lab, output)
        self.assertEqual((lab / 'preserve').read_text(), 'Original')
        self.assertFalse((lab / 'new-output').exists())

    def fixture(self):
        project, lab = self.root / 'project', self.root / 'lab'
        recipes = project / 'EnginePrototype/wine-fex'
        recipes.mkdir(parents=True)
        (recipes / 'patches').mkdir()
        (recipes / 'patches/candidate.patch').write_text('Synthetic patch\n')
        (recipes / 'patches/candidate.json').write_text('{"baseSHA256":"synthetic"}\n')
        for name in ('build-native-provider.py', 'build-host-libs.py', 'build-llvm.py', 'build-wine.py',
                     'build-fex.py', 'build-dxmt.py', 'native_support.py', 'process_group.py', 'build_snapshot.py', 'prepare-native-provider.py'):
            (recipes / name).write_text('# Synthetic build recipe\n')
        (project / 'Release').mkdir()
        (project / 'Release/NATIVE-SOURCE-PROVENANCE.md').write_text('Synthetic provenance\n')
        for name in ('wine-11.18', 'FEX', 'dxmt'):
            source = lab / 'sources' / name
            source.mkdir(parents=True)
            (source / 'LICENSE').write_text('Synthetic ' + name + ' notice\n')
            (source / 'code.c').write_text('/* Synthetic inline notice */\nint fixture;\n')
            (source / '.git').mkdir()
            (source / '.git/config').write_text('Synthetic omitted VCS config')
        (lab / 'sources/dxmt/src/util').mkdir(parents=True)
        (lab / 'sources/dxmt/src/util/dxvk.LICENSE').write_text('Synthetic complete derived utility notice')
        (lab / 'sources/FEX/UNLICENSE').write_text('Synthetic unlicense text')
        toolchain = lab / 'toolchains/llvm-mingw-20260908-ucrt-macos-universal'
        toolchain.mkdir(parents=True)
        (toolchain / 'LICENSE.TXT').write_text('Synthetic compiler notice')
        mingw = toolchain / 'aarch64-w64-mingw32/share/mingw32'
        mingw.mkdir(parents=True)
        (mingw / 'COPYING.MinGW-w64-runtime.txt').write_text('Synthetic runtime notice')
        downloads = lab / 'downloads/host'
        downloads.mkdir(parents=True)
        path = downloads / 'fixture-1.tar.xz'
        with tarfile.open(path, 'w:xz') as archive:
            content = b'Synthetic original source license\n'
            item = tarfile.TarInfo('fixture-1/LICENSE')
            item.size = len(content)
            archive.addfile(item, io.BytesIO(content))
        return project, lab, path

    def test_capture_keeps_source_hashes_receipt_binding_and_unresolved_gates(self):
        project, lab, archive = self.fixture()
        receipt = self.root / 'build-state.json'
        receipt.write_text(json.dumps({'state': 'passed', 'output': '/Users/synthetic/build',
                                       'environment': {'SYNTHETIC': 'must omit'}, 'access_token': 'synthetic',
                                       'api_key': 'synthetic', 'private_key': 'synthetic', 'Authorization': 'synthetic'}))
        original_hash = hashlib.sha256(receipt.read_bytes()).hexdigest()
        output = self.root / 'materials'
        with patch.object(materials, 'PROJECT', project), \
             patch.object(materials, 'HOST_ARCHIVES', {'fixture-1.tar.xz': hashlib.sha256(archive.read_bytes()).hexdigest()}), \
             patch.object(materials, 'HOST_NOTICES', {'fixture-1.tar.xz': ['LICENSE']}), \
             patch.object(materials, 'INLINE_NOTICES', {'fex': ['code.c']}):
            report = materials.prepare(lab, output, snapshots=True, receipts=[receipt])
        self.assertTrue(report['sourceSnapshotsIncluded'])
        self.assertFalse(report['sourceClosureEstablished'])
        self.assertFalse(report['publicReleaseReady'])
        self.assertFalse(report['runtimeExecuted'])
        self.assertEqual(report['boundReceipts'][0]['sha256'], original_hash)
        self.assertEqual((output / 'Notices/host/fixture-1/LICENSE').read_bytes(), b'Synthetic original source license\n')
        self.assertEqual((output / 'Sources/fex/code.c').read_bytes(), (lab / 'sources/FEX/code.c').read_bytes())
        self.assertFalse((output / 'Sources/fex/.git').exists())
        copied_receipt = json.loads((output / 'Build/receipts/0-build-state.json').read_text())
        self.assertEqual(copied_receipt['originalSHA256'], original_hash)
        self.assertEqual(copied_receipt['receipt']['environment'], '<redacted>')
        for name in ('access_token', 'api_key', 'private_key', 'Authorization'):
            self.assertEqual(copied_receipt['receipt'][name], '<redacted>')
        self.assertNotIn('/Users/', (output / 'Build/receipts/0-build-state.json').read_text())
        for item in report['files']:
            self.assertEqual(hashlib.sha256((output / item['path']).read_bytes()).hexdigest(), item['sha256'])

    def test_notice_suffix_is_captured_without_source_snapshot(self):
        project, lab, archive = self.fixture()
        output = self.root / 'notices-only'
        with patch.object(materials, 'PROJECT', project), \
             patch.object(materials, 'HOST_ARCHIVES', {'fixture-1.tar.xz': hashlib.sha256(archive.read_bytes()).hexdigest()}), \
             patch.object(materials, 'HOST_NOTICES', {'fixture-1.tar.xz': ['LICENSE']}), \
             patch.object(materials, 'INLINE_NOTICES', {'fex': ['code.c']}):
            report = materials.prepare(lab, output)
        self.assertEqual((output / 'Notices/dxmt/src/util/dxvk.LICENSE').read_text(),
                         'Synthetic complete derived utility notice')
        self.assertFalse(report['sourceSnapshotsIncluded'])
        self.assertFalse((output / 'Sources').exists())
        self.assertEqual((output / 'Notices/fex/UNLICENSE').read_text(), 'Synthetic unlicense text')
        self.assertTrue((output / 'Build/recipes/build_snapshot.py').exists())
        self.assertTrue((output / 'Build/patches/candidate.json').exists())

    def test_resolved_source_alias_overlap_is_rejected_without_source_mutation(self):
        project, lab, archive = self.fixture()
        fex = lab / 'sources/FEX'
        outside = self.root / 'redirected-source'
        fex.rename(outside)
        fex.symlink_to(outside, target_is_directory=True)
        with patch.object(materials, 'PROJECT', project), \
             patch.object(materials, 'HOST_ARCHIVES', {'fixture-1.tar.xz': hashlib.sha256(archive.read_bytes()).hexdigest()}), \
             patch.object(materials, 'HOST_NOTICES', {'fixture-1.tar.xz': ['LICENSE']}), \
             patch.object(materials, 'INLINE_NOTICES', {'fex': ['code.c']}):
            with self.assertRaises(ReleaseError): materials.prepare(lab, outside / 'unsafe-output')
        self.assertFalse((outside / 'unsafe-output').exists())
        self.assertEqual((outside / 'code.c').read_text(), '/* Synthetic inline notice */\nint fixture;\n')

    def test_archive_replacement_after_inventory_is_rejected_before_notice_read(self):
        project, lab, archive = self.fixture()
        output = self.root / 'rejected-capture'
        original_inventory = materials.inventory
        def changed_inventory(*args, **kwargs):
            result = original_inventory(*args, **kwargs)
            archive.write_bytes(b'Replaced synthetic archive after pin check')
            return result
        with patch.object(materials, 'PROJECT', project), \
             patch.object(materials, 'HOST_ARCHIVES', {'fixture-1.tar.xz': hashlib.sha256(archive.read_bytes()).hexdigest()}), \
             patch.object(materials, 'HOST_NOTICES', {'fixture-1.tar.xz': ['LICENSE']}), \
             patch.object(materials, 'INLINE_NOTICES', {'fex': ['code.c']}), \
             patch.object(materials, 'inventory', side_effect=changed_inventory):
            with self.assertRaises(ReleaseError): materials.prepare(lab, output)
        self.assertFalse(output.exists())

    def test_source_set_change_during_capture_is_rejected(self):
        project, lab, archive = self.fixture()
        output = self.root / 'rejected-capture'
        original_copy = materials.copy_file
        def changed_copy(source, destination):
            result = original_copy(source, destination)
            (lab / 'sources/FEX/new-source.c').write_text('Changed while capture was in progress')
            return result
        with patch.object(materials, 'PROJECT', project), \
             patch.object(materials, 'HOST_ARCHIVES', {'fixture-1.tar.xz': hashlib.sha256(archive.read_bytes()).hexdigest()}), \
             patch.object(materials, 'HOST_NOTICES', {'fixture-1.tar.xz': ['LICENSE']}), \
             patch.object(materials, 'INLINE_NOTICES', {'fex': ['code.c']}), \
             patch.object(materials, 'copy_file', side_effect=changed_copy):
            with self.assertRaises(ReleaseError): materials.prepare(lab, output, snapshots=True)
        self.assertFalse(output.exists())

    def test_provider_archive_is_bound_to_receipt_and_not_copied_as_source(self):
        project, lab, archive = self.fixture()
        provider = self.root / 'provider.tar.gz'
        provider.write_bytes(b'Synthetic provider archive bytes; never executed')
        digest = hashlib.sha256(provider.read_bytes()).hexdigest()
        receipt = self.root / 'provider.package-result.json'
        receipt.write_text(json.dumps({'archive_sha256': digest, 'archive_bytes': provider.stat().st_size}))
        with patch.object(materials, 'PROJECT', project), \
             patch.object(materials, 'HOST_ARCHIVES', {'fixture-1.tar.xz': hashlib.sha256(archive.read_bytes()).hexdigest()}), \
             patch.object(materials, 'HOST_NOTICES', {'fixture-1.tar.xz': ['LICENSE']}), \
             patch.object(materials, 'INLINE_NOTICES', {'fex': ['code.c']}):
            report = materials.prepare(lab, self.root / 'source-materials', receipts=[receipt],
                                       provider_archive=provider, recipe_note='Recipe has later status edits; no reproducibility claim')
            self.assertEqual(report['providerArchiveBinding']['sha256'], digest)
            self.assertEqual(report['providerArchiveBinding']['matchingReceiptSHA256'], [hashlib.sha256(receipt.read_bytes()).hexdigest()])
            self.assertFalse(report['providerArchiveBinding']['archiveCopied'])
            self.assertNotIn('provider.tar.gz', {Path(item['path']).name for item in report['files']})
            provider.write_bytes(b'Changed synthetic archive')
            with self.assertRaises(ReleaseError):
                materials.prepare(lab, self.root / 'rejected-capture', receipts=[receipt], provider_archive=provider)
        self.assertFalse((self.root / 'rejected-capture').exists())

    def test_available_cc0_text_is_reported_instead_of_missing(self):
        project, lab, archive = self.fixture()
        llvm = self.root / 'llvm-source'
        notice = llvm / 'llvm/lib/Support/BLAKE3/LICENSE'
        notice.parent.mkdir(parents=True)
        notice.write_text('CC0 1.0 Universal\nSynthetic legal-text fixture, not a release license\nApache License\n')
        with patch.object(materials, 'PROJECT', project), \
             patch.object(materials, 'HOST_ARCHIVES', {'fixture-1.tar.xz': hashlib.sha256(archive.read_bytes()).hexdigest()}), \
             patch.object(materials, 'INLINE_NOTICES', {'fex': ['code.c']}):
            report, _, _ = materials.inventory(lab, llvm_source=llvm)
        self.assertEqual(report['availableLicenseTexts'][0]['licenseID'], 'CC0-1.0')
        self.assertEqual(report['availableLicenseTexts'][0]['materialPath'], 'Notices/llvm15/llvm/lib/Support/BLAKE3/LICENSE')
        self.assertEqual(report['availableLicenseTexts'][0]['sha256'], hashlib.sha256(notice.read_bytes()).hexdigest())
        self.assertFalse(any('CC0' in item for item in report['missingOrUnresolved']))
        self.assertFalse(report['sourceClosureEstablished'])


if __name__ == '__main__': unittest.main()

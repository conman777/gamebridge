#!/usr/bin/env python3
"""Offline native source/notices recipe. No builds, downloads or runtime execution.

Default is a read-only inventory. --prepare writes a new local materials folder;
--snapshot-sources also captures the specified preferred source trees. This
never declares source/license closure or public redistribution readiness.
"""
import sys
sys.dont_write_bytecode = True

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import tarfile
import tempfile

from package_app import plain_destination
from release_common import ReleaseError, canonical_json, contained_file, relative_path, sha256, write_json


HOST_ARCHIVES = {
    'gmp-6.3.0.tar.xz': 'a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898',
    'nettle-4.0.tar.gz': '3addbc00da01846b232fb3bc453538ea5468da43033f21bb345cb1e9073f5094',
    'gnutls-3.8.13.tar.xz': 'ffed8ec1bf09c2426d4f14aae377de4753b53e537d685e604e99a8b16ca9c97e',
    'freetype-2.14.3.tar.xz': '36bc4f1cc413335368ee656c42afca65c5a3987e8768cc28cf11ba775e785a5f',
}
TOOLCHAIN_ARCHIVE = 'llvm-mingw-20260908-ucrt-macos-universal.tar.xz'
TOOLCHAIN_SHA256 = 'd1dc5d1ecf3a3ced5ed5544c72f1acd0c8e84eb3024d520ecc6b143eec62a149'
HOST_NOTICES = {
    'gmp-6.3.0.tar.xz': ['COPYING', 'COPYINGv2', 'COPYINGv3', 'COPYING.LESSERv3', 'README'],
    'nettle-4.0.tar.gz': ['COPYINGv2', 'COPYINGv3', 'COPYING.LESSERv3', 'nettle.texinfo'],
    'gnutls-3.8.13.tar.xz': ['COPYING', 'COPYING.LESSERv2', 'README.md', 'lib/inih/LICENSE.txt',
                          'lib/crau/LICENSE', 'lib/crau/UNLICENSE'],
    'freetype-2.14.3.tar.xz': ['LICENSE.TXT', 'docs/FTL.TXT', 'docs/GPLv2.TXT',
                             'src/bdf/README', 'src/pcf/README'],
}
INLINE_NOTICES = {
    'fex': ['External/SoftFloat-3e/include/SoftFloat-3e/softfloat.h',
            'Source/Windows/include/winnt.h', 'Source/Windows/include/winternl.h',
            'Source/Windows/include/wine/debug.h', 'Source/Windows/include/wine/unixlib.h',
            'Source/Windows/Common/CRT/Musl/exp_data.c', 'Source/Windows/Common/CRT/Musl/strtoimax.c'],
    'dxmt': ['include/tl/generator.hpp', 'src/util/util_svector.hpp',
             'libs/DXBCParser/ShaderBinary.cpp'],
}
SKIP_DIRECTORIES = {'.git', '.hg', '.svn', '__pycache__', '.deps', '.libs', 'CMakeFiles', 'autom4te.cache'}
SKIP_FILES = {'CMakeCache.txt', 'build.ninja', '.ninja_deps', '.ninja_log', 'config.log', 'config.status'}
BUILD_SUFFIXES = {'.o', '.obj', '.a', '.so', '.dylib', '.dll', '.exe', '.pyc'}
MAX_FILES = 200000
MAX_TOTAL_BYTES = 4 * 1024 * 1024 * 1024
MAX_FILE_BYTES = 512 * 1024 * 1024
PROJECT = Path(__file__).resolve().parents[1]


def source_files(root):
    root = Path(root).resolve(strict=True)
    files, total = [], 0
    for directory, dirs, names in os.walk(root, followlinks=False):
        dirs[:] = sorted(name for name in dirs if name not in SKIP_DIRECTORIES)
        for name in dirs:
            if (Path(directory) / name).is_symlink():
                raise ReleaseError('Source directory symlinks are not snapshotted')
        for name in sorted(names):
            if name in SKIP_DIRECTORIES or name in SKIP_FILES or Path(name).suffix.lower() in BUILD_SUFFIXES:
                continue
            file = Path(directory) / name
            path = file.relative_to(root).as_posix()
            relative_path(path)
            contained_file(root, path)
            size = file.stat().st_size
            total += size
            if len(files) >= MAX_FILES or size > MAX_FILE_BYTES or total > MAX_TOTAL_BYTES:
                raise ReleaseError('Source inventory exceeds its size limit')
            files.append((path, file))
    return files


def notice_name(name):
    lowered = name.lower()
    return (any(lowered.startswith(prefix) for prefix in ('license', 'unlicense', 'copying', 'notice', 'copyright'))
            or lowered.endswith(('.license', '.license.txt', '.copying', '.copying.txt')) or lowered == 'authors')


def inventory(lab, build_root=None, llvm_source=None, receipts=None, recipes=None, provider_archive=None, recipe_note=None):
    lab = Path(lab).resolve(strict=True)
    sources = Path(build_root).resolve(strict=True) / 'sources' if build_root else lab / 'sources'
    roots = {'wine': sources / 'wine-11.18', 'fex': sources / 'FEX', 'dxmt': sources / 'dxmt'}
    if llvm_source is not None: roots['llvm15'] = Path(llvm_source).resolve(strict=True)
    files, inline, components, archives = [], [], [], []
    for name, root in roots.items():
        if not root.is_dir():
            raise ReleaseError('Required source tree is missing: ' + name)
        entries = source_files(root)
        if not entries: raise ReleaseError('Empty source tree: ' + name)
        components.append({'id': name, 'origin': 'isolated-build-sources' if build_root and name != 'llvm15' else 'supplied-source-tree',
                           'fileCount': len(entries), 'bytes': sum(file.stat().st_size for _, file in entries)})
        for relative, file in entries:
            if notice_name(file.name): files.append(('Notices/' + name + '/' + relative, file))
        for relative in INLINE_NOTICES.get(name, []):
            file = contained_file(root, relative)
            inline.append(('NoticeSources/' + name + '/' + relative, file))
    for name, expected in HOST_ARCHIVES.items():
        file = contained_file(lab, 'downloads/host/' + name)
        actual = sha256(file)
        if actual != expected: raise ReleaseError('Host source archive does not match repository pin: ' + name)
        archives.append({'name': name, 'sha256': actual, 'bytes': file.stat().st_size,
                         'pinVerified': True, 'upstreamSignatureVerified': False})
        files.append(('Upstream/host/' + name, file))
    toolchain = lab / 'toolchains/llvm-mingw-20260908-ucrt-macos-universal'
    toolchain_archive = lab / 'downloads' / TOOLCHAIN_ARCHIVE
    toolchain_record = {'name': TOOLCHAIN_ARCHIVE, 'available': toolchain_archive.is_file(), 'sourceArchive': False}
    if toolchain_record['available']:
        toolchain_archive = contained_file(lab, 'downloads/' + TOOLCHAIN_ARCHIVE)
        digest = sha256(toolchain_archive)
        if digest != TOOLCHAIN_SHA256: raise ReleaseError('Compiler binary archive does not match repository pin')
        toolchain_record.update(sha256=digest, bytes=toolchain_archive.stat().st_size, pinVerified=True)
    files.append(('Notices/toolchain/LICENSE.TXT', contained_file(toolchain, 'LICENSE.TXT')))
    mingw = toolchain / 'aarch64-w64-mingw32/share/mingw32'
    for file in sorted(mingw.glob('COPYING*')):
        files.append(('Notices/toolchain/mingw32/' + file.name, contained_file(mingw, file.name)))
    for pattern in ('*.patch', '*.json'):
        for file in sorted((PROJECT / 'EnginePrototype/wine-fex/patches').glob(pattern)):
            files.append(('Build/patches/' + file.name, file))
    for name in ('build-native-provider.py', 'build-host-libs.py', 'build-llvm.py', 'build-wine.py',
                 'build-fex.py', 'build-dxmt.py', 'native_support.py', 'process_group.py', 'build_snapshot.py', 'prepare-native-provider.py'):
        file = contained_file(PROJECT / 'EnginePrototype/wine-fex', name)
        files.append(('Build/recipes/' + name, file))
    for pattern in ('wine-*-source.patch', 'fex-*-source.patch'):
        for file in sorted((lab / 'logs').glob(pattern)):
            files.append(('Build/historical-patches/' + file.name, contained_file(lab / 'logs', file.name)))
    for file in recipes or []:
        file = Path(file).resolve(strict=True)
        if not file.is_file() or file.stat().st_size > 16 * 1024 * 1024:
            raise ReleaseError('Additional recipe must be a bounded regular file')
        files.append(('Build/additional-recipes/' + file.name, file))
    receipt_records = []
    receipt_values = []
    for file in receipts or []:
        file = Path(file).resolve(strict=True)
        if not file.is_file() or file.stat().st_size > 16 * 1024 * 1024:
            raise ReleaseError('Receipt must be a bounded regular JSON file')
        raw = file.read_bytes()
        value = json.loads(raw)
        if not isinstance(value, dict): raise ReleaseError('Receipt requires a JSON object')
        receipt_records.append({'name': file.name, 'sha256': sha256(file), 'bytes': len(raw)})
        receipt_values.append(value)
    archive_binding = None
    if provider_archive is not None:
        archive = Path(provider_archive).resolve(strict=True)
        if not archive.is_file() or archive.stat().st_size > MAX_FILE_BYTES:
            raise ReleaseError('Provider archive must be a bounded regular file')
        digest = sha256(archive)
        matching = [receipt_records[index]['sha256'] for index, value in enumerate(receipt_values)
                    if value.get('archive_sha256', value.get('archiveSHA256')) == digest]
        if not matching: raise ReleaseError('Provider archive SHA256 is not bound by any supplied package receipt')
        archive_binding = {'name': archive.name, 'sha256': digest, 'bytes': archive.stat().st_size,
                           'matchingReceiptSHA256': matching, 'archiveCopied': False}
    if recipe_note is not None and (not isinstance(recipe_note, str) or len(recipe_note) > 4096):
        raise ReleaseError('Recipe capture note must be bounded text')
    available_texts = []
    if 'llvm15' in roots:
        file = roots['llvm15'] / 'llvm/lib/Support/BLAKE3/LICENSE'
        if file.is_file() and file.stat().st_size <= 16 * 1024 * 1024 and b'CC0 1.0 Universal' in file.read_bytes():
            available_texts.append({'licenseID': 'CC0-1.0', 'title': 'CC0 1.0 Universal',
                                    'materialPath': 'Notices/llvm15/llvm/lib/Support/BLAKE3/LICENSE',
                                    'bytes': file.stat().st_size, 'sha256': sha256(file),
                                    'scope': 'Full CC0 text within a combined CC0/Apache2 license file'})
    if any(item['name'] == 'gnutls-3.8.13.tar.xz' for item in archives):
        archive_path = lab / 'downloads/host/gnutls-3.8.13.tar.xz'
        member_path = 'gnutls-3.8.13/lib/extras/licenses/CC0'
        with tarfile.open(archive_path) as archive:
            member = archive.getmember(member_path)
            if not member.isfile() or member.size > 16 * 1024 * 1024:
                raise ReleaseError('Expected bounded CC0 legal text in pinned GnuTLS source archive')
            with archive.extractfile(member) as stream: text = stream.read(member.size + 1)
            if len(text) != member.size or b'Statement of Purpose' not in text or b'CC0' not in text:
                raise ReleaseError('Unidentified CC0 legal text in GnuTLS source archive')
            available_texts.append({'licenseID': 'CC0', 'title': 'CC0 legal text (no version heading)',
                                    'materialPath': 'Upstream/host/gnutls-3.8.13.tar.xz', 'archiveMember': member_path,
                                    'bytes': len(text), 'sha256': hashlib.sha256(text).hexdigest()})
    report = {'schemaVersion': 1, 'kind': 'gamebridge-native-source-materials',
              'sourceClosureEstablished': False, 'publicReleaseReady': False,
              'runtimeExecuted': False, 'inputsEdited': False,
              'sourceSnapshotsIncluded': False, 'components': components, 'hostSourceArchives': archives,
              'toolchainBinaryArchive': toolchain_record,
              'boundReceipts': receipt_records,
              'providerArchiveBinding': archive_binding,
              'recipeCaptureNote': recipe_note,
              'availableLicenseTexts': available_texts,
              'missingOrUnresolved': [
                  'Exact llvm-mingw LLVM23/compiler-rt/libc++/libc++abi/libunwind and MinGW runtime corresponding source/version/build inventory',
                  'Transitive preferred-source/license closure for enabled static/dlopen dependencies',
                  'Owner license choices, source redistribution/relinking/install-information obligations and public release decision']}
    if not available_texts: report['missingOrUnresolved'].append('CC0 legal text was not identified in these supplied source inputs')
    if llvm_source is None: report['missingOrUnresolved'].insert(0, 'LLVM15 preferred source tree was not supplied')
    names = [name for name, _ in files + inline]
    if len(names) != len(set(names)): raise ReleaseError('Duplicate material destination filename')
    return report, roots, files + inline


def copy_file(file, destination):
    before = file.stat()
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(file, destination)
    destination.chmod(0o755 if before.st_mode & 0o111 else 0o644)
    after = file.stat()
    if (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) != (
            after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns) or sha256(file) != sha256(destination):
        raise ReleaseError('Source changed while capturing materials; retry after the build inputs are stable')


def source_fingerprint(root):
    result = {}
    for relative, file in source_files(root):
        before = file.stat()
        digest = sha256(file)
        after = file.stat()
        if (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) != (
                after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
            raise ReleaseError('Source changed while hashing capture inputs')
        result[relative] = {'sha256': digest, 'bytes': before.st_size, 'executable': bool(before.st_mode & 0o111)}
    return result


def redacted_receipt(value, aliases):
    if isinstance(value, dict):
        result = {}
        for key, item in value.items():
            normalized = ''.join(character.lower() for character in key if character.isalnum())
            sensitive = (normalized in ('env', 'environment') or any(word in normalized for word in
                         ('authorization', 'credential', 'password', 'passwd', 'token', 'secret', 'apikey', 'privatekey', 'accesskey')))
            result[key] = '<redacted>' if sensitive else redacted_receipt(item, aliases)
        return result
    if isinstance(value, list): return [redacted_receipt(item, aliases) for item in value]
    if isinstance(value, str):
        for source, replacement in sorted(aliases, key=lambda pair: len(pair[0]), reverse=True):
            value = value.replace(source, replacement)
        if '/Users/' in value or '/home/' in value: return '<machine-local value omitted>'
    return value


def prepare(lab, output, build_root=None, llvm_source=None, snapshots=False, receipts=None, recipes=None,
            provider_archive=None, recipe_note=None):
    output = plain_destination(output).resolve(strict=False)
    # Fixed input locations only; output cannot overlap any source or lab tree.
    input_paths = [Path(lab).resolve(strict=True), PROJECT / 'EnginePrototype/wine-fex']
    if build_root: input_paths.append(Path(build_root).resolve(strict=True))
    if llvm_source: input_paths.append(Path(llvm_source).resolve(strict=True))
    input_paths.extend(Path(file).resolve(strict=True) for file in [*(receipts or []), *(recipes or [])])
    if provider_archive is not None: input_paths.append(Path(provider_archive).resolve(strict=True))
    for source in input_paths:
        if output == source or source in output.parents or output in source.parents:
            raise ReleaseError('Materials output must not overlap source/build inputs')
    if output.exists() or output.is_symlink(): raise ReleaseError('Use a new materials output directory')
    report, roots, copies = inventory(lab, build_root, llvm_source, receipts, recipes, provider_archive, recipe_note)
    roots = {name: Path(root).resolve(strict=True) for name, root in roots.items()}
    for source in roots.values():
        if output == source or source in output.parents or output in source.parents:
            raise ReleaseError('Materials output must not overlap a resolved source tree')
    fingerprints = {name: source_fingerprint(root) for name, root in roots.items()}
    report['sourceTreeSHA256'] = {name: hashlib.sha256(canonical_json(value)).hexdigest() for name, value in fingerprints.items()}
    for item in report['components']:
        value = fingerprints[item['id']]
        item.update(fileCount=len(value), bytes=sum(file['bytes'] for file in value.values()))
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.source-materials-', dir=output.parent) as directory:
        stage = Path(directory) / 'materials'
        stage.mkdir()
        for relative, file in copies:
            copy_file(file, stage / relative)
        for item in report['hostSourceArchives']:
            name = item['name']
            root = name.removesuffix('.tar.xz').removesuffix('.tar.gz')
            if sha256(stage / 'Upstream/host' / name) != HOST_ARCHIVES[name]:
                raise ReleaseError('Captured host source archive no longer matches its pin')
            with tarfile.open(stage / 'Upstream/host' / name) as archive:
                for relative in HOST_NOTICES[name]:
                    member = archive.getmember(root + '/' + relative)
                    if not member.isfile() or member.size > 16 * 1024 * 1024:
                        raise ReleaseError('Expected a bounded ordinary notice file in pinned host archive')
                    with archive.extractfile(member) as stream: content = stream.read(member.size + 1)
                    if len(content) != member.size: raise ReleaseError('Truncated host notice')
                    destination = stage / 'Notices/host' / root / relative
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    destination.write_bytes(content)
        if snapshots:
            for name, root in roots.items():
                for relative, file in source_files(root): copy_file(file, stage / 'Sources' / name / relative)
            report['sourceSnapshotsIncluded'] = True
        aliases = [(str(Path(lab)), '<original-lab>'), (str(Path(lab).resolve()), '<original-lab>'),
                   (str(PROJECT.parent), '<workspace>')]
        if build_root: aliases.extend([(str(Path(build_root)), '<build-root>'), (str(Path(build_root).resolve()), '<build-root>')])
        if llvm_source: aliases.extend([(str(Path(llvm_source)), '<llvm-source>'), (str(Path(llvm_source).resolve()), '<llvm-source>')])
        for index, file in enumerate(receipts or []):
            original = report['boundReceipts'][index]
            if sha256(file) != original['sha256']: raise ReleaseError('Receipt changed during capture')
            redacted = redacted_receipt(json.loads(Path(file).read_bytes()), aliases)
            if sha256(file) != original['sha256']: raise ReleaseError('Receipt changed during capture')
            destination = stage / 'Build/receipts' / (str(index) + '-' + Path(file).name)
            destination.parent.mkdir(parents=True, exist_ok=True)
            write_json(destination, {'originalSHA256': original['sha256'], 'receipt': redacted})
        shutil.copyfile(Path(__file__), stage / 'Build/prepare_native_sources.py')
        shutil.copyfile(PROJECT / 'Release/NATIVE-SOURCE-PROVENANCE.md', stage / 'README.md')
        for name, root in roots.items():
            if source_fingerprint(root) != fingerprints[name]:
                raise ReleaseError('Source contents/file set changed during capture; retry after inputs are stable')
        for relative, file in copies:
            if sha256(file) != sha256(stage / relative):
                raise ReleaseError('Captured notice/recipe/archive source changed during the operation')
        if provider_archive is not None and sha256(provider_archive) != report['providerArchiveBinding']['sha256']:
            raise ReleaseError('Bound provider archive changed during source capture')
        report['files'] = [{'path': file.relative_to(stage).as_posix(), 'sha256': sha256(file),
                            'bytes': file.stat().st_size} for file in sorted(stage.rglob('*')) if file.is_file()]
        write_json(stage / 'source-materials.json', report)
        # Destination must stay new: no replacing unrelated files or source trees.
        if output.exists() or output.is_symlink(): raise ReleaseError('Materials output appeared during capture')
        stage.rename(output)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--lab', type=Path, required=True)
    parser.add_argument('--build-root', type=Path, help='Use this isolated build/source snapshot instead of original Wine/FEX/DXMT trees')
    parser.add_argument('--llvm-source', type=Path, help='Explicit LLVM15 preferred source tree')
    parser.add_argument('--output', type=Path)
    parser.add_argument('--receipt', type=Path, action='append', default=[], help='Bind an exact final build/host/provider JSON receipt hash; copies redact machine paths/environment')
    parser.add_argument('--recipe', type=Path, action='append', default=[], help='Include an additional source build recipe, such as the isolated host build script')
    parser.add_argument('--provider-archive', type=Path, help='Verify/bind actual provider archive SHA against a supplied package receipt without copying the binary archive')
    parser.add_argument('--recipe-note', help='Record limits on how captured recipe versions correspond to executed build work')
    parser.add_argument('--prepare', action='store_true', help='Write a new local source/notices materials folder')
    parser.add_argument('--snapshot-sources', action='store_true', help='Also copy the specified preferred source trees')
    args = parser.parse_args()
    if args.snapshot_sources and not args.prepare: raise ReleaseError('--snapshot-sources requires --prepare')
    if args.prepare:
        if args.output is None: raise ReleaseError('--prepare requires --output')
        report = prepare(args.lab, args.output, args.build_root, args.llvm_source, args.snapshot_sources,
                         args.receipt, args.recipe, args.provider_archive, args.recipe_note)
    else:
        report, _, _ = inventory(args.lab, args.build_root, args.llvm_source, args.receipt, args.recipe,
                                 args.provider_archive, args.recipe_note)
    print(json.dumps(report, sort_keys=True))


if __name__ == '__main__':
    try: main()
    except (ReleaseError, OSError, ValueError, KeyError, tarfile.TarError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)

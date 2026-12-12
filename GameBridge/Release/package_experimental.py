"""Package the opt-in app and the complete source inputs for its Wine host."""
import argparse
import importlib.util
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import zipfile

import build_decoder
import build_dxmt
import build_mullion
from release_common import ReleaseError, sha256
from validate_artifact import PROBES, validate

PROJECT = Path(__file__).resolve().parents[1]
ENGINE = PROJECT / 'EnginePrototype/wine-fex'
SPEC = importlib.util.spec_from_file_location('host_builder', ENGINE / 'build-compat-host.py')
builder = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(builder)


def include_source(archive, source, zstd_source, dxmt_source, mullion_source):
    builder.require_digest(source, builder.ARCHIVE_SHA)
    inputs = [ENGINE / 'build-compat-host.py', ENGINE / 'prepare-native-provider.py',
              ENGINE / 'patches/wine-alpha-host.json', ENGINE / 'patches' / builder.THREAD_PAGES] + [
                  ENGINE / 'patches' / (name + '.patch') for name, _ in builder.SERIES]
    inputs.extend(ENGINE / 'patches' / name for name in build_dxmt.INPUTS)
    inputs.append(build_mullion.PATCH)
    with zipfile.ZipFile(archive, 'a', compression=zipfile.ZIP_DEFLATED) as bundle:
        bundle.write(source, 'Wine-source/wine.tar.gz', compress_type=zipfile.ZIP_STORED)
        bundle.write(zstd_source, 'Wine-source/zstd.tar.gz', compress_type=zipfile.ZIP_STORED)
        bundle.write(dxmt_source, 'Wine-source/dxmt.tar.gz', compress_type=zipfile.ZIP_STORED)
        bundle.write(mullion_source, 'Wine-source/mullion.tar.gz', compress_type=zipfile.ZIP_STORED)
        for item in ('build_decoder.py', 'unpack-driver.c', 'build_dxmt.py', 'build_mullion.py'):
            bundle.write(PROJECT / 'Release' / item, 'Wine-source/Release/' + item)
        for item in inputs:
            bundle.write(item, 'Wine-source/EnginePrototype/wine-fex/' + item.relative_to(ENGINE).as_posix())
        for item in ('compatibility-probe.c', 'metal-readback.c', 'd3d11-stress.c', 'd3d12-window.c',
                     'legacy-window.c', 'ddraw-window.c'):
            bundle.write(ENGINE / item, 'Wine-source/EnginePrototype/wine-fex/' + item)
        bundle.write(PROJECT / 'Tools/compatibility-lab.py', 'Wine-source/Tools/compatibility-lab.py')
        bundle.writestr('Wine-source/README.txt', f"""GameBridge Experimental 0.3.1 build 5

This folder contains Wine {builder.WINE}, its license, all GameBridge
patches used for the five ARM64 host files,
their build script, and checksums.
The original compressed Wine source has SHA-256 {builder.ARCHIVE_SHA}.
Unpack wine.tar.gz to read LICENSE, COPYING.LIB and AUTHORS.
The app also includes GameBridge's Windows diagnostics and a small zstd decoder.
Steam, games and complete graphics translators are downloaded separately.

To rebuild from this folder on Apple silicon with Xcode, Homebrew bison
and freetype, and llvm-mingw 20261202 extracted in ./mingw, run

python3 EnginePrototype/wine-fex/build-compat-host.py --archive wine.tar.gz --mingw mingw/bin --bison "$(brew --prefix bison)/bin" --freetype "$(brew --prefix freetype)" --output rebuilt
python3 Release/build_decoder.py zstd.tar.gz gamebridge-unpack

Choose a new output path with no spaces. The script checks the input
identities, builds the five files and writes rebuilt/host and rebuilt/host.json.
The decoder uses zstd 1.6.0, SHA-256 {build_decoder.SOURCE_SHA256}.

The limited-GPU driver uses DXMT {build_dxmt.REVISION}, SHA-256
{build_dxmt.SOURCE_SHA256}. Its driver source, license, patch and build
script are included here. It uses the original DXMT shader compiler and
cache in the alpha library. Extract the v0.3.0-alpha.1 arm64 ZIP into ./alpha
and build the Wine host first, then run

python3 Release/build_dxmt.py dxmt.tar.gz alpha/GameBridge.app/Contents/Resources/Providers/native-wine-fex-dxmt rebuilt/host winemetal.so

The app installs this driver only for FEX + DXMT on macOS 15 devices
without Apple GPU family 7.

The optional FEX-only Mullion viewport driver (LGPL 2.1 or later) uses revision
{build_mullion.REVISION}, SHA-256 {build_mullion.SOURCE_SHA256}.
Its source, license, patch and build script are included here. Use Xcode
26.6 and the Wine host built above. Download the pinned link input from
https://github.com/dttdrv/mullion/releases/download/v0.5/mullion-v0.5.tar.gz
and run

python3 Release/build_mullion.py mullion.tar.gz mullion-v0.5.tar.gz rebuilt/host viewport.so

Both modified drivers load their own original library as airconv.so for
the compiler and shader cache. Their replacements are separate dynamic
libraries. Rebuild the app from the release tag to use modified binaries.
For a modified build, adjust source pins and patches to match your changes.
""")
    with zipfile.ZipFile(archive) as bundle:
        if bundle.testzip() is not None:
            raise ReleaseError('Experimental archive failed its CRC check')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--host-build', type=Path, required=True)
    parser.add_argument('--zstd-archive', type=Path, required=True)
    parser.add_argument('--dxmt-archive', type=Path, required=True)
    parser.add_argument('--mullion-source', type=Path, required=True)
    parser.add_argument('--mullion-release', type=Path, required=True)
    parser.add_argument('--alpha-provider', type=Path, required=True)
    parser.add_argument('--toolchain', type=Path, required=True)
    parser.add_argument('--wine-archive', type=Path, required=True)
    args = parser.parse_args()
    release = PROJECT / 'dist/release'
    source = release / 'GameBridge.app'
    validate(source, manifest=release / 'GameBridge.manifest.json')
    output = PROJECT / 'dist/experimental'
    output.mkdir(parents=True, exist_ok=True)
    name = 'GameBridge Experimental'
    archive = output / 'GameBridge-0.3.1-experimental.2-arm64.zip'
    with tempfile.TemporaryDirectory(dir=output) as stage:
        app = Path(stage) / (name + '.app')
        shutil.copytree(source, app)
        plist = app / 'Contents/Info.plist'
        info = plistlib.loads(plist.read_bytes())
        info.update(CFBundleIdentifier='org.gamebridge.GameBridge.experimental',
                    CFBundleName=name, CFBundleDisplayName=name,
                    CFBundleShortVersionString='0.3.1', CFBundleVersion='5')
        plist.write_bytes(plistlib.dumps(info))
        resources = app / 'Contents/Resources'
        host = resources / 'WineHost'
        lab = Path(stage).resolve() / 'lab'
        cases = [part for name in PROBES for part in ('--case', Path(name).stem)]
        subprocess.run(['python3', PROJECT / 'Tools/compatibility-lab.py', '--build-only', '--toolchain',
                        args.toolchain, '--output', lab, *cases], check=True)
        probes = resources / 'Diagnostics'
        probes.mkdir()
        hashes = {}
        for filename in PROBES:
            file = probes / filename
            shutil.copyfile(lab / filename, file)
            file.chmod(0o644)
            hashes[filename] = sha256(file)
        receipt = probes / 'probes.json'
        receipt.write_text(json.dumps(hashes, sort_keys=True, indent=2) + '\n')
        shutil.copytree(args.host_build / 'host', host, symlinks=True)
        metal = host / 'winemetal.so'
        dxmt_license = build_dxmt.build(args.dxmt_archive, args.alpha_provider, host, metal)
        files = json.loads((args.host_build / 'host.json').read_text())
        files[build_dxmt.LIBRARY] = dict(sha256=sha256(metal), bytes=metal.stat().st_size, executable=True)
        viewport = host / Path(build_mullion.LIBRARY).name
        mullion_license = build_mullion.build(args.mullion_source, args.mullion_release, host, viewport)
        files[build_mullion.LIBRARY] = dict(sha256=sha256(viewport), bytes=viewport.stat().st_size, executable=True)
        (host / 'host.json').write_text(json.dumps(files, indent=2, sort_keys=True) + '\n')
        decoder = app / 'Contents/MacOS/gamebridge-unpack'
        decoder_license = build_decoder.build(args.zstd_archive, decoder)
        notices = resources / 'THIRD-PARTY-NOTICES.md'
        license_text = (PROJECT.parent / 'LICENSE').read_text()
        wine_license = '\n\n'.join((args.host_build / 'wine' / file).read_text() for file in ('LICENSE', 'COPYING.LIB'))
        # The base launcher's notices describe a package without Wine or
        # graphics libraries. This ZIP ships replacement host files.
        notices.write_text('# GameBridge Experimental\n\n' + license_text +
                           '\n## What is included\n\n'
                           'This test build includes the GameBridge launcher and diagnostic programs, '
                           'five Wine host files, two alternate Metal drivers and a Zstandard decoder. '
                           'The adjacent Wine-source folder contains the four pinned source archives, '
                           'patches, build scripts and instructions. The Notices folder contains '
                           'additional license copies for the available engines.\n\n'
                           'The app downloads complete engines separately when requested. '
                           'The candidate runtime list in distribution-inventory.json refers to those '
                           'separate packages. GameBridge is independent of Valve and the engine projects. '
                           'No Steam client, games or user data are included.\n' +
                           '\n\n## Modified Wine 11.18 host files\n\n' +
                           'Built from Wine ' + builder.WINE + ' with GameBridge patches. '
                           'The complete source inputs and build instructions accompany this app in Wine-source.\n\n' +
                           wine_license + '\n\n## DXMT Metal driver with GameBridge buffer changes\n\n' +
                           'https://github.com/3Shain/dxmt/tree/' + build_dxmt.REVISION + '\n\n' + dxmt_license +
                           '\n\n## Mullion 0.5 Metal driver with GameBridge viewport and buffer changes\n\n' +
                           'GNU LGPL version 2.1 or later. ' +
                           'Modified 12 December 2026. Source and build instructions accompany this app in Wine-source.\n\n' +
                           'https://github.com/dttdrv/mullion/tree/' + build_mullion.REVISION + '\n\n' + mullion_license +
                           '\n\n## Zstandard 1.6.0\n\n' +
                           build_decoder.SOURCE_URL + '\n\n' + decoder_license + '\n')
        inventory = resources / 'distribution-inventory.json'
        data = json.loads(inventory.read_text())
        data['application'].update(name=name, license='MIT', licenseDecision='See THIRD-PARTY-NOTICES.md')
        data['noticesSHA256'] = sha256(notices)
        data['probeReceiptSHA256'] = sha256(receipt)
        data['dxmtHost'] = dict(revision=build_dxmt.REVISION, sourceSHA256=build_dxmt.SOURCE_SHA256, license='MIT')
        data['mullionHost'] = dict(revision=build_mullion.REVISION, sourceSHA256=build_mullion.SOURCE_SHA256, license=build_mullion.LICENSE)
        data['rosettaTools'] = dict(decoderSHA256=sha256(decoder),
                                    zstdSourceSHA256=build_decoder.SOURCE_SHA256)
        data['wineHost'] = dict(revision=builder.WINE, manifestSHA256=sha256(host / 'host.json'),
                                sourceSHA256=builder.ARCHIVE_SHA, license='LGPL-2.1-or-later',
                                source='Wine-source', completeRuntime=False)
        inventory.write_text(json.dumps(data, indent=2) + '\n')
        subprocess.run(['codesign', '--force', '--timestamp=none', '--sign', '-', app], check=True)
        validate(app, experimental=True)
        for item in (app / 'Contents/MacOS/gamebridge-check', decoder, app):
            subprocess.run(['codesign', '--verify', '--strict', item], check=True)
        candidate = Path(stage) / archive.name
        subprocess.run(['ditto', '-c', '-k', '--keepParent', '--norsrc', app, candidate], check=True)
        include_source(candidate, args.wine_archive, args.zstd_archive, args.dxmt_archive, args.mullion_source)
        candidate.replace(archive)
    archive.with_suffix('.zip.sha256').write_text(f'{sha256(archive)}  {archive.name}\n')


if __name__ == '__main__':
    main()

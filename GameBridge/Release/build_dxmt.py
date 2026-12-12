"""Build the limited-GPU DXMT Metal driver. No Wine program is started."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile

REVISION = '589adb780354b461645b29999cefaf533594ee99'
SOURCE_SHA256 = 'f1a5522c3cbe46a7784bdcc7be6152c4c246e40ecb98f51816fabfa642eedc39'
BASE_RECEIPT = '68a705a29f7b869b6023222bb988bdfb4cb69cb2bf09b2844c070b7892ae4bdc'
LIBRARY = 'dxmt/aarch64-unix/winemetal.so'
PATCHES = Path(__file__).resolve().parents[1] / 'EnginePrototype/wine-fex/patches'
INPUTS = ('dxmt-arm64ec.patch', 'dxmt-cross-process-top-level-candidate.patch', 'dxmt-metal-buffers.patch')
SOURCE = 'src/winemetal/unix/winemetal_unix.c'
HEADER = 'src/winemetal/winemetal.h'


def require(path, expected, limit):
    if (path.is_symlink() or not path.is_file() or path.stat().st_size > limit
            or hashlib.sha256(path.read_bytes()).hexdigest() != expected):
        raise ValueError('Unverified DXMT build input: ' + path.name)


def prepare(archive, root):
    require(archive, SOURCE_SHA256, 700000)
    inputs = {SOURCE, HEADER, 'LICENSE', 'src/winemetal/winemetal_thunks.h',
              'src/winemetal/airconv_thunks.h', 'src/airconv/airconv_public.h'}
    with tarfile.open(archive, 'r:gz') as tar:
        for path in inputs:
            member = tar.getmember('dxmt-' + REVISION + '/' + path)
            if not member.isfile() or member.size > 500000:
                raise ValueError('Unexpected DXMT archive member')
            file = root / path
            file.parent.mkdir(exist_ok=True, parents=True)
            file.write_bytes(tar.extractfile(member).read())
    # Only the Unix host needs rebuilding. Reuse the exact same public ABI
    # and the already-shipped DXBC compiler in the original Metal library.
    for patch, strip in zip(INPUTS[:2], (1, 2)):
        parts = (PATCHES / patch).read_bytes().split(b'diff --git ')
        subset = b''.join(b'diff --git ' + part for part in parts[1:]
                          if part.splitlines()[0].endswith((SOURCE.encode(), HEADER.encode())))
        subprocess.run(['/usr/bin/git', 'apply', '--no-index', '--whitespace=nowarn', f'-p{strip}', '-'],
                       cwd=root, input=subset, check=True)
    require(root / SOURCE, '689129bc59b2055be5e025a1e75a3b248a9930af354d6c942d7d4a36be329dbf', 500000)
    require(root / HEADER, 'e0850140c77b90507ffe4db24b583c5abafa31033da75c96e6d0f1c090ecce54', 500000)
    subprocess.run(['/usr/bin/git', 'apply', '--no-index', '-p1', PATCHES / INPUTS[2]], cwd=root, check=True)
    return (root / 'LICENSE').read_text()


def build(archive, alpha, host, destination):
    receipt = alpha / 'provider.json'
    require(receipt, BASE_RECEIPT, 32000000)
    digest = next(item['sha256'] for item in json.loads(receipt.read_text())['components'] if item['path'] == LIBRARY)
    require(alpha / LIBRARY, digest, 128 * 1024 * 1024)
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory).resolve()
        license_text = prepare(archive, root)
        binary = root / 'winemetal.so'
        opts = ['/usr/bin/clang', '-O2', '-fblocks', '-fno-objc-arc', '-DNDEBUG', '-arch', 'arm64', '-dynamiclib',
                '-mmacosx-version-min=14.0', '-I' + str(root / 'src/airconv'), '-x', 'objective-c', root / SOURCE,
                '-x', 'none', host / 'winemac.so', host / 'ntdll.so', alpha / LIBRARY, '-lsqlite3',
                '-Wl,-headerpad_max_install_names', '-Wl,-install_name,@loader_path/gamebridge.so', '-o', binary]
        for framework in ('Foundation', 'Metal', 'MetalFX', 'CoreFoundation', 'QuartzCore', 'ColorSync', 'Cocoa', 'CoreGraphics'):
            opts.extend(['-framework', framework])
        subprocess.run(opts, check=True)
        deps = {'@loader_path/winemetal.so': '@loader_path/airconv.so'}
        for name in ('winemac.so', 'ntdll.so'):
            deps['@loader_path/' + name] = '@loader_path/../../wine/lib/wine/aarch64-unix/' + name
        edits = [part for before, after in deps.items() for part in ('-change', before, after)]
        subprocess.run(['/usr/bin/install_name_tool', '-id', '@loader_path/winemetal.so', *edits, binary], check=True)
        linked = subprocess.check_output(['/usr/bin/otool', '-L', binary], text=True)
        local = {line.strip().split(' (')[0] for line in linked.splitlines()[2:]
                 if not line.strip().startswith(('/usr/lib/', '/System/Library/'))}
        if local != set(deps.values()):
            raise ValueError('Unexpected DXMT dependencies: ' + str(local))
        subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', '--timestamp=none', binary], check=True)
        subprocess.run(['/usr/bin/codesign', '--verify', '--strict', binary], check=True)
        with destination.open('xb') as out:
            out.write(binary.read_bytes())
        destination.chmod(0o755)
        return license_text


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ('archive', 'alpha', 'host', 'destination'):
        parser.add_argument(arg, type=Path)
    build(**vars(parser.parse_args()))

"""Build the bounded driver decompressor from a verified zstd source release."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import tarfile
import tempfile

SOURCE_SHA256 = '2ba599ae2a257976278e7e71e998433a387bfd18aa7b78678229fd5d84f5e9b8'
SOURCE_URL = 'https://github.com/meta/zstd/releases/download/v1.6.0/zstd-1.6.0.tar.gz'


def build(archive, destination):
    if archive.is_symlink() or archive.stat().st_size != 2564432 or hashlib.sha256(archive.read_bytes()).hexdigest() != SOURCE_SHA256:
        raise ValueError('Unverified zstd source')
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory).resolve()
        # Use just the license, headers and decompression sources. No upstream
        # build scripts, support for plugins or search for Homebrew libraries.
        with tarfile.open(archive, 'r:gz') as tar:
            for member in tar:
                path = Path(member.name)
                if not member.isfile() or path.parts[0] != 'zstd-1.6.0' or '..' in path.parts:
                    continue
                relative = Path(*path.parts[1:])
                if relative.as_posix() != 'LICENSE' and not (
                    relative.parent.as_posix() in ('lib', 'lib/common', 'lib/decompress')
                    and relative.suffix in ('.c', '.h')
                ):
                    continue
                output = root / relative
                output.parent.mkdir(parents=True, exist_ok=True)
                output.write_bytes(tar.extractfile(member).read())
        lib = root / 'lib'
        sources = [lib / 'common' / (name + '.c') for name in
                   ('debug', 'entropy_common', 'error_private', 'fse_decompress', 'xxhash', 'zstd_common')]
        sources += sorted((lib / 'decompress').glob('*.c'))
        tool = Path(__file__).resolve().with_name('unpack-driver.c')
        subprocess.run(['/usr/bin/xcrun', '--sdk', 'macosx', 'clang', '-arch', 'arm64',
                        '-mmacosx-version-min=14.0', '-Os', '-g0', '-Wl,-dead_strip', '-DZSTD_DISABLE_ASM',
                        '-ffile-prefix-map=' + str(root) + '=zstd', '-I', lib, *sources, tool,
                        '-o', destination], check=True, timeout=120)
        subprocess.run(['/usr/bin/codesign', '--force', '--timestamp=none', '--sign', '-', destination], check=True)
        return (root / 'LICENSE').read_text()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('destination', type=Path)
    args = parser.parse_args()
    build(args.archive, args.destination)

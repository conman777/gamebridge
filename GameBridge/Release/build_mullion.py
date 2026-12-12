"""Build the optional Mullion viewport fix using the pinned Wine ABIs."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import tarfile
import tempfile


REVISION = '7cbbb5ef3246db07abd76193c4a0c7e357055ae5'
SOURCE_SHA256 = 'f396b8218bf1354380a650292c923d1c68580f6b2fa36f57173fb9aadf0c67ba'
BINARY_SHA256 = 'f37df3cbe4ad053ae5cb552faeec999d69b244f5d4123f3fafbe5768695e3175'
INTEL_SHA256 = 'b63704b91af269bc026a87f12bd297c4a50caaf570c322e600b6621ef918f127'
LIBRARY = 'mullion/viewport.so'
PATCH = Path(__file__).resolve().parents[1] / 'EnginePrototype/wine-fex/patches/mullion-viewport.patch'
SOURCE = 'src/winemetal/unix/winemetal_unix.c'


def verify(file, expected, limit):
    if file.is_symlink() or not file.is_file() or file.stat().st_size > limit:
        raise ValueError('Invalid build input ' + file.name)
    digest = hashlib.sha256()
    with file.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    if digest.hexdigest() != expected:
        raise ValueError('Wrong build input checksum ' + file.name)


def select(archive, outputs, maximum):
    """Read only the named regular files, never archive-supplied output paths."""
    pending = dict(outputs)
    with tarfile.open(archive, 'r|*') as tar:
        for item in tar:
            name = item.name.removeprefix('./')
            if name not in pending:
                continue
            if not item.isfile() or not 0 < item.size <= maximum:
                raise ValueError('Unexpected archive entry ' + name)
            target = pending.pop(name)
            target.parent.mkdir(parents=True, exist_ok=True)
            with target.open('xb') as stream:
                stream.write(tar.extractfile(item).read())
            if not pending:
                break
    if pending:
        raise ValueError('Missing build inputs ' + ', '.join(pending))


def prepare(source, root):
    verify(source, SOURCE_SHA256, 4_400_000)
    files = ['LICENSE', SOURCE, 'src/winemetal/winemetal.h', 'src/winemetal/winemetal_thunks.h',
             'src/winemetal/airconv_thunks.h', 'src/airconv/airconv_public.h', 'src/airconv/airconv_sparse.h',
             'src/winemetal/unix/mullion_occlusion.h', 'src/winemetal/unix/mullion_placement.h',
             'src/winemetal/unix/display_cache.h']
    select(source, {'mullion-' + REVISION + '/' + path: root / path for path in files}, 500_000)
    subprocess.run(['/usr/bin/git', 'apply', '--no-index', '-p1', PATCH], cwd=root, check=True)
    return (root / 'LICENSE').read_text()


def compile_host(arch, root, wine):
    output = root / ('viewport-' + arch + '.so')
    # The original library supplies the unchanged SM50 compiler and cache.
    # Keep its Objective-C classes separate from the rebuilt encoder's.
    classes = ['MullionMetalView', 'MullionMetalHost', 'WMTListenerHold', 'WMTSharedNameKeeper',
               'MullionMetal4Encoder', 'MullionMetal4Parts', 'MullionMetal4Buffer']
    options = ['/usr/bin/clang', '-O2', '-fblocks', '-fno-objc-arc', '-DNDEBUG', '-arch', arch,
               '-dynamiclib', '-mmacosx-version-min=15.0', '-I' + str(root / 'src/airconv'),
               '-x', 'objective-c', root / SOURCE, '-x', 'none', wine / 'winemac.so', wine / 'ntdll.so',
               root / (arch + '.so'), '-lsqlite3', '-Wl,-headerpad_max_install_names',
               '-Wl,-install_name,@loader_path/viewport.so', '-Wl,-rpath,@loader_path',
               '-Wl,-rpath,@loader_path/../..', '-o', output]
    options.extend('-D' + name + '=GB' + name for name in classes)
    for framework in ['Foundation', 'Metal', 'MetalFX', 'CoreFoundation', 'QuartzCore', 'ColorSync',
                      'Cocoa', 'CoreGraphics', 'IOKit']:
        options.extend(['-framework', framework])
    subprocess.run(options, check=True)
    subprocess.run(['/usr/bin/install_name_tool', '-id', '@loader_path/winemetal.so',
                    '-change', '@rpath/winemetal.so', '@loader_path/airconv.so',
                    '-change', 'winemac.so', '@loader_path/winemac.so',
                    '-change', 'ntdll.so', '@loader_path/ntdll.so', output], check=True)
    linked = subprocess.check_output(['/usr/bin/otool', '-L', output], text=True)
    local = {line.strip().split(' (')[0] for line in linked.splitlines()[2:]
             if not line.strip().startswith(('/usr/lib/', '/System/Library/'))}
    if local != {'@loader_path/' + name for name in ('airconv.so', 'winemac.so', 'ntdll.so')}:
        raise ValueError('Unexpected Mullion dependencies ' + str(local))
    return output


def build(source, graphics, intel, host, destination):
    if destination.exists() or destination.is_symlink():
        raise ValueError('Choose a new output file')
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory).resolve()
        license_text = prepare(source, root)
        verify(graphics, BINARY_SHA256, 50_000_000)
        verify(intel, INTEL_SHA256, 230_000_000)
        select(graphics, {'v0.5/aarch64-unix/winemetal.so': root / 'arm64.so',
                          'v0.5/x86_64-unix/winemetal.so': root / 'x86_64.so'}, 100_000_000)
        runtime = 'Wine Staging.app/Contents/Resources/wine/lib/wine/x86_64-unix/'
        select(intel, {runtime + name: root / 'intel' / name for name in ['ntdll.so', 'winemac.so']}, 64_000_000)
        arm = compile_host('arm64', root, host)
        x64 = compile_host('x86_64', root, root / 'intel')
        subprocess.run(['/usr/bin/lipo', '-create', arm, x64, '-output', destination], check=True)
        destination.chmod(0o755)
        subprocess.run(['/usr/bin/codesign', '--force', '--timestamp=none', '--sign', '-', destination], check=True)
        return license_text


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ('source', 'graphics', 'intel', 'host', 'destination'):
        parser.add_argument(arg, type=Path)
    build(**vars(parser.parse_args()))

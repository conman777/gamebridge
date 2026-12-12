#!/usr/bin/env python3
"""Rebuild the alpha's Darwin Wine components from source for older macOS.

The inputs must already be present. No system installs, downloads, Wine, Steam,
or game launches. The packaged app assembles each engine from these files
and verified downloads in its own staging directory.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parent
PATCHES = ROOT / 'patches'
SPEC = importlib.util.spec_from_file_location('native_package', ROOT / 'prepare-native-provider.py')
package = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(package)
WINE = '7b3fff76fa5178f6ce0141b2c776afa2a822f101'
ARCHIVE_SHA = 'be19d188e0bfb7939f8ace82e9450030ae3d78ba872c7b28a3fd56b99bf133bb'
SERIES = [('portable-arm64ec-startup', 1), ('wine-image-identity-candidate', 2),
          ('wine-portable-x18-restore-candidate', 2), ('wine-lmdb-sec-reserve', 1),
          ('wine-vulkan-kosmickrisp-poe2', 1), ('wine-tcp-enumeration-race', 1),
          ('wine-steam-renderer-jitless', 1), ('wine-macos-retina-hidpi-gamemode', 1),
          ('wine-alpha-host', 1)]
THREAD_PAGES = 'wine-apple-thread-pages.patch'
DXMT_WINDOW = 'wine-dxmt-window.patch'
THREAD_IMAGE_SHA = '1c794d6a4b7833252941350cffeb2dc52080f8c402e6242dce9edd43ff4da12e'
UNIX = 'wine/lib/wine/aarch64-unix/'
PRODUCTS = {'server/wineserver': 'wine/bin/wineserver',
            'dlls/ntdll/ntdll.so': UNIX + 'ntdll.so',
            'dlls/win32u/win32u.so': UNIX + 'win32u.so',
            'dlls/winemac.drv/winemac.so': UNIX + 'winemac.so',
            'dlls/winevulkan/winevulkan.so': UNIX + 'winevulkan.so'}


def digest(path):
    result = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            result.update(block)
    return result.hexdigest()


def require_digest(path, expected):
    if path.is_symlink() or not path.is_file() or digest(path) != expected:
        raise ValueError('Missing file or unexpected SHA-256: ' + str(path))


def build(args):
    dest = args.output.resolve()
    if dest.exists() or any(c.isspace() for c in str(dest)):
        raise ValueError('Choose a new output folder without spaces')
    require_digest(args.archive, ARCHIVE_SHA)
    src, obj = dest / 'wine', dest / 'build'
    src.mkdir(parents=True)
    obj.mkdir()
    env = {k: os.environ[k] for k in ('HOME', 'TMPDIR', 'DEVELOPER_DIR') if k in os.environ}
    env.update(PATH=os.pathsep.join([str(args.mingw.resolve()), str(args.bison.resolve()), '/usr/bin', '/bin', '/usr/sbin', '/sbin']),
               GIT_CEILING_DIRECTORIES=str(dest), LC_ALL='C')

    def run(*cmd, cwd=obj, log=None, capture=False, timeout=120):
        if log:
            with (dest / log).open('wb') as out:
                result = subprocess.run(cmd, cwd=cwd, env=env, stdout=out, stderr=subprocess.STDOUT, timeout=timeout)
            if result.returncode:
                lines = (dest / log).read_text(errors='replace').splitlines()
                print('\n'.join([l for l in lines if 'error:' in l][:12] + lines[-25:]), file=sys.stderr)
                result.check_returncode()
            return
        return subprocess.run(cmd, cwd=cwd, env=env, check=True, text=True,
                              stdout=subprocess.PIPE if capture else None, timeout=timeout).stdout

    print('Checking Wine sources', flush=True)
    run('/usr/bin/tar', '-xzf', args.archive.resolve(), '--strip-components=1', '-C', src)
    if args.rosetta:
        return build_window_driver(dest, src, obj, run, env)
    for name, level in SERIES:
        run('/usr/bin/git', 'apply', '--no-index', '--whitespace=nowarn', '-p' + str(level),
            PATCHES / (name + '.patch'), cwd=src)
    for file, expected in json.loads((PATCHES / 'wine-alpha-host.json').read_text()).items():
        require_digest(src / file, expected)
    run('/usr/bin/git', 'apply', '--no-index', '--whitespace=nowarn', '-p1', PATCHES / THREAD_PAGES, cwd=src)
    require_digest(src / 'dlls/ntdll/unix/virtual.c', THREAD_IMAGE_SHA)
    sdk = run('/usr/bin/xcrun', '--sdk', 'macosx', '--show-sdk-path', capture=True).strip()
    flags = f'-arch arm64 -isysroot {sdk} -mmacosx-version-min=14.0'
    compile_flags = f'-O2 {flags} -ffile-prefix-map={dest}=gamebridge-wine'
    env.update(SDKROOT=sdk, CC='/usr/bin/clang', CXX='/usr/bin/clang++',
               MACOSX_DEPLOYMENT_TARGET='14.0', CFLAGS=compile_flags, CXXFLAGS=compile_flags, OBJCFLAGS=compile_flags,
               LDFLAGS=flags + ' -Wl,-headerpad_max_install_names',
               FREETYPE_CFLAGS='-I' + str(args.freetype.resolve() / 'include/freetype2'),
               FREETYPE_LIBS='-L' + str(args.freetype.resolve() / 'lib') + ' -lfreetype',
               ac_cv_func_pipe2='no', ac_cv_lib_soname_vulkan='libvulkan.1.dylib')
    print('Configuring Darwin host', flush=True)
    run(src / 'configure', '--enable-archs=arm64ec,aarch64,i386', '--with-mingw=clang', '--without-x',
        '--without-gnutls', '--with-freetype', '--with-vulkan', '--disable-tests',
        '--prefix=/opt/gamebridge-wine', log='configure.log', timeout=480)
    print('Compiling Unix libraries and wineserver', flush=True)
    run('/usr/bin/make', '-j3', *PRODUCTS, log='make.log', timeout=900)
    output = dest / 'host'
    output.mkdir()
    items = {}
    for product, path in PRODUCTS.items():
        binary = output / Path(product).name
        shutil.copyfile(obj / product, binary)
        binary.chmod(0o755)
        image = package.native_image(binary, executable=product == 'server/wineserver')
        if image['deployment']['minimum_os'] > [14, 0, 0]:
            raise ValueError('Unexpected deployment target for ' + product)
        if '_pipe2' in run('/usr/bin/nm', '-u', binary, capture=True).split():
            raise ValueError('New host still depends on pipe2')
        edits = []
        if image['install_id']:
            edits += ['-id', '@loader_path/' + binary.name]
        for dep in image['dependencies']:
            if not package.system_path(dep):
                if Path(dep).name not in {Path(k).name for k in PRODUCTS}:
                    raise ValueError('Unexpected non-system dependency: ' + dep)
                edits += ['-change', dep, '@loader_path/' + Path(dep).name]
        for rpath in image['rpaths']:
            edits += ['-delete_rpath', rpath]
        if path == package.WIN32U_UNIXLIB:
            edits += ['-add_rpath', package.VULKAN_HOST_RPATH]
        if edits:
            run('/usr/bin/install_name_tool', *edits, binary)
        run('/usr/bin/codesign', '--force', '--timestamp=none', '--sign', '-', binary)
        run('/usr/bin/codesign', '--verify', '--strict', binary)
        items[path] = {'sha256': digest(binary), 'bytes': binary.stat().st_size, 'executable': True}
    (dest / 'host.json').write_text(json.dumps(items, sort_keys=True, indent=2) + '\n')


def build_window_driver(dest, src, obj, run, env):
    """Build just the 11.18 Intel window driver for DXMT, from clean Wine sources."""
    run('/usr/bin/git', 'apply', '--no-index', '--whitespace=nowarn', '-p1', PATCHES / DXMT_WINDOW, cwd=src)
    sdk = run('/usr/bin/xcrun', '--sdk', 'macosx', '--show-sdk-path', capture=True).strip()
    flags = f'-arch x86_64 -isysroot {sdk} -mmacosx-version-min=15.0'
    compile_flags = f'-O2 {flags} -ffile-prefix-map={dest}=gamebridge-wine'
    env.update(SDKROOT=sdk, CC='/usr/bin/clang', CXX='/usr/bin/clang++',
               MACOSX_DEPLOYMENT_TARGET='15.0', CFLAGS=compile_flags, CXXFLAGS=compile_flags, OBJCFLAGS=compile_flags,
               LDFLAGS=flags + ' -Wl,-headerpad_max_install_names', ac_cv_func_pipe2='no',
               ac_cv_lib_soname_vulkan='libMoltenVK.dylib')
    # Wine's build tools run under Rosetta. All installed products are x86_64.
    run('/usr/bin/arch', '-x86_64', '/usr/bin/uname', '-m')
    run(src / 'configure', '--build=x86_64-apple-darwin', '--enable-archs=x86_64,i386',
        '--with-mingw=clang', '--without-x', '--without-gnutls', '--without-freetype',
        '--with-vulkan', '--disable-tests', '--prefix=/opt/gamebridge-wine', log='configure.log', timeout=480)
    product = 'dlls/winemac.drv/winemac.so'
    run('/usr/bin/make', '-j3', product, log='make.log', timeout=900)
    binary = dest / 'winemac.so'
    shutil.copyfile(obj / product, binary)
    binary.chmod(0o755)
    image, = package.parse_macho(binary)['slices']
    if (image['cpu_type'] != 0x01000007 or image['header_bits'] != 64 or image['file_type'] not in (6, 8)
            or image['deployment']['minimum_os'] > [15, 0, 0]):
        raise ValueError('Unexpected Intel window driver architecture or deployment target')
    edits = ['-id', '@loader_path/winemac.so'] if image['install_id'] else []
    for dep in image['dependencies']:
        if not package.system_path(dep):
            if Path(dep).name not in ('win32u.so', 'ntdll.so'):
                raise ValueError('Unexpected window driver dependency: ' + dep)
            edits += ['-change', dep, '@loader_path/' + Path(dep).name]
    for rpath in image['rpaths']:
        edits += ['-delete_rpath', rpath]
    if edits:
        run('/usr/bin/install_name_tool', *edits, binary)
    if '_macdrv_functions' not in run('/usr/bin/nm', '-gU', binary, capture=True).split():
        raise ValueError('The DXMT window table was not exported')
    run('/usr/bin/otool', '-L', binary)
    run('/usr/bin/codesign', '--force', '--timestamp=none', '--sign', '-', binary)
    run('/usr/bin/codesign', '--verify', '--strict', binary)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--rosetta', action='store_true', help='Build the Intel DXMT window driver only')
    for arg in ('archive', 'mingw', 'bison', 'freetype', 'output'):
        parser.add_argument('--' + arg, type=Path, required=True)
    build(parser.parse_args())

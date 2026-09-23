"""Build the isolated, pinned WIE engine using task-owned Rust and caches."""
import argparse
import os
from pathlib import Path
import subprocess
import shutil

workspace = Path(__file__).resolve().parents[3]
lab = workspace / 'work/gamebridge-pe-lab'
source = lab / 'wie'
toolchain = lab / 'rust-toolchain/bin'
sdk = '/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk'
clang = '/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang'
metal_bridge = lab / 'metal-shaders/results'

def environment():
    env = os.environ.copy()
    env.update({
        'PATH': str(toolchain) + os.pathsep + env['PATH'],
        'CARGO_HOME': str(lab / 'cargo-home'),
        'CARGO_TARGET_DIR': str(lab / 'target'),
        'SDKROOT': sdk,
        'CC': clang,
        'CFLAGS': '-isysroot ' + sdk,
        'GAMEBRIDGE_METAL_BRIDGE_DIR': str(metal_bridge),
        'RUSTFLAGS': ('-C linker=' + clang + ' -C link-arg=-isysroot -C link-arg=' + sdk
                      + ' -C link-arg=-Wl,-rpath,@executable_path'),
    })
    return env

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--fetch', action='store_true')
    parser.add_argument('--debug', action='store_true', help='Build the faster-to-iterate diagnostic engine')
    args = parser.parse_args()
    pin = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=source, text=True).strip()
    if pin != '34c5f6b698bfa6e48bf8a6dae46b99a0f259a8f3':
        raise SystemExit('Source revision differs from the reviewed prototype pin: ' + pin)
    command = ([str(toolchain / 'cargo'), 'fetch', '--locked', '--target', 'aarch64-apple-darwin']
               if args.fetch else [str(toolchain / 'cargo'), 'build', '--locked', '--offline',
                                   '--release', '-p', 'wie-cli', '-j', '4'])
    if args.debug and not args.fetch:
        command.remove('--release')
    log_name = 'cargo-fetch.log' if args.fetch else ('engine-debug-build.log' if args.debug else 'engine-build.log')
    with (lab / log_name).open('w') as log:
        result = subprocess.run(command, cwd=source, env=environment(), stdout=log, stderr=subprocess.STDOUT)
    if result.returncode == 0 and not args.fetch:
        output = lab / 'target' / ('debug' if args.debug else 'release')
        shutil.copy2(metal_bridge / 'libgamebridge_metal.dylib', output / 'libgamebridge_metal.dylib')
    print(('fetch' if args.fetch else 'build') + ' exit=' + str(result.returncode), flush=True)
    raise SystemExit(result.returncode)

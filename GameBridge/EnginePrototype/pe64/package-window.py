"""Bundle only the PE64 test host and our fixture for native UI inspection."""
from pathlib import Path
import os
import plistlib
import shutil
import subprocess
import hashlib
import json

workspace = Path(__file__).resolve().parents[3]
lab = workspace / 'work/gamebridge-pe-lab'
key = hashlib.sha256(str(lab).encode()).hexdigest()[:12]
package_root = Path('/private/tmp') / ('gamebridge-pe64-app-' + key)
app = package_root / 'GameBridge PE64 Test.app'
macos = app / 'Contents/MacOS'
resources = app / 'Contents/Resources'
runtime = Path('/private/tmp') / ('gamebridge-pe64-test-' + key)
for directory in [package_root, runtime, runtime / 'results']:
    directory.mkdir(mode=0o700, exist_ok=True)
    if directory.is_symlink() or directory.stat().st_uid != os.getuid():
        raise SystemExit('Unsafe prototype runtime directory')
    directory.chmod(0o700)
macos.mkdir(parents=True, exist_ok=True)
resources.mkdir(parents=True, exist_ok=True)
(lab / 'gui-runtime-path.txt').write_text(str(runtime) + '\n')
(lab / 'gui-app-path.txt').write_text(str(app) + '\n')
def copy_atomic(source, destination):
    temporary = destination.with_name(destination.name + '.new')
    shutil.copy2(source, temporary)
    os.replace(temporary, destination)

copy_atomic(lab / 'target/release/wie', macos / 'GameBridgePE64Test')
metal_library = macos / 'libgamebridge_metal.dylib'
copy_atomic(lab / 'metal-shaders/results/libgamebridge_metal.dylib', metal_library)
# The engine is the app's real executable. Avoid exec into a second binary,
# which gave Launch Services and accessibility inconsistent process identity.
(macos / 'wie').unlink(missing_ok=True)
shutil.copy2(lab / 'fixtures/window.exe', resources / 'window.exe')
for notice in ['LICENSE.txt', 'NOTICE']:
    shutil.copy2(lab / 'wie' / notice, resources / notice)
for notice in ['DXMT-LICENSE', 'DXVK-LICENSE', 'VKD3D-COPYING']:
    shutil.copy2(workspace / 'GameBridge/EnginePrototype/metal-shaders' / notice,
                 resources / notice)
(resources / 'SOURCE.txt').write_text(
    'WIE: https://github.com/wie-project/wie\n'
    'Pinned revision: 34c5f6b698bfa6e48bf8a6dae46b99a0f259a8f3\n'
    'Local source with GameBridge prototype changes: ' + str(lab / 'wie') + '\n'
    'This local research bundle does not provide Steam, CS2 or D3D11 compatibility.\n')
(resources / 'runtime-path.txt').write_text(str(runtime) + '\n')
with (app / 'Contents/Info.plist').open('wb') as output:
    plistlib.dump({'CFBundleIdentifier': 'local.gamebridge.pe64-test',
                  'CFBundleName': 'GameBridge PE64 Test', 'CFBundleExecutable': 'GameBridgePE64Test',
                  'CFBundlePackageType': 'APPL', 'CFBundleVersion': '1',
                  'CFBundleShortVersionString': '0.1', 'NSHighResolutionCapable': True}, output)
# Sign outside File Provider's Documents tree: it repeatedly adds FinderInfo
# even after signing. Preserve a durable archive of the signed app in the lab.
subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', str(metal_library)], check=True)
subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', str(app)], check=True)
subprocess.run(['/usr/bin/codesign', '--verify', '--strict', str(app)], check=True)
(lab / 'gui-package-sha256.json').write_text(json.dumps({
    str(path): hashlib.sha256(path.read_bytes()).hexdigest()
    for path in [macos / 'GameBridgePE64Test', metal_library, resources / 'window.exe']
}, indent=2) + '\n')
archive = lab / 'GameBridge PE64 Test.zip'
temporary_archive = archive.with_suffix('.new.zip')
subprocess.run(['/usr/bin/ditto', '--norsrc', '-c', '-k', '--keepParent',
                str(app), str(temporary_archive)], check=True)
os.replace(temporary_archive, archive)
print(app)
print(archive)

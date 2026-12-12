"""Create an opt-in ad-hoc launcher from a clean release build. Never run the app."""
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

from release_common import sha256
from validate_artifact import validate


def main():
    project = Path(__file__).resolve().parents[1]
    release = project / 'dist/release'
    source = release / 'GameBridge.app'
    validate(source, manifest=release / 'GameBridge.manifest.json')
    output = project / 'dist/experimental'
    output.mkdir(parents=True, exist_ok=True)
    name = 'GameBridge Experimental'
    archive = output / 'GameBridge-0.3.1-experimental.1-arm64.zip'
    with tempfile.TemporaryDirectory(dir=output) as stage:
        app = Path(stage) / (name + '.app')
        shutil.copytree(source, app)
        plist = app / 'Contents/Info.plist'
        info = plistlib.loads(plist.read_bytes())
        info.update(CFBundleIdentifier='org.gamebridge.GameBridge.experimental',
                    CFBundleName=name, CFBundleDisplayName=name,
                    CFBundleShortVersionString='0.3.1', CFBundleVersion='4')
        plist.write_bytes(plistlib.dumps(info))
        resources = app / 'Contents/Resources'
        notices = resources / 'THIRD-PARTY-NOTICES.md'
        license_text = (project.parent / 'LICENSE').read_text()
        notices.write_text('# GameBridge Experimental\n\n' + license_text + '\n\n' + notices.read_text())
        inventory = resources / 'distribution-inventory.json'
        data = json.loads(inventory.read_text())
        data['application'].update(name=name, license='MIT', licenseDecision='See THIRD-PARTY-NOTICES.md')
        inventory.write_text(json.dumps(data, indent=2) + '\n')
        subprocess.run(['codesign', '--force', '--timestamp=none', '--sign', '-', app], check=True)
        validate(app, experimental=True)
        for item in (app / 'Contents/MacOS/gamebridge-check', app):
            subprocess.run(['codesign', '--verify', '--strict', item], check=True)
        candidate = Path(stage) / archive.name
        subprocess.run(['ditto', '-c', '-k', '--keepParent', '--norsrc', app, candidate], check=True)
        candidate.replace(archive)
    archive.with_suffix('.zip.sha256').write_text(f'{sha256(archive)}  {archive.name}\n')


if __name__ == '__main__':
    main()

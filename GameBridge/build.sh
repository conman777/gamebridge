#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export SDKROOT="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
swift build -c release --disable-sandbox --sdk "$SDKROOT"
stage="$(mktemp -d "$PWD/.build/bundle.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/GameBridge.app/Contents/MacOS" dist
cp -X .build/release/GameBridge "$stage/GameBridge.app/Contents/MacOS/GameBridge"
cp -X Info.plist "$stage/GameBridge.app/Contents/Info.plist"
# This local preview points to the prepared development environment. It contains
# only paths, and never copies game assets or Steam account data into the bundle.
python3 - "$stage/GameBridge.app" "$PWD/.." <<'PYCONFIG'
from pathlib import Path
import plistlib, sys
bundle=Path(sys.argv[1]); root=Path(sys.argv[2]).resolve()
data=root/'work/gamebridge-data'
lab=root/'work/gamebridge-metal-lab'
wine=lab/'runtime/Wine Metal Lab.app/Contents/Resources/wine/bin/wine'
if wine.is_file() and data.is_dir():
    resources=bundle/'Contents/Resources'; resources.mkdir(exist_ok=True)
    (resources/'Development.plist').write_bytes(plistlib.dumps(dict(dataDirectory=str(data), wineExecutable=str(wine), shaderCache=str(lab/'cs2-shader-cache'))))
PYCONFIG
codesign --force --sign - "$stage/GameBridge.app"
codesign --verify --strict "$stage/GameBridge.app"
if [ -d dist/GameBridge.app ]; then
    mv dist/GameBridge.app "$stage/previous.app"
fi
mv "$stage/GameBridge.app" dist/GameBridge.app
# File Provider can add Finder metadata when a bundle enters Documents.
# Clear only signing-incompatible metadata from this generated artifact.
xattr -dr com.apple.FinderInfo dist/GameBridge.app 2>/dev/null || true
xattr -dr com.apple.ResourceFork dist/GameBridge.app 2>/dev/null || true
codesign --verify --strict dist/GameBridge.app
ditto -c -k --norsrc --noextattr --keepParent dist/GameBridge.app dist/GameBridge.zip
printf '%s\n' "Built $PWD/dist/GameBridge.app"

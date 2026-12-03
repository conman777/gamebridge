#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

usage() {
    cat <<'USAGE'
Usage: bash build.sh [--release|--development] [--scratch-dir DIR]
                     [--output-dir DIR] [--developer-dir DIR] [--unsigned]
                     [--sign-identity IDENTITY]
Release is the default. It never embeds this machine's development paths.
--development retains the prepared local-runtime configuration when available.
Development signing uses GAMEBRIDGE_SIGN_IDENTITY when no identity is passed.
The default signing identity is ad hoc (-).
All build caches use a separate scratch directory, never the existing .build link.
This command builds/packages the app; it never starts the app, Steam or a game.
USAGE
}

mode=release
scratch=""
output=""
unsigned=false
sign_identity=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --release) mode=release; shift ;;
        --development) mode=development; shift ;;
        --scratch-dir|--output-dir|--developer-dir|--sign-identity)
            option="$1"
            [ "$#" -ge 2 ] && [ -n "$2" ] || { usage >&2; exit 2; }
            case "$option" in
                --scratch-dir) scratch="$2" ;;
                --output-dir) output="$2" ;;
                --developer-dir) export DEVELOPER_DIR="$2" ;;
                --sign-identity) sign_identity="$2" ;;
            esac
            shift 2 ;;
        --unsigned) unsigned=true; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

if [ "$mode" = development ]; then sign_identity="${sign_identity:-${GAMEBRIDGE_SIGN_IDENTITY:-}}"; fi
sign_identity="${sign_identity:--}"

project="$PWD"
scratch="${scratch:-$project/.build-artifacts/$mode}"
if [ -z "$output" ]; then
    if [ "$mode" = development ]; then output="$project/dist"; else output="$project/dist/release"; fi
fi
python3 Release/package_app.py check-paths --project "$project" --scratch "$scratch" --output "$output"
mkdir -p "$scratch" "$output"
if [ -z "${DEVELOPER_DIR:-}" ]; then export DEVELOPER_DIR="$(/usr/bin/xcode-select -p)"; fi
export SDKROOT="${SDKROOT:-$(/usr/bin/xcrun --sdk macosx --show-sdk-path)}"
swift="${SWIFT_EXECUTABLE:-$(/usr/bin/xcrun --find swift)}"
export CLANG_MODULE_CACHE_PATH="$scratch/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$scratch/module-cache"
build_options=(--configuration release --disable-sandbox --sdk "$SDKROOT"
    --arch arm64 --scratch-path "$scratch/swift" --cache-path "$scratch/cache"
    --config-path "$scratch/config" --security-path "$scratch/security")
if [ "$mode" = release ]; then build_options+=(-debug-info-format none); fi
"$swift" build "${build_options[@]}"
binaries="$("$swift" build "${build_options[@]}" --show-bin-path)"
stage="$(mktemp -d "$output/.package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
python3 Release/package_app.py bundle --project "$project" --binaries "$binaries" \
    --app "$stage/GameBridge.app" --mode "$mode"
/usr/bin/strip -S "$stage/GameBridge.app/Contents/MacOS/GameBridge"
/usr/bin/strip -S "$stage/GameBridge.app/Contents/MacOS/gamebridge-check"
if [ "$unsigned" = false ]; then
    /usr/bin/codesign --force --timestamp=none --sign "$sign_identity" "$stage/GameBridge.app/Contents/MacOS/gamebridge-check"
    /usr/bin/codesign --force --timestamp=none --sign "$sign_identity" "$stage/GameBridge.app"
    /usr/bin/codesign --verify --strict "$stage/GameBridge.app/Contents/MacOS/gamebridge-check"
    /usr/bin/codesign --verify --strict "$stage/GameBridge.app"
fi
python3 Release/validate_artifact.py "$stage/GameBridge.app" --mode "$mode"
python3 Release/package_app.py archive --app "$stage/GameBridge.app" --archive "$stage/GameBridge.zip"
python3 Release/package_app.py publish --app "$stage/GameBridge.app" \
    --archive "$stage/GameBridge.zip" --output "$output"
printf 'Built %s/GameBridge.app (%s; no app/game launch)\n' "$output" "$mode"

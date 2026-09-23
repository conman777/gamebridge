#!/bin/bash
set -euo pipefail
source_dir="$(cd "$(dirname "$0")" && pwd)"
root_dir="$(cd "$source_dir/../../.." && pwd)"
output_dir="$root_dir/work/gamebridge-arm64-investigation/fex-darwin"
toolchain=/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin
sdk=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk
mkdir -p "$output_dir"
common=(-arch arm64 -std=c++20 -Wall -Wextra -Werror -isysroot "$sdk")
"$toolchain/clang++" "${common[@]}" -dynamiclib "$source_dir/FEXUnixLibDarwin.cpp" \
  -Wl,-install_name,@rpath/FEXUnixLibDarwin.dylib -o "$output_dir/FEXUnixLibDarwin.dylib"
"$toolchain/clang++" "${common[@]}" "$source_dir/helper-tests.cpp" \
  "$output_dir/FEXUnixLibDarwin.dylib" -Wl,-rpath,@executable_path -o "$output_dir/helper-tests"
# Tests create and remove their own /fex-<pid>-stats POSIX SHM object. Some
# execution sandboxes deny shm_open; that is a test-environment failure, not a pass.
"$output_dir/helper-tests" > "$output_dir/test-result.json"
cat "$output_dir/test-result.json"
/usr/bin/file "$output_dir/FEXUnixLibDarwin.dylib" "$output_dir/helper-tests"
/usr/bin/nm -gU "$output_dir/FEXUnixLibDarwin.dylib" > "$output_dir/exported-symbols.txt"
/usr/bin/shasum -a 256 "$source_dir/FEXUnixLib.h" "$source_dir/FEXUnixLibDarwin.cpp" \
  "$source_dir/helper-tests.cpp" "$source_dir/FEX-LICENSE" \
  "$output_dir/FEXUnixLibDarwin.dylib" "$output_dir/helper-tests" > "$output_dir/sha256.txt"

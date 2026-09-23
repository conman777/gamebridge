#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
SDKROOT=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.5.sdk
CLANG=/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang++
NINJA="$ROOT/work/gamebridge-metal-lab/build-tools/bin/ninja"
DXMT="$ROOT/work/gamebridge-metal-lab/sources/dxmt-v0.80"
LLVM="$ROOT/work/gamebridge-pe-lab/metal-shaders/tool-build/llvm-arm64-install"
BUILD="$ROOT/work/gamebridge-pe-lab/metal-shaders/dxmt-arm64-build"
OUT="$ROOT/work/gamebridge-pe-lab/metal-shaders"

"$NINJA" -C "$BUILD" src/airconv/darwin/libairconv.a libs/DXBCParser/libDXBCParserNative.a

"$CLANG" -arch arm64 -isysroot "$SDKROOT" -isystem "$SDKROOT/usr/include/c++/v1" \
  -std=c++20 -O2 -fblocks -fobjc-arc \
  -I"$DXMT/src/airconv" -I"$DXMT/include" -I"$DXMT/libs" \
  -I"$DXMT/include/native/windows" -I"$DXMT/include/native/directx" \
  -I"$LLVM/include" -I"$ROOT/GameBridge/EnginePrototype/metal-shaders" \
  -c "$ROOT/GameBridge/EnginePrototype/metal-shaders/metal_bridge.mm" \
  -o "$OUT/metal_bridge.o"

"$CLANG" -arch arm64 -isysroot "$SDKROOT" -isystem "$SDKROOT/usr/include/c++/v1" \
  -dynamiclib -framework Foundation -framework Metal -framework CoreFoundation \
  "$OUT/metal_bridge.o" "$BUILD/src/airconv/darwin/libairconv.a" \
  "$BUILD/libs/DXBCParser/libDXBCParserNative.a" -L"$LLVM/lib" \
  -lm -lz -lcurses -lxml2 \
  -lLLVMPasses -lLLVMTarget -lLLVMObjCARCOpts -lLLVMCoroutines -lLLVMipo \
  -lLLVMInstrumentation -lLLVMVectorize -lLLVMLinker -lLLVMIRReader \
  -lLLVMAsmParser -lLLVMFrontendOpenMP -lLLVMScalarOpts -lLLVMInstCombine \
  -lLLVMAggressiveInstCombine -lLLVMTransformUtils -lLLVMBitWriter \
  -lLLVMAnalysis -lLLVMProfileData -lLLVMSymbolize -lLLVMDebugInfoPDB \
  -lLLVMDebugInfoMSF -lLLVMDebugInfoDWARF -lLLVMObject -lLLVMTextAPI \
  -lLLVMMCParser -lLLVMMC -lLLVMDebugInfoCodeView -lLLVMBitReader \
  -lLLVMCore -lLLVMRemarks -lLLVMBitstreamReader -lLLVMBinaryFormat \
  -lLLVMSupport -lLLVMDemangle \
  -Wl,-install_name,@rpath/libgamebridge_metal.dylib \
  -o "$OUT/results/libgamebridge_metal.dylib"

codesign --force --sign - "$OUT/results/libgamebridge_metal.dylib"

"$CLANG" -arch arm64 -isysroot "$SDKROOT" -isystem "$SDKROOT/usr/include/c++/v1" \
  -std=c++20 -O2 -I"$ROOT/GameBridge/EnginePrototype/metal-shaders" \
  "$ROOT/GameBridge/EnginePrototype/metal-shaders/metal_bridge_test.cpp" \
  -L"$OUT/results" -lgamebridge_metal -Wl,-rpath,@loader_path \
  -o "$OUT/results/metal_bridge_test"

"$OUT/results/metal_bridge_test" \
  "$OUT/results/triangle-vs.dxbc" "$OUT/results/triangle-ps.dxbc"

# Offline native provider build

This recipe compiles and assembles an experimental local Wine/FEX/DXMT provider.
It does not start Wine, an app, Steam, games, probes or fixture executables. The
default invocation prints a plan without creating files. Existing development
sources and stages remain read-only; every build uses a new workspace directory.

### Optional graphics inputs

- `--dxmt-x86` requests an extra i686 cross-build of DXMT against Wine’s i386 libraries. The existing ARM64 Metal host bridge is shared. The package must include a WoW64 translator and a complete set of 32-bit DLLs before either 32-bit DXMT capability is declared.
- `--vkd3d-stage PATH` snapshots a local stage containing `aarch64-windows/d3d12.dll`, `d3d12core.dll` and DXVK’s `dxgi.dll`. Supply the matching Vulkan-enabled host stage including KosmicKrisp. The builder checks the copied tree against its recorded digest. An optional XeSS bridge and DXVK D3D8/9 modules can be included. No dependency is fetched. Verify the origin, corresponding sources and redistribution terms for each supplied component before distributing any package.
- Both options are off by default and must match when resuming. For a DXMT-only provider, use a baseline host stage without KosmicKrisp and omit `--vkd3d-stage`. The modern Vulkan package has a macOS 26 minimum or the highest packaged Mach-O minimum, whichever is later. Keep the two build directories separate.
- These variants need new build and runtime validation. See the [deferred lab plan](../../COMPATIBILITY.md). Passing the older ARM64-only acceptance fixture does not establish support for the expanded layout.

### Source inputs

The source pins are Wine `7b3fff76fa5178f6ce0141b2c776afa2a822f101`, FEX
`177542e673b1f7d2179307c176ac8dd696784bed` and DXMT
`589adb780354b461645b29999cefaf533594ee99`. Required FEX and DXMT dependencies must be populated and
match their gitlinks. Disabled, unused submodules are not required. Local
source edits and untracked source files are bound by complete copied-tree hashes.
The builder applies the three baseline candidates to its private source copies.
It then applies the selected process-mode candidates, followed by the pinned Wine
LMDB, Wine Vulkan, DXMT frame telemetry and FEX FPCR patches. The builder accepts
an already applied runtime patch when every affected file matches its pinned
result. DXMT telemetry is based on the cross-process graphics candidate.

`--native-mode-candidates` additionally selects the frozen reviewed
`wine-native-4k-process-candidate` and `wine-portable-x18-restore-candidate`, in
that order after the original three. Their metadata and patch bytes must match
the builder's immutable SHA pins. A new `candidate-inputs/` directory preserves
those exact bytes; source base and patched image hashes are checked before and
after application. Snapshot sealing and resume checks bind the ordered selection,
private inputs and final sources. Changing selections requires a new output.

For an ordinary native ARM64 process, use `--portable-x18` with a fresh
`--output-dir`. The reviewed x18 restore patch accepts the original pinned
Wine source image and the pinned image used by the November provider build.
This option retains the standard portable loader link flags.
Use `--build-tools PATH` if the CMake, Ninja and Meson prefix is outside the
default Metal lab. The prefix uses the same directory layout as the lab.

Historical 4 KB candidate invocation:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 EnginePrototype/wine-fex/build-native-provider.py \
  --build --native-mode-candidates \
  --output-dir .build-artifacts/native-provider-4k-x18-build \
  --host-stage .build-artifacts/native-host-build/stage/host \
  --notice-materials .build-artifacts/native-provider-notice-materials --workers 8
```

The optional portable-loader relink requests `-x86_64_layout_emulation` and a
4 GiB PAGEZERO reservation; its static `otool` output and all linker diagnostics
are retained. Actual component Mach-O deployment headers determine package
`minOS`. Compilation keeps the explicit macOS14 floor, using dynamic resolution
of the public 4 KB API rather than an unconditional new API import. This floor
does not establish process-mode availability on macOS14. The optional manifest
and package receipt bind candidate identities under a distinct
`0.3.1-native.4k-x18.20261012` version and record the intended macOS28 strategy.
Runtime capability floor, macOS28 acceptance, actual hardware protection,
all native child coverage and Apple production eligibility remain unverified.
The recipe leaves runtime activation to GameBridge.

## Build and inspect

Run from `GameBridge/`. Use new output names if any of these directories already
exist. The commands require the existing pinned source archives, LLVM15,
LLVM-MinGW, CMake/Ninja/Meson and Apple compilers; they download or install nothing.

```sh
PYTHONDONTWRITEBYTECODE=1 python3 EnginePrototype/wine-fex/build-native-host.py --build
PYTHONDONTWRITEBYTECODE=1 python3 Release/prepare_native_sources.py \
  --lab ../work/gamebridge-wine-fex \
  --llvm-source ../work/gamebridge-metal-lab/sources/llvm-project-15.0.7 \
  --recipe EnginePrototype/wine-fex/build-native-host.py \
  --prepare --output .build-artifacts/native-provider-notice-materials
PYTHONDONTWRITEBYTECODE=1 python3 EnginePrototype/wine-fex/build-native-provider.py \
  --build --output-dir .build-artifacts/native-provider-clean-build \
  --host-stage .build-artifacts/native-host-build/stage/host \
  --notice-materials .build-artifacts/native-provider-notice-materials --workers 8
```

An existing local `Metal.xctoolchain` is selected from Apple's component mounts;
`--metal-toolchain PATH` selects one explicitly if discovery is ambiguous. Its
real shader compilers use private module caches and an explicit macOS14 AIR
target. No component registration or download is performed. Configure may run
ordinary native compiler feature checks; those are separate from Wine execution.

Wine is cleaned before its complete build and `install-lib`. An optional
`--seed-wine-cache` clones only into the new workspace and rewrites internal
links, then still removes all old objects before compilation. FEX and DXMT build
in that snapshot. The final minimum OS comes from every packaged Mach-O header;
a build flag alone is insufficient to establish it or actual OS compatibility.

Packaging copies compiler products into a disposable stage before relocation
and local ad-hoc signing. All non-system load dependencies must resolve inside
the provider. A regular portable loader replaces Wine's installed tools wrapper.
Optional shortcuts to that wrapper are omitted; invoke builtins through
`wine/bin/wine builtin.exe`. Wine graphics builtins that would shadow DXMT are omitted from the package.
Other confined file aliases are materialized.
Architecture checks distinguish real ARM64EC metadata from ordinary AMD64 DLLs.
Available full notices and inline attributions are inventoried in the provider.

For KosmicKrisp, add a native ARM64 `lib/libvulkan.1.dylib` (or
`lib/libvulkan.dylib`), `lib/libvulkan_kosmickrisp.dylib`, and
`share/vulkan/icd.d/libkosmickrisp_icd.json` to the host stage. Set the ICD
`library_path` to `../../../lib/libvulkan_kosmickrisp.dylib`. Wine's configure
uses the staged loader's SONAME and packaging gives `win32u.so` the
`@loader_path/../../../../host/lib` rpath. With a complete set including
`winevulkan.so`, the manifest declares Vulkan Metal support, the bundled ICD,
and a 4,096-slot timestamp query pool capacity.

## Stop, resume and evidence

Monitor `build-state.json` and the per-phase `logs/` directory. The active phase,
exact command, elapsed time, exit status and all prior attempts are retained.
Interrupt the owned runner to stop it; active compiler groups get bounded TERM
cleanup, KILL if necessary, and reaping, including repeated interrupts. A sibling
flock prevents two builds from owning the same output.

A failed or cancelled **sealed** snapshot can resume with the same input/output
options plus `--resume`. `--resume-from wine|fex|dxmt|package` chooses the first
phase to repeat. Earlier passed artifacts, complete source copies, host inputs,
selected compiler/library trees, compiler binaries and SDK settings are hashed
again before a phase is skipped. Changed, incomplete or old unsealed receipts
are refused. An interruption during initial snapshot creation requires a fresh
output directory. Failed snapshots are preserved.

The local provider directory, flat archive and package receipt bind the exact
files and hashes. `experimental` stays true and launching stays disabled.
Successful compilation, signatures, dependency checks and export/ABI inspection
do not establish loader execution, displayed pixels, a working Steam browser,
gameplay, online compatibility or performance. Those live checks remain deferred
under the user's no-launch constraint.

See [source materials and unresolved release gates](../../Release/NATIVE-SOURCE-PROVENANCE.md)
and [the implementation ledger](../../IMPLEMENTATION-STATUS.md). Exact compiler
runtime source closure, owner licensing choices, live acceptance, release
credentials and publication remain separate requirements.

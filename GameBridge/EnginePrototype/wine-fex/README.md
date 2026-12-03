# Native Wine/FEX integration status — 12 October 2026

## Path of Exile 2 on KosmicKrisp

Wine reads the guest executable basename for the geometry-shader mask and
FIFO default. It recognizes the Steam and standalone PoE2 executables, with
or without the `_x64` suffix, regardless of case. Explicit
`WINE_VULKAN_MASK_UNSUPPORTED_GEOMETRY_SHADER`,
`WINE_VULKAN_FORCE_PRESENT_MODE`, and `WINE_VULKAN_FORCE_FIFO` values take
precedence. See the [Vulkan patch](patches/wine-vulkan-kosmickrisp-poe2.patch)
and [provider build recipe](build-native-provider.md).

The inspected `PathOfExileSteam.exe` (SHA-256
`dfc10ef7e4e4411df7418779c5467d804def225e80814be6ee88f96cbd10dcca`) looks
up `wine_get_version` in `ntdll.dll`. At RVA `0x113537`, startup calls
the detector and passes the result directly to the Deck settings initializer
at RVA `0x213d5a0`. A successful symbol lookup sets the Deck flag and triggers
the graphics defaults when the game recreates its settings. The detector
does not read the `SteamDeck` environment variable. GameBridge leaves Wine's
export and the game's executable intact.

### PoE2's PSO cache log

In the same executable, the log prefix is at RVA `0x31abc38`, referenced
from `0x1329ea2`. The selector at `0x1329ec1` tests the byte at
`[shader_manager + 0x3130]` and picks `Enabled` (`0x3186a10`) for nonzero,
or `Disabled` (`0x31abc20`) for zero. The initializer at `0x1329d2f`
requires renderer enum `2` (`DirectX12`, confirmed at `0x105cac0`). Vulkan
is enum `5` and branches directly to the zero assignment at `0x1329de6`.

On DX12, `--disable-dx12-pso-cache` wins (`0x1329d69`–`0x1329d7e`),
followed by `--enable-dx12-pso-cache` (`0x1329d99`–`0x1329db6`). Without
either flag, the object passed as the second initializer argument must
exist and its `+0x180` field must differ from `1` (`0x1329db8`–`0x1329dc4`).
The final decision is bit zero of byte 31 of the 32-byte machine fingerprint
returned by `0x21d19d0`. Its Windows inputs come from WMI or adapter data
(`0x21d13b0` and `0x21d12b0`). The Vulkan branch runs before any of these
checks. Mesa's disk cache therefore operates independently of this line.

### KosmicKrisp persistent cache

Local provider `0.3.18-native.x18.wow64` uses Mesa `27.0.0-devel` at
`c9c337dcf0` with GameBridge's KosmicKrisp patch.
[Mesa revision](https://gitlab.freedesktop.org/mesa/mesa/-/commit/c9c337dcf0a5f5ca0e74a664141409d2986ad777)
[KosmicKrisp patch](patches/mesa-kosmickrisp-shader-cache.patch)

Upstream already serializes MSL, entry points and shader metadata through
Mesa's Vulkan cache. The patch enables the persistent backend and creates
an implicit cache for applications that pass `VK_NULL_HANDLE` to pipeline
creation. The cache identity includes the driver build, GPU family, MSL
version and shader compiler settings. GameBridge sets `MESA_SHADER_CACHE_DIR`
to the `mesa` subdirectory of its configured shader cache.

To rebuild, apply the patch to that Mesa revision. The local build used
the macOS 27.2 SDK, Python 3.13, LLVM and Clang libraries 21.1.8, the matching
SPIRV-LLVM-Translator `a1e3746fb8`, and SPIRV-Tools 2026.4.1. Configure
native ARM64 Meson with those tools and the SPIR-V packages on the build path.

```sh
meson setup build -Dbuildtype=release -Db_ndebug=true -Dplatforms=macos \
  -Dvulkan-drivers=kosmickrisp -Dgallium-drivers= -Dglx=disabled \
  -Degl=disabled -Dgbm=disabled -Dshader-cache=enabled -Dllvm=enabled \
  -Dzstd=disabled -Dvalgrind=disabled -Dlibunwind=disabled
ninja -C build src/kosmickrisp/vulkan/libvulkan_kosmickrisp.dylib
```

The resulting thin ARM64 library links macOS system libraries and frameworks,
with system zlib for compression. See the [provider build recipe](build-native-provider.md)
for the loader and ICD layout.

The [probe](vulkan-cache-probe.c) builds 64 compute pipelines using distinct
specialization constants. Generate the shader header and compile the probe
with Vulkan headers and the MinGW compiler. Run it with the provider's Wine
and ICD in a prepared, isolated prefix without Steam.

```sh
glslang -V --vn compute_spv -o "$probe/vulkan-cache-probe-spv.h" vulkan-cache-probe.comp
x86_64-w64-mingw32-clang -O2 -I"$probe" -I"$vulkan_sdk/include" \
  vulkan-cache-probe.c -o "$probe/vulkan-cache-probe.exe"
```

Run with `MESA_SHADER_CACHE_SHOW_STATS=true` and a fresh `MESA_SHADER_CACHE_DIR`,
then repeat with the same directory. Pass `--internal` to exercise the driver
cache alone, or pass an output filename and optionally a previous cache file
to test `vkGetPipelineCacheData` and `vkCreatePipelineCache` round-tripping.

On Apple M5, three paired runs through the installed provider had median
pipeline creation times of **12.004 ms cold** and **4.378 ms warm**, with
Apple's Metal cache already warm. Each cold Mesa run had 128 misses and
created 129 files. Each warm run had 128 hits and zero misses. A fresh
application cache exported 222,320 bytes and reloading it reported 64 of 64
application cache hits. The original LunarG build returned a 238,568-byte
application cache and created zero Mesa cache files in the same probe.
With `MESA_KK_DEBUG=msl`, the cold run logged all 64 MSL translations. The
warm run logged zero.

KosmicKrisp creates libraries and pipeline states through `MTL4Compiler`.
An isolated Metal 4 compute probe serialized an 11,776-byte archive and
restored its pipeline in a second process. The installed driver persists
MSL and metadata through Mesa and still hands cached MSL to Metal.

### Red Vale 4K warm run — 3 December 2026

On the M5, Wine's prefix-wide `HKCU\Software\Wine\Mac Driver` value
`RetinaMode` (`REG_SZ`, `Y`) lets PoE2 use a 3840×2160 drawable in Windowed
Fullscreen. With Retina mode off, PoE2 requested 3840×2160 and created a
1920×1080 swapchain on the display configured to look like 1920×1080.
Use FSR Performance, dynamic resolution targeting 48 FPS, and a 48 FPS
foreground cap to reproduce the warm run.

The Red Vale loaded in **6.21 s** with the warm Mesa cache. The earlier cold
load took **185.16 s** and changed resolution during loading. Stable warm
idle HUD samples showed **41.44–42.17 FPS** and **23.53–23.76 ms GPU**.
A movement sample showed **43.38 FPS**, **22.69 ms GPU**, and a **23.05 ms**
frame interval. Lower shadow, sun shadow and light settings produced no
consistent improvement in the tested spot and were restored.

The cache audit decoded and checked the CRC of 19,953 entries and found
18,309 distinct payloads. It found 9,329 distinct MSL payloads among 11,150
entries containing MSL. The cold process stacks showed Vulkan pipeline
workers submitting both source-library and pipeline compilation to Metal.
Warm mode still exercised both paths. `MTLCompilerService` reached 177%
CPU during the warm load and 193% during the first 30 seconds in-zone.
The isolated ARM64 Vulkan probe recorded 128 misses cold, then 128 hits
and zero misses warm on the reinstalled provider.
GameBridge forwards `MESA_SHADER_CACHE_SHOW_STATS` when explicitly set.

The Metal 4 archive probe restored a compute pipeline with its source
library present. An isolated lookup by function name without a library
failed Metal's `computeFunction must not be nil` assertion. The counter
audit found that in-pass timestamps use the active render encoder, with
resolves deferred to encoder end. Query resets can close a compute encoder
with pending resolves. `DONT_CARE` maps to Metal's `DontCare` store action.
The WSI renders a present blit into a framebuffer-only drawable and keeps
the Metal layer nonopaque for its Metal 4 presentation workaround.

The certificate-signed GameBridge bundle advertises `LSSupportsGameMode`.
PoE2's HUD showed Game Mode Off and composited presentation in the Wine
borderless window. macOS attributed the Documents request to GameBridge
and reused the existing grant after the rebuild.

## Steam browser stability on Apple Silicon — 26 November 2026

The private 0.3.9 provider runs Steam's 64-bit Chromium renderers with
`--js-flags=--jitless`. On 0.3.8 the desktop repeatedly reloaded while
Steam's main process stayed alive. Disabling GPU acceleration produced a
black window. Interpreter mode retains GPU rendering for the Library and Store.

To reproduce the 0.3.9 change from the 0.3.8 Wine sources, apply the
[Steam renderer patch](patches/wine-steam-renderer-jitless.patch) with
`patch -p1` in the Wine source tree, rebuild `dlls/ntdll/ntdll.so`, and
stage it as `lib/wine/aarch64-unix/ntdll.so` before packaging the provider.
The switch applies to renderer children of Steam's bundled 64-bit web helper.
Explicit JavaScript flags take precedence.

**16 October 2026:** the Apple 4 KB process-mode route below is retired — macOS
rejects 4 KB mode for every native ARM64 image. The memory-protection blocker is
now planned as software-enforced 4 KB guest protection on 16 KB pages; see the
[software page protection plan](SOFTWARE-PAGE-PROTECTION.md).

## Clean isolated provider — 12 October 2026

The user has selected the native macOS 28 path. A source audit confirms a
memory-protection blocker in the frozen provider: Wine unions guest 4 KiB
permissions within each 16 KiB host page, and FEX emits direct host memory
accesses. A RO/NOACCESS guest page beside a RW guest page can therefore remain
hardware-accessible. This is a source-level incompatibility; no new runtime
result is claimed. The next provider needs actual supported Apple 4 KB process
mode, valid provisioning and per-process/child enforcement. See the updated
[completion plan](../../COMPLETION-PLAN.md) and [platform fixture](../loader/README.md).

The separate [x18 restore candidate](patches/wine-portable-x18-restore-candidate.json)
preserves physical Darwin x18 in two portable-mode signal-context restoration
loops. Exact private baseline/candidate ARM64 objects compiled and an independent
disassembly review verified both skip/store paths. It is unapplied to the frozen
provider and does not fix the memory model or dispatcher suspension race.

The new [4 KB process candidate](patches/wine-native-4k-process-candidate.json)
checks actual task/libc pages before ntdll, permits only one public-mode
self-reexec, requests the mode for PE-child replacements, and adds a secondary
memory-init guard. All three exact private ARM64 translation units compile and
independent review passes. Original arguments and IPC setup are retained;
returned failures terminate. This remains a separate unapplied candidate.
The [source audit](patches/wine-native-4k-process-audit.md) records exact Wine/FEX
identities and pinned Apple kernel evidence, including production-provisioning
limits and uncovered Unix-server/shared-graphics gates.

The [offline provider builder](build-native-provider.md) completed a clean Wine
build/install, full FEX build and paired ARM64EC/native DXMT build, with all three
candidate patches applied only to copied sources. Rebuilt GMP/Nettle/GnuTLS/
FreeType and every final native image declare macOS14.0. The experimental local
provider has 1,232 inventoried components plus `provider.json`, 102 notice paths, 51 ARM64 Mach-O checks,
757 Windows-image checks and a 351,097,507-byte gzip archive. Original active
source and engine folders remain untouched.

The [build receipt](../../.build-artifacts/native-provider-clean-build/build-state.json)
and [package receipt](../../.build-artifacts/native-provider-clean-build/provider.package-result.json)
bind the exact components. A fresh [compiled static audit](../../.build-artifacts/verification/native-static-exports-clean/result.json)
matches the new exports/imports, both 135-slot tables, the regular packaged
portable loader and 57 non-system dependency resolutions. GameBridge's packaged
CLI passively verifies all files and keeps launching disabled. These checks do
not execute the loader, dispatch calls or renderer.

The real archive also passed [file-only installer integration against the final Core](../../.build-artifacts/native-installer-integration-current-core-20261012/integration-result.json):
initial install, cached no-op, damage detection, repair with an intact backup,
quarantine, metadata-only version promotion, atomic rollback and redo. All 1,232
components and the manifest verify across 13 checkpoints, with no prefixes or download sessions. The
check used controlled process-group supervision and a proven local transport
guard; an additional OS sandbox was unavailable and is not claimed.

The archive also passes bounded gzip/tar validation and authenticated update
verification with a public RFC8032 fixture key through system CryptoKit and the
final packaged CLI. Tampering is rejected; no owner trust keys, runtime execution
or publication is involved ([receipt](../../.build-artifacts/verification/native-update-final-prefix/result.json)).

[Preferred sources and notices](../../.build-artifacts/native-provider-source-materials/source-materials.json)
are captured in 75,307 files and bound to the final receipts/archive. Exact
compiler-runtime source closure and owner licensing decisions remain unresolved.
The current captured recipe includes later status-only changes, so this is not
a bit-reproducible execution claim. See [release provenance](../../Release/NATIVE-SOURCE-PROVENANCE.md).

No Wine runtime, fixture executable, Steam, game or app GUI launched. Engine
execution, cross-process displayed pixels/lifecycle, normal Steam browser,
gameplay, performance and OS compatibility remain unverified. `experimental`
stays true and activation remains blocked. The source-check records below
describe the earlier syntax-only milestone; their linking limitations are
superseded by the clean build and static evidence above.

## Isolated candidate source checks — 12 October 2026

The revised [combined fixture builder](build-fixture.md) defaults to a passive
plan and requires a fresh workspace output for compilation. The final authored
AMD64 PE32+ [build receipt](../../.build-artifacts/verification/native-combined-fixture-final/build-result.json)
binds unchanged source/helper/compiler/header inputs; no fixture executed.

The new [packaged acceptance runner](run-packaged-acceptance.py) also defaults to
passive planning. Twenty-three synthetic/system-worker checks and independent
review cover receipt/inventory guards, private prefixes, bounded logs, owned
cleanup and final-integrity failures. [Actual passive plans](../../.build-artifacts/packaged-acceptance-verification-final2/verification-result.json)
each verify all 1,232 frozen-provider files without creating a prefix or running
Wine. The current protection blocker is explicit and cannot be reported as full
API acceptance. Historical cross-process receipts with weaker provenance are
passive-only. A later explicitly authorized runtime phase still needs a rebuilt
4 KB provider and independent displayed-pixel/lifecycle acceptance.

The [foreign top-level DXMT/Wine bridge candidate](patches/dxmt-cross-process-top-level-candidate.json)
and [Wine image-identity candidate](patches/wine-image-identity-candidate.json)
remain experimental and unapplied to the active source trees. Their patch
identities and all eight pinned base-source hashes matched before isolated
checks; those active source hashes were unchanged afterward.

Eight bounded checks passed using candidate copies in workspace-owned scratch:

| Target | Checked source or ABI | Passes |
| --- | --- | --- |
| Darwin ARM64 Wine | `virtual.c`, `window.c`, `cocoa_window.m` | 3 |
| Darwin ARM64 DXMT | `winemetal_unix.c` | 1 |
| ARM64EC Windows DXMT | `winemetal_thunks.c`, `d3d11_swapchain.cpp` | 2 |
| Darwin ARM64 and ARM64EC Windows | Thunk handle widths, record sizes/alignment/offsets and remote API signatures | 2 |

The checks used Apple clang 21 and the installed LLVM-MinGW ARM64EC compiler
(`arm64ec-w64-windows-gnu`), with existing read-only headers. The C++ check
initially lacked private headers in its scratch overlay; preserving the original
read-only include directories and copying `Metal.hpp` resolved that tooling
issue. Exact compiler arguments, outputs, exits and those attempts are retained
in the local [source-check receipt](../../.build-artifacts/verification/native-candidate-compile-sltnr6f3/result.json).
The earlier [patch dry-run receipt](../../.build-artifacts/verification/native-patch-dry-run.json)
records clean applicability with zero fuzz and no reported offsets.

The account-free [cross-process graphics fixture](cross-process-graphics.c) also
compiled as AMD64 PE32+ with warnings treated as errors, using the existing Zig
toolchain and workspace-only caches. Its [build receipt](../../.build-artifacts/verification/cross-process-fixture.wWEu3l/build-result.json)
records source/compiler hashes. The executable was never run; this establishes
fixture compilation, not engine or displayed-pixel behavior.

These passes establish source syntax/type compatibility and the asserted thunk
layouts on the two checked targets. At that milestone, full architecture builds,
linking and exported symbols were unverified; the later clean build above now
supplies that offline evidence. Dispatch behavior, cross-process lifecycle,
displayed pixels and portability remain unverified. No runtime, Steam, game, probe or fixture
executable ran in these checks. The candidate still supports only an opt-in
windowed foreign top-level HWND; child HWNDs and foreign fullscreen remain
unsupported. Owner attachment acknowledgement, release-message failure, display
transitions and OS private-interface compatibility still require validation.

The driver, copied sources, receipts and logs under `GameBridge/.build-artifacts/verification`
are ignored local evidence. They are not shipped tooling or engine artifacts.
No complete provider had been prepared at that source-only milestone. The later
clean provider is prepared but remains experimental, unaccepted and launch-blocked.

The [portable installed-layout candidate](patches/wine-portable-layout-candidate.json)
addresses a separate source-level packaging mismatch. With exact
`WINE_GAMEBRIDGE_PORTABLE=1` on Darwin ARM64, installed ntdll chooses the canonical
`bin_dir/wine` as its child loader and requires a regular executable. Build-tree
development retains the canonical `loader/wine-16k-standard` path with the same
validation. A real packaged `wine/bin/wine` loads
`wine/lib/wine/aarch64-unix/ntdll.so`; invalid or unloadable selected package
libraries terminate with a clear diagnostic. These paths never consume Wine's
rewritten DOS `WINELOADER` value. Nonportable lookup behavior is retained.

Independent review and two further isolated Darwin ARM64 syntax checks passed
for `ntdll/unix/loader.c` and `loader/main.c`; their active base hashes are
unchanged. The local [portable-layout receipt](../../.build-artifacts/verification/native-portable-layout-syntax-_nuxswwr/result.json)
retains exact compiler arguments and expanded recorded directory macros. The
candidate remains unapplied to active sources. Relinking and static package
dependency checks subsequently passed in the isolated provider. Alternate-
architecture loaders and relocated runtime child/image identity checks remain
pending. Canonical regular-file checks alone do not establish package
confinement or protect against later replacement.

## Historical runtime evidence — 6 October 2026

**An x86-64 Windows program now runs through FEX on the native ARM64 Wine host,
without Rosetta.** The x86_64 smoke fixture starts a second thread, checks thread
IDs, TLS isolation and LastError through real kernel32, prints
`GAMEBRIDGE_WINDOWS_ENTRY_PASS` and exits 0 (5/5 runs; `fex_verified: true`).
The Wine host and wineserver are thin arm64 Mach-O. This is an isolated
development runtime, not a replacement for the app's existing runtime.

**Direct3D 11 now works on this engine, with no Rosetta.** DXMT (Direct3D 11/10
-> Metal) is built as ARM64EC with an arm64 `winemetal.so`. An x64 test program
translated by FEX creates a feature level 11_0 device, compiles and runs Shader
Model 5 shaders with correct pixels, presents 5,714 frames without device loss
(present p50 1.4 ms, p99 8.3 ms) and passes all nine pixel checks across
resizing and swap-chain recreation. Steam reaches its sign-in window, but its
browser still has a rendering/startup blocker. The recorded checks are below. Playable
CS2 rendering, input, audio, online play and performance remain unverified.

## CS2 startup through the native engine — 6 October 2026

The current host, wineserver, Unix ntdll and DXMT Unix bridge are thin ARM64
Mach-O binaries. A fresh isolated `codex-native-cs2` prefix boots successfully;
the x64 thread/TLS/LastError fixture and DXMT's nine resize/recreation pixel
checks pass again. These checks do not establish that CS2 is playable.

CS2's executable now reaches its 1280×720 `SDL_app` window and DXMT feature
level 11_1 device creation. Two path problems had prevented this:

- Starting through the long development `Z:` path triggers CRT fail-fast
  `c0000409`, parameter 5, during a 260-character path concatenation. The bounded
  `debug-startup.c` fixture captures the guest context and reaps its own child.
- A short `C:\CS2` Unix directory symlink gets past that failure but breaks
  Source2's ancestor search. Wine advertises the directory as a reparse point,
  while querying its reparse data fails; CS2 falls back to the executable
  directory and cannot find `csgo\gameinfo.gi`.

Map a DOS drive directly to the **whole installation**, not its `game` folder.
For example, map `G:` to `Counter-Strike Global Offensive` and launch
`G:\game\bin\win64\cs2.exe`. Mapping the `game` folder as the drive root
fails the game's requirement that `game` and `content` be sibling paths.
For a genuine Steam launch, map `S:` to the Steam installation's **parent** and
use `S:\Steam\steam.exe -applaunch 730`; this also keeps Steam's game path short.
Putting Steam at the drive root causes its updater to report insufficient free
space on this engine despite ample disk space. The parent mapping avoids that
error and completes the ordinary manifest and executable-checksum verification.

`run-native-cs2.py` performs that isolated setup and launch, verifies FEX's
receipt, preserves Steam launch handoffs, and stops the selected native prefix
at the session deadline or interruption. It refuses to overwrite an existing
`S:` mapping to another directory. From the repository root:

Preview the launch without starting Steam, Wine or the game:

```sh
python3 GameBridge/EnginePrototype/wine-fex/run-native-cs2.py --dry-run \
  --steam-dir 'work/gamebridge-data/prefixes/steam/drive_c/Program Files (x86)/Steam' \
  --prefix codex-native-cs2 --timeout 600 --software-steam-browser
```

The JSON reports the planned command, prefix bootstrap requirement, `S:` mapping,
DXMT path and session deadline. It checks installation paths and mapping
collisions without creating or changing the prefix. Runtime, FEX receipts and
DXMT artifacts remain unverified by this preview.

To run the bounded experimental session:

```sh
python3 GameBridge/EnginePrototype/wine-fex/run-native-cs2.py \
  --steam-dir 'work/gamebridge-data/prefixes/steam/drive_c/Program Files (x86)/Steam' \
  --prefix codex-native-cs2 --timeout 600 --software-steam-browser
```

Arguments after `--` replace the default windowed CS2 arguments. The optional
software-browser flag affects Steam CEF only; DXMT remains enabled for the game.
Repeatable `--steam-arg=ARG` options add Steam flags before `-applaunch`; they do
not become CS2 arguments.
A launcher exit code is not a gameplay acceptance result.

Direct CS2 startup then reports that it cannot determine the Steam client
directory. Starting the genuine Steam client registers `SteamPath` and the
client DLLs in the isolated prefix and reaches `Sign in to Steam`. Steam's
hardware browser hits DXMT's explicit unsupported cross-process swapchain
path. `-cef-disable-gpu -cef-disable-gpu-compositing` avoids that specific
error, but the user confirmed that the software-browser sign-in window is
blank/black. An authenticated game session is still unverified. Native
`PrintWindow` captures are black and do not establish what
Metal presents on the Mac screen.

The bounded `gdi-window-probe.c` fixture paints and reads back the expected
pixel on both native ARM64 and translated x64. Both exit 0 with prefix cleanup
0. This establishes basic owned-window GDI painting through both paths; it
does not establish physical Mac display correctness or CEF browser painting.

The existing browser forwarder also passes a synthetic x64 helper test on this
native engine: literal/empty/Unicode arguments and child exit status are preserved;
after bounded termination its dummy child is absent before prefix cleanup.
Evidence is `20261006-214354-96166-codex-native-browser-fixture` and
`20261006-214424-96288-codex-native-browser-fixture` / `20261006-214427-96308-codex-native-browser-fixture`.
This does not establish that the actual CEF browser works. A live Steam
single-process trial has not been performed; that mode reduces browser process
isolation and is not enabled by the native launcher.

`probe-native-steam-browser.py` prepares that experiment as a dry run by
default. It takes the same explicit Steam directory and native prefix, plus
`--wrapper` pointing to the compiled `Tools/steam-browser-probe.c` forwarder.
Only `--run-experiment` permits replacement. The experiment adds browser
`--disable-gpu --single-process` and Steam `-noverifyfiles` for that session;
the latter skips startup verification so Steam does not immediately replace
the diagnostic helper. These are experimental isolation/verification changes,
not shipping defaults.

The driver backs up the official executable, refuses running Windows Steam
or CS2 sessions, and stops/waits for its native prefix before restoration.
It retains displaced files in recorded recovery paths and publishes files
exclusively so concurrent updater/user replacements are preserved. Cleanup
failures produce `recovery-required` with the backup location. All 27 offline
tests pass, including interruption, updater races and process-check failure;
the real already-stopped-prefix cleanup and read-only validation also pass.
These checks establish experiment preparation, not actual browser usability.

The repeated tier0 allocation failures are followed by successful same-size
unbounded allocations. They are consistent with address-range capability
probes, rather than proof of exhausted RAM or the observed startup blocker.

Evidence under `work/gamebridge-wine-fex/portable-runs`:

| Check | Receipt / log directory |
| --- | --- |
| Fresh native prefix boot, exit 0 | `20261006-203151-55126-codex-native-cs2` |
| FEX x64 thread/TLS/LastError pass, exit 0 | `20261006-203239-55505-codex-native-cs2` |
| DXMT nine pixel checks pass, exit 0 | `20261006-203319-56180-codex-native-cs2` |
| Long-path CRT fail-fast captured; child reaped | `20261006-203953-59956-codex-native-cs2` |
| Directory-symlink root search / failed gameinfo lookup | `20261006-205040-66909-codex-native-cs2` |
| Correct full-install drive mapping; SDL window / D3D11 device | `20261006-205139-67538-codex-native-cs2` |
| Actual Steamworks error dialog labels | `20261006-205418-69725-codex-native-cs2` |
| Genuine Steam sign-in; unsupported cross-process browser swapchain | `20261006-205505-70228-codex-native-cs2` |
| Software browser flags; sign-in window exists | `20261006-205619-71155-codex-native-cs2` |
| Steam in a short subdirectory; normal update verification, no false free-space error | `20261006-210253-74885-codex-native-cs2` |
| Final native helper reaches sign-in; 60-second deadline exits 124 and cleanup exits 0 | `20261006-210448-76304-codex-native-cs2`, `20261006-210549-77044-codex-native-cs2` |
| Software browser blank/black, confirmed by user | `20261006-214749-97923-codex-native-cs2` |
| Native ARM64 GDI owned-window pixel pass | `20261006-215656-3712-codex-native-browser-fixture` |
| Translated x64 GDI owned-window pixel pass | `20261006-215715-3878-codex-native-browser-fixture` |

Game binaries and graphics stages were not replaced. The app's existing runtime
and normal Steam prefix were not promoted to this development engine. CS2 video
configuration hashes remain unchanged after these startup checks.

## Direct3D 11 through DXMT — 1 October 2026

- `build-llvm.py` builds LLVM 15 libraries for arm64 (DXMT's DXBC -> AIR shader
  converter) from the pinned source in the Metal lab: no tools, no targets,
  assertions off.
- `build-dxmt.py` cross-builds pinned DXMT v0.80 (`589adb7`) in one Meson run:
  ARM64EC `d3d11`, `dxgi`, `d3d10core`, `winemetal` (16 KB sections, static
  libc++) and arm64 `winemetal.so` linked against this Wine. Changes
  (`patches/dxmt-arm64ec.patch`): the window bridge uses Wine's exported Mac
  driver functions instead of Wine 8's private structures; `page_size` option
  (16384 natively, for Metal no-copy buffers); two missing standard includes; and
  the public Metal atomic API instead of an internal builtin whose signature
  changed.
- Wine exports `OnMainThread`, `macdrv_get_cocoa_window` and the three Metal
  view functions from `winemac.so`.
- Portable mode searches `WINEDLLPATH` before the build tree, so add-ons such as
  DXMT replace Wine's builtins. `run-portable.py --dll-path` sets it and links
  add-on DLLs that Wine lacks (winemetal) into `system32`. Use with
  `--dll-overrides='mscoree,mshtml=;d3d11,dxgi,d3d10core=b'`.
- Wine's loader rewrote the x18 reads in DXMT's own DLLs too (6 in d3d11, 5 in
  dxgi, 3 in winemetal), as intended for any ARM64EC code.
- DXMT is ARM64EC-only: pure ARM64 Windows programs cannot load it (c000007b).
  Games are x64, so this covers them; an ARM64X build would be needed otherwise.

## Fonts and thread contexts — 26 September 2026

- `build-host-libs.py` (formerly `build-tls.py`) builds every native library
  Wine loads at run time into `stage/host`, one table entry per library. It now
  includes FreeType 2.14.3 (checksum-verified, macOS zlib/bzip2, no PNG,
  HarfBuzz or Brotli); Wine is configured with FreeType instead of
  `--without-freetype`. With fonts available, Chromium's win32u callback loop
  is gone.
- **Thread contexts erased the TEB.** Wine's syscall dispatcher saves the TEB
  in the frame's x18 slot and reloads it from there. On Windows X18 is always
  the TEB, but on Darwin a captured context carries x18 = 0, so
  `NtSetContextThread` (used by suspend/resume in Chromium and FEX) overwrote
  the slot and the next syscall read a NULL TEB. Portable mode no longer writes
  X18 from a context, and the dispatcher re-reads the TEB with the TSD helper.
  This removed the recursive exception storms and the resulting stack
  overflows.

## TLS and thread stacks — 23 September 2026

- `build-host-libs.py` builds GMP, Nettle and GnuTLS from checksum-verified release
  archives (checksums cross-checked with Homebrew's formulas) into
  `stage/host`. It compiles in `~/Library/Caches/GameBridge/host-libs-build`, because
  libtool breaks on the "Application Support" path, and supplies a stand-in
  `pkg-config` (this Mac has none; all library locations are passed explicitly).
  Wine's configure picks it up and `run-portable.py` adds the stage to
  `DYLD_FALLBACK_LIBRARY_PATH`, since Wine loads it by bare name.
- The host TEB helper used by Wine's syscall dispatchers now reads the TSD slot
  directly, using 16 bytes of stack instead of 704; both it and the PE-side
  `NtCurrentTeb` return NULL for a thread without Wine thread data.
- Portable mode reserves at least 8 MB per thread stack (address space only),
  because FEX compiles on the guest thread's own stack.
- On a stack overflow, portable mode logs the most frequent Windows-DLL
  addresses on the stack, which exposes recursion loops.
- Both runners disable Mono/Gecko by default: an automatic prefix update after a
  Wine rebuild otherwise waits on their download dialog.

## Steam on the native engine — 23 September 2026

Steam was started from its existing install folder (reached through `Z:`) in the
isolated `full` prefix; the old engine's prefix is untouched. Fixes:

- **Setup hung on Wine Mono.** `mscoree`'s registration waits for a Mono
  download dialog. `run-portable.py --dll-overrides=mscoree,mshtml=` skips it;
  `wineboot -u` then completes and registers all services, which also fixed
  RpcSs and `GetAdaptersAddresses` (nsiproxy).
- **`LDAPUR` shared-data reads.** FEX emits acquire loads for x86's ordering;
  the emulator now decodes them. This got Chromium past `chrome_elf.dll`.
- **Stack-free `NtCurrentTeb`.** The PE-side function now reads the TEB through
  `TPIDRRO_EL0` and `__wine_teb_tsd_offset` directly. The previous host veneer
  reserved 704 bytes per call and overflowed Chromium's 1 MB main stack.
- Stack overflows and exhausted thread stacks are logged with the native symbol
  and stack range in portable mode.

## Full prefix on the native engine — 23 September 2026

`build-wine.py build-all` builds the whole tree (8 jobs); `run-portable.py`
runs any command in a named isolated prefix. Fixes needed to boot a prefix:

- **Child processes used the wrong loader.** Running from a build tree, Wine
  re-execs `loader/wine`, whose default Darwin layout is SIGKILLed on this Mac.
  Portable mode now uses `loader/wine-16k-standard` beside it (`WINELOADER`
  cannot be used: Wine rewrites it as a DOS path for children).
- **execve EFAULT near the top of the address space.** Darwin's execve rejects
  argument/environment strings in the top 1 MB of the address space even though
  they are readable (verified in a standalone test). Wine put two environment
  strings on a thread stack there; they are now static, and portable Wine keeps
  a 2 MB margin below the host maximum. Exec failures are now logged with errno.
- **win32u read the fixed shared-data address** with atomic loads. ntdll.so
  exports `__wine_get_user_shared_data()` (the live mapping) and win32u uses it.
- **Shared-data emulator coverage.** PE and translated code can read the
  canonical page with any scalar load; the emulator now also decodes
  register-offset, unscaled (`LDUR`) and load-acquire (`LDAR`, `LDAPR`) forms.
  This fixed `RtlIsProcessorFeaturePresent`, which CS2 calls. Pair, vector and
  sign-extending loads still fault.
- **CPU ID registers from Wine itself.** Wine's macOS `get_core_id_regs_arm64`
  stub now builds the values from `hw.optional.arm.FEAT_*` and
  `hw.cachelinesize` (same mapping as `cpu-id-regs.c`), so wineboot writes the
  registry keys FEX reads.
- Unhandled-fault logs now name the native image and symbol for pc and lr.

## x64 through FEX — 23 September 2026

Four macOS obstacles stood between the built FEX DLL and running x64 code:

1. **16 KB host pages.** Upstream FEX links with 4 KB sections, so code and
   relocated data share a host page and relocation needs RWX. `build-fex.py
   --align16k` links with `--section-alignment=16384` (build flag only).
2. **x18 in static ARM64/ARM64EC code.** Darwin zeroes x18 on every kernel entry
   (a busy loop is enough; verified locally). Wine now rewrites x18 reads when it
   maps an image with native ARM code: `mov xd, x18`, `ldr/ldrh/ldrb [x18, #imm]`
   and `add xd, x18, #imm` branch to stubs that load the TEB from
   `*(TSD[thread_data_key])`, where the TSD base is `TPIDRRO_EL0 & ~7` (verified
   against `pthread_getspecific` across 8 threads, 1.6M reads). Stubs live in the
   zero tail of `.reloc`, which becomes executable; only ARM64/ARM64EC code-map
   ranges are touched, never x64 ranges. 43 sites in ntdll and 71 in FEX
   (including compiler-generated TLS accesses) are rewritten. ntdll exports the
   slot offset as `__wine_teb_tsd_offset`.
3. **x18 in FEX's generated code.** FEX's JIT emits TEB loads, so FEX itself
   changes (`patches/fex-darwin-x18.patch`, 40 lines): `HostFeatures` carries
   `WineTebTsdOffset`, filled from the ntdll export, and a `LoadTEB` emitter
   helper uses it. With no offset it returns x18, so other hosts emit upstream code.
4. **W+X memory.** Darwin refuses RWX mappings, `MAP_JIT` cannot be placed at a
   fixed address (`EINVAL`) or re-protected, and a JIT mode switched inside a
   signal handler is undone on return (all verified locally). Portable Wine
   instead never asks the host for W+X: guest x64 pages are never executed by the
   host, and ARM64EC pages that Windows marks W+X (FEX's code buffers) start
   writable and flip between RW and RX on the fault that needs the other.

Other fixes found on the way: ntdll's ARM64EC call guard now gets its cached EC
bitmap in `LdrInitializeThunk`, because FEX's initialization makes guarded calls
before `arm64ec_process_init` returns; the load-time W+X host-page rejection now
applies only to images with native ARM code; and `cpu-id-regs.c` builds the
AArch64 ID register values FEX needs (from `hw.optional.arm.FEAT_*` and
`hw.cachelinesize`, since macOS traps EL0 reads of the ID registers and
`CTR_EL0`). The runner writes them where wineboot would; Wine's own macOS
implementation of that data is still a stub.

Performance is unmeasured. Each newly compiled FEX block costs two page-protection
faults, and threads sharing a code page can contend on its protection.

Patches: `patches/portable-fex-x64.patch` (full Wine diff, superseding
`portable-arm64ec-startup.patch`) and `patches/fex-darwin-x18.patch`. The FEX
patch is AI-assisted and local to GameBridge: FEX's contribution policy forbids
AI-generated code upstream, so it must not be submitted to FEX. Evidence:
`portable-probe/20260923-080052-boundary-x86_64` (FEX pass, traced),
`portable-probe/20260923-080109-boundary-program` (CS2 import stop). The earlier
ARM64 thread, W+X rejection and live shared-data probes still pass.

## Verified locally

| Gate | Result | Evidence under `work/gamebridge-wine-fex` |
| --- | --- | --- |
| Xcode 27 ARM64 compiler | Compiles and executes native code | Compiler check; native binaries below |
| FEX ARM64EC module | Built; LLVM confirms ARM64EC metadata and all required exports | `fex-build-result.json` |
| Windows x64 acceptance fixture | Built with warnings treated as errors; not executed | `fixture/build-result.json` |
| Wine 11.18 native loader, Unix ntdll and server | Built as thin ARM64 Mach-O | `wine-build-host-result.json` |
| Upstream 4 KB layout | Killed with signal 9 before version output | `host-layout-probe/result.json` |
| 16 KB alignment, 16 KB PAGEZERO | Also killed with signal 9 | Same layout report |
| 16 KB alignment, standard 4 GB PAGEZERO | Exits 0; prints `wine-11.18` | Same layout report |
| Original upstream guest startup under standard layout | Baseline failed shared-data allocation, status `c0000017` | `guest-boundary-result.json`, `logs/guest-boundary.log` |
| Independent ordinary ARM64 memory probe | Normal allocation works; fixed low mapping fails (`errno=12`); Mach allocation returns 1 | `low-memory-result.json` |
| Modified Wine live shared data | Real wineserver section mapped above host minimum; 16 canonical faults handled; 1/2/4/8-byte reads and advancing clocks match | `portable-probe/20260922-135024-usd-aarch64/result.json` |
| Windows ARM64 entry and two threads | Exit 0; real kernel32/kernelbase/ntdll; TLS remains separate across 128 yields per thread | `portable-probe/20260922-135312-boundary-aarch64-hostpages/result.json` |
| Deliberate mixed writable/executable host page | Rejected before program entry; negative fixture success is not a Windows execution pass | `portable-probe/20260922-135331-boundary-aarch64-mixed/result.json` |
| Ordinary 4 KB fixture import setup | Unsupported host-page protection; clean exit 53 after checking the failed protection call | `portable-probe/20260922-135334-boundary-aarch64/result.json` |
| Direct existing CS2 x64 executable | Exit 1 in 0.339 seconds; mapped CS2, then ARM64EC loader read a null x18-based TEB pointer | `portable-probe/20260922-140803-cs2-direct/result.json` |
| CS2 after ARM64EC TEB bridge fix | Previous fault absent; reaches translator loading and exits 53 because `xtajit64.dll` is absent | `portable-probe/20260922-142559-boundary-program/result.json` |
| ARM64 threads after ARM64EC fix | Real kernel32, two threads, deterministic TLS and LastError checks; exit 0 | `portable-probe/20260922-142637-boundary-aarch64-hostpages/result.json` |
| Memory regressions after ARM64EC fix | Mixed W+X image still rejected; live shared-data probe passes | `portable-probe/20260922-143249-boundary-aarch64-mixed/result.json`, `portable-probe/20260922-143310-usd-aarch64/result.json` |

The compiler, FEX DLL, fixture, and layout-probe receipts include hashes. A build
receipt is evidence of a build, not runtime compatibility or performance.

### Direct CS2 startup diagnostic

The 22 September direct launch used the existing local GameBridge copy of
`game/bin/win64/cs2.exe`, the native `wine-16k-standard` host, and the isolated
`gamebridge-portable` prefix. No game copy, Steam session, CrossOver runtime or
graphics-setting change was involved. The prefix does not yet have FEX installed;
this diagnostic cannot establish online compatibility.

The first captured fault is in the ARM64EC `loader_init` at `loader.c:4462`,
before `load_arm64ec_module`. Symbolization and disassembly identify
`mov x8, x18; ldrh w8, [x8, #0x17ee]`, implementing
`NtCurrentTeb()->SkipLoaderInit`. The captured x18 is zero and the fault address
is `0x17ee`. Exception dispatch then recursively faults and ends with stack
overflow. This is a concrete failure in the ARM64EC thread-environment path;
the original native ARM64 bridge did not cover it.

The isolated server was cleaned up successfully. Computer-use app inventory
after the original run showed no running Counter-Strike game.

The subsequent fix exports ARM64EC `NtCurrentTeb` and tail-branches directly to a
loader-installed native host veneer. It bypasses EC call classification only for
that trusted callback. The veneer preserves full SIMD/register/status state and
obtains the per-thread Windows TEB through public pthread TLS without changing
Darwin x18. Four raw x18 PEB accesses use a process-wide PEB cache instead; the
full call guard receives its stable EC bitmap pointer before publication.
Independent source review found no material ABI or cache-lifetime defect.

The direct CS2 retest no longer faults at `loader_init`; it reaches
`load_arm64ec_module` and reports missing `xtajit64.dll`. FEX is not installed or
selected yet. Native ARM64 thread, mixed-protection and live shared-data regression
checks pass within their stated scopes. This is a startup-crash fix, not game
execution or an ARM64EC thread test.

The full current patch is
[patches/portable-arm64ec-startup.patch](patches/portable-arm64ec-startup.patch),
with hashes and evidence in its adjacent JSON file. The original ordinary-ARM64
patch is retained as the earlier baseline. The runner now accepts `--program PATH`
for a bounded direct launch and never labels an arbitrary program a game pass.

Next is local FEX adaptation, installation, and x64 execution. Automatic approval
review rejected the FEX source edits because its AGENTS.md prohibits AI-generated
contribution code and requested explicit user approval for this local adaptation.
No FEX source files have been modified. The `--fex` setup option and tracked-patch
FEX build receipts are prepared but have not yet been executed.

## Integrated changes and limits

- `TASK_VM_INFO` supplies the actual host minimum and maximum. The minimum varies
  with ASLR and can be above 4 GB; fixed and range allocations respect it without
  changing Windows' documented virtual-address constants.
- A high shared-data reservation is replaced by the live, read-only wineserver
  section. The fault handler implements only validated unsigned-immediate scalar
  loads from the canonical 4 KB range. Naturally aligned loads preserve scalar
  atomicity; unaligned byte assembly and unsupported instructions remain limited.
  The unused 12 KB host-page tail has zero Wine protection metadata, but Darwin
  still enforces physical protection at 16 KB granularity.
- PE final permissions are staged together before host protections are applied.
  This removes transient W+X requests caused by partially updated neighbouring
  sections. Final W+X host-page unions and flat W+X images fail explicitly. This
  does not provide general independent 4 KB host protection.
- The native ARM64 PE `NtCurrentTeb` bridge is installed before PE entry and uses
  Wine's existing public pthread TLS. Host syscall, Unix-call and callback paths
  fetch the virtual Windows TEB without overwriting Darwin x18. The host veneer
  preserves volatile integer state, full SIMD registers and status registers.
  The two-thread executable exercises actual thread startup and API transitions.
- ARM64EC now has the reviewed direct-branch callback bridge described above;
  translated x64 execution and ARM64EC thread tests remain pending. Native ARM64
  PE callback/exception/debug assembly still contains
  direct x18 accesses; those paths, signal interruption and full unwind behavior
  are not covered by this successful normal-execution test.

The test prefix has links to four real Wine-built system DLLs. Full wineboot
installation is not built or validated; its missing-program warning remains in
the logs. The diagnostic loader still skips wrapper re-exec, so child-process
routing is unverified. A Windows thread is not a Windows child process.

Build and run receipts bind source changes, binaries and logs. The reusable patch
is [patches/ordinary-arm64-startup.patch](patches/ordinary-arm64-startup.patch),
against the pinned Wine revision below. Independent Sol reviews inspected shared
data, the host ABI veneer, PE callback initialization and protection staging.

## Original low-address failure and platform research

Unmodified Wine needs the Windows shared-data page below 4 GB before its first
Windows thread can start. The memory probe enumerated the next real region above 4 GB, so there
was no ordinary low mapping to remove or overwrite. Both tested public allocation
interfaces rejected the low address.

This measured result agrees with Apple's published XNU implementation: hard
PAGEZERO raises the VM map's minimum address during executable loading, and that
minimum cannot be lowered afterward. See Apple's
[Mach-O loader](https://github.com/apple-oss-distributions/xnu/blob/f6217f891ac0bb64f3d375211650a4c1ff8ca1ea/bsd/kern/mach_loader.c)
and [VM map implementation](https://github.com/apple-oss-distributions/xnu/blob/f6217f891ac0bb64f3d375211650a4c1ff8ca1ea/osfmk/vm/vm_map.c).
The published snapshot supports the mechanism; the local probe establishes the
observed behavior on this Mac.

The separate Xcode 27 Personal Team provisioning retry could not include
`com.apple.developer.cross-architecture-support-unmanaged` in the profile
(`loader-xcode27/result.json`). That failure does not establish that a paid
membership would resolve it. No entitlement was removed to manufacture a pass.

Public provisioning research, 21 September: the August Wine announcement's claim
of free-account entitlement availability is not a verified activation procedure.
In a [September follow-up](https://list.winehq.org/hyperkitty/list/wine-devel@list.winehq.org/message/EYMEAE4QQE2CR4OBITUENL3LB67ECDLU/),
the maintainer said he did not have a free account available to test and asked
whether the portal exposed "Cross-architecture Compatibility Framework". The
[same public discussion](https://list.winehq.org/hyperkitty/list/wine-devel@list.winehq.org/thread/CKG5CEN2BE5VRXZ7O7NX4YUSBH3247WH/)
contains a free-account report that the portal was inaccessible and the
entitlement was blocked in Xcode/manual configuration. Apple's
[account overview](https://developer.apple.com/help/account/basics/about-your-developer-account)
says Personal Team identifiers, devices, certificates and profiles are managed
directly in Xcode; access to the web Certificates, Identifiers & Profiles tools is
a developer-program membership resource. Apple's public macOS capability table
does not list this particular capability. Absence from that table is not proof
that Apple cannot grant it.

Consequently, do not ask the user to log into the portal merely to repeat the
unverified free-account path. Public research and the existing local failure are
sufficient to identify an unresolved access/documentation issue. A concrete
Personal Team provisioning procedure or clarification from Apple/Wine is needed
before another signing retry. No paid-membership purchase is justified by the
evidence collected so far. The user requested public research instead of account
access; no browser sign-in or account inspection occurred during this research.

The original integration path requires a process layout that permits the necessary
guest addresses. The subsequent [engine-path investigation](../ENGINE_PATH_RESEARCH.md)
identified a separate adaptation path using high shared-data storage and explicit
low-address/TEB handling. Its isolated memory and two-instruction TEB probes pass
on this Mac without restricted entitlements. Those initial probes did not load
Wine or FEX; the 22 September integration results above now add actual native
Wine and a bounded Windows ARM64 execution test.
Changing one Wine pointer or skipping its allocation still does not establish
Windows compatibility. The next gate is a real Windows fixture through FEX and
native Wine with those contracts implemented and checked. Repeating the unchanged
CS2 launch would not resolve the demonstrated startup failure.

## Reproduce with the already prepared tools and sources

Run from the workspace with the bundled Python 3.12 interpreter. Each build uses
one compiler worker. These are local reproduction commands, not a fresh-machine
installer; the toolchain/source download receipts are in the lab.

```sh
python3 GameBridge/EnginePrototype/wine-fex/build-fex.py configure
python3 GameBridge/EnginePrototype/wine-fex/build-fex.py build
python3 GameBridge/EnginePrototype/wine-fex/build-fixture.py
python3 GameBridge/EnginePrototype/wine-fex/build-wine.py configure
python3 GameBridge/EnginePrototype/wine-fex/build-wine.py build-host
python3 GameBridge/EnginePrototype/wine-fex/probe-host-layout.py
python3 GameBridge/EnginePrototype/wine-fex/probe-guest-boundary.py
```

The old final command is expected to exit 1 at its original memory boundary. The
layout probe's success only means one native version handler ran. Wine is built
without FreeType. The current portable route also builds NLS and the core PE DLLs:

```sh
python3 GameBridge/EnginePrototype/wine-fex/build-smoke.py
python3 GameBridge/EnginePrototype/wine-fex/build-wine.py build-support
python3 GameBridge/EnginePrototype/wine-fex/build-wine.py build-host
python3 GameBridge/EnginePrototype/wine-fex/build-wine.py build-pe-core
python3 GameBridge/EnginePrototype/wine-fex/probe-portable-wine.py --probe usd
python3 GameBridge/EnginePrototype/wine-fex/probe-portable-wine.py --probe boundary --fixture aarch64-hostpages
python3 GameBridge/EnginePrototype/wine-fex/probe-portable-wine.py --probe boundary --fixture aarch64-mixed
```

These three portable tests pass within their stated scopes. The mixed fixture's
runner exits 0 only when the deliberately incompatible image is rejected; its
`windows_fixture_verified` stays false. `--fixture aarch64` remains a failing
compatibility test for 4 KB import-table permissions. The runtime needs ordinary
local Unix-socket and Mach bootstrap IPC: the Codex execution sandbox denied
these, so tests ran outside that sandbox. This is separate from Apple's restricted
cross-architecture entitlement; no security setting or signing entitlement changed.

Pinned inputs:

- Wine 11.18: `7b3fff76fa5178f6ce0141b2c776afa2a822f101`.
- FEX: `177542e673b1f7d2179307c176ac8dd696784bed`; required submodule revisions
  are recorded in `fex-build-result.json`.
- LLVM-MinGW: official `20260908` macOS universal UCRT release; downloaded
  archive digest checked against the release asset metadata.
- Fixture compiler: existing Zig 0.16.0; compiler hash recorded in its receipt.

Builds, sources, caches and diagnostic prefixes physically remain under:
`/Users/conordart/Library/Application Support/GameBridge/Development/2026-09-06-cs2/work/gamebridge-wine-fex`.
The workspace `work` path is a symlink to local storage. No game copy was added.

## Acceptance and cleanup rules

The fixture tests child-process IPC, thread/TLS isolation, adjacent protected
4 KB pages, a D3D11 triangle readback and a bounded Present loop. Its marker is
`GAMEBRIDGE_FIXTURE_PASS ... runtime_provider=UNVERIFIED`; CPU-only mode explicitly
reports an incomplete result. Window presentation requires timer-initiated closure
after its intended lifetime. Visible rendering still needs direct UI inspection.

A future integration runner must verify the latest fixture hash, native host
identity, loaded FEX and DXMT module identities, correct child-process routing,
and actual rendering before accepting a combined engine pass. Steam and official
online play remain separate acceptance gates.

The guest-boundary probe deliberately skips the initial wrapper re-exec to reach
the first VM failure in the isolated standard-layout variant. It cannot validate
child routing or a full Wine launch. It does not load FEX or claim a fixture pass.

Build commands use dedicated process groups with timeout/interruption cleanup.
Normal exit, nonzero exit and timeout of a process with a child were exercised;
the timed-out child no longer existed. Failed fixture rebuilds remove the old
executable before compiling. No Steam account files, CrossOver runtime, graphics
settings, or system security settings were used or changed in these tests.

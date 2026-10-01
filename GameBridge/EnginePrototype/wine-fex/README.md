# Native Wine/FEX integration status — 23 September 2026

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
resizing and swap-chain recreation. Steam's client and Chromium browser run
without crashing; Steam's window was black before Direct3D existed and has not
been rechecked with DXMT. CS2 has not been run with DXMT yet. Input, audio,
32-bit programs and performance remain unverified.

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

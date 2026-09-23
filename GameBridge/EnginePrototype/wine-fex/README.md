# Native Wine/FEX integration status — 22 September 2026

A minimal **Windows ARM64 PE program now executes through the modified native Wine
host**, using real Wine system libraries. It creates a second Windows thread,
checks distinct thread IDs and TLS values across yields, checks LastError, writes
its success marker through WriteFile, and exits 0. The passing fixture separates
sections on 16 KB boundaries. This is an isolated development runtime, not a
replacement for the app's existing runtime.

**CS2 now passes the former ARM64EC thread-data startup crash and reaches the
x64 translator-loading step.** It then exits with `c0000135` because no translator
is installed in the isolated prefix. The x64/FEX execution path, DXMT and Steam
remain unverified. ARM64EC application execution and precompiled ARM64 binaries
with direct x18 accesses remain unsupported.
An ordinary 4 KB-aligned fixture still cannot temporarily make its import table
writable when it shares a host page with executable code; it exits with a recorded
error. The passing ARM64 fixture does not resolve that compatibility limit.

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

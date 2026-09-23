# Engine path investigation — updated 22 September 2026

## Outcome and scope

Develop a reusable Windows-game runtime for GameBridge on macOS ARM64. CS2,
launched through real Steam with official online play, is the first end-to-end
integration target. The product must also support other games: implement common
CPU, memory, Windows API, graphics and process behavior in the shared engine;
keep title-specific launch data and compatibility options in game profiles.
See [the product requirement](../README.md#product-requirement-multiple-games).
This investigation must advance an executable prerequisite as well as inspect
alternative implementations. Game-independent tests establish shared contracts;
compatibility and performance must then be verified separately for each game.

Preserve graphics quality. Exclude CrossOver runtime, Rosetta dependence, virtual
machines, streaming, disabled system protections and authentication/anti-cheat
bypasses. No Apple sign-in or purchase is needed for this investigation. Keep
sources/builds/caches outside iCloud and use one compiler worker. Existing engines
and game/account files remain untouched by the isolated prerequisite test.

Depth: full. A successful low-level probe is not evidence of Windows, Steam,
graphics, CS2 or online compatibility. This document is an active coverage ledger,
not a declaration that the app works.

## Coverage ledger

| ID | Scope / dependency | Method and exit criterion | Status |
| --- | --- | --- | --- |
| S1 | Existing native Wine/FEX failure | Read receipts/source and identify the first measured failure without repeating a known failed launch | VERIFIED: ordinary host rejects fixed `0x7ffe0000`; see wine-fex/README.md |
| S2 | Other implementations; independent of S1 | Inspect current primary code/status; identify transferable mechanisms and missing Steam/CS2 evidence | INSPECTED: Madeira, Boxedwine64, Ferrum, Blink, upstream Wine/FEX |
| S3 | Software guest addressing; follows S1 | Execute real x86-64 memory operations with host backing above 4 GB, 4 KB protections, native buffer access and bounded timing; assert actual JIT use | VERIFIED for selected prerequisites: 30 cases pass; broader instruction/memory model remains incomplete |
| S4 | Native Wine/FEX ordinary-process adaptation; S1/S2 | Resolve low-address, x18, instruction/ABI, JIT, page and process interfaces from actual source; identify the minimal safe next integration | PARTIALLY VERIFIED: real Wine live shared data and a Windows ARM64 two-thread/TLS/API program now pass; ARM64EC/FEX and general 4 KB protection remain unproven |
| S5 | Steam and official online; S4 | Real Steam authentication, child process isolation, game launch and official matchmaking in the selected runtime | INSPECTED: selected binary architectures only; no selected runtime has passed authentication/game launch |
| S6 | Graphics/performance; S4 | Correct D3D11 presentation, preserved quality and measured frame-time distributions in gameplay | NOT INSPECTED this investigation; microbenchmarks cannot satisfy this gate |
| S7 | Delivery and decision | Reconcile evidence and choose next implementation gate with concrete stop conditions | COMPLETE for this investigation: select the native Wine/FEX adaptation below; application delivery remains open |

## Findings requiring care

- WIE already has a software guest address space. Do not describe this as a new
  architectural invention or restart its Windows API implementation under a new
  name. Its CPU/memory layer can establish an isolated prerequisite; its incomplete
  Windows services and graphics remain separate problems.
- FEX currently uses identity-mapped guest addresses in instruction fetch, scalar,
  vector, atomic and bulk memory operations, and native ARM64EC boundaries. A
  two-function load/store patch does not implement a correct software MMU.
- Madeira reports playable x64 games on iOS and publishes its modified sources.
  This challenges any claim that all ordinary-process alternatives are infeasible.
  It does not establish working CS2 or completed Steam authentication on macOS.
- Madeira's thread-based process emulation addresses iOS restrictions. macOS
  already supports separate processes; importing that model would need a concrete
  justification and could damage Steam process isolation.
- Relocating Wine's C pointer for shared data does not automatically handle literal
  Windows guest reads of `0x7ffe0000`. Both sides must be inspected/tested.

## Primary references

- [Wine native ARM64 macOS mechanisms](https://list.winehq.org/hyperkitty/list/wine-devel@list.winehq.org/message/CKG5CEN2BE5VRXZ7O7NX4YUSBH3247WH/)
- [Apple JIT guidance](https://developer.apple.com/documentation/apple-silicon/porting-just-in-time-compilers-to-apple-silicon)
- [Apple ARM64 ABI](https://developer.apple.com/documentation/xcode/writing-arm64-code-for-apple-platforms)
- [Madeira source and reported game status](https://github.com/willfaust/Madeira)
- [Madeira Steam handoff](https://github.com/willfaust/Madeira/blob/main/STEAM_CEF_HANDOFF.md)
- [Boxedwine64 status](https://github.com/andrewnakas/Boxedwine64)
- [Ferrum status and closed source boundary](https://github.com/PyroSoftPro/Ferrum)
- [Blink Linux user-space emulator](https://github.com/jart/blink)

Sources are project claims/code, not independent gameplay verification. Exact
source revisions and local results will be recorded with each executable test.

## What other implementations actually establish

**Madeira is a useful implementation reference, not an entire macOS runtime to
copy.** Its author reports Thumper and ULTRAKILL gameplay on iOS. The inspected
source relocates Wine-owned shared data, transforms ARM64EC thread-data accesses,
and retains fault-based fallbacks. The Steam handoff describes an interactive CEF
login UI alongside unresolved rendering/crash and TLS/WebSocket login problems.
It does not demonstrate CS2 or official matchmaking. macOS can retain real
wineserver/child processes; Madeira's pseudo-processes address an iOS restriction
that we do not have.

Pinned source mechanisms at Madeira `97e2ce26e6dc9e4a38976f3b5deb9272d64558eb`:

- [Hot Wine reads use a high shared-data alias; canonical reads otherwise fault](https://github.com/willfaust/Madeira/blob/97e2ce26e6dc9e4a38976f3b5deb9272d64558eb/build/win32u-unix/message_ios.c#L48-L68).
- [ARM64EC x18 instruction transformation](https://github.com/willfaust/Madeira/blob/97e2ce26e6dc9e4a38976f3b5deb9272d64558eb/build/ntdll-unix/virtual_ios.c#L3645-L4010)
  recognizes selected load/store, pair, MOV and ADD/SUB forms. It uses branches to
  generated trampolines and must distinguish instruction words from literal data.
  Unsupported encodings, scratch-register conflicts and branch range are real
  coverage constraints, not minor details.
- [FEX's adapted TEB load macro](https://github.com/willfaust/FEX/blob/053c385ecc9090702e4959a1d96752ea918a6110/Source/Windows/ARM64EC/Module.S#L4)
  reads a dynamically discovered pthread slot. That raw pthread layout is not a
  documented Apple ABI. A GameBridge experiment should use a call-preserving
  veneer and public `pthread_getspecific`, and measure its cost, before considering
  a platform-specific optimization.

The previously suggested full software memory model remains a general fallback,
but it would require translating pointer-bearing Wine/native interfaces as well
as instructions. The smaller Wine/FEX experiment is high native allocations plus
explicit handling of mandatory low-address contracts and thread-data accesses.
It must fail visibly on an unsupported contract rather than silently accepting an
incompatible program.

Boxedwine64's current x64 path is an interpreter with incomplete networking and
very slow reported 3D rendering; useful reference code, not a CS2 delivery engine.
Blink supplies x64 Linux emulation on macOS but not an integrated Steam/Vulkan
gaming stack. Ferrum's public documentation describes a closed, incomplete engine;
there is no auditable source or end-to-end CS2 evidence available there.

## Concrete blockers and discriminating tests

| Blocker | Candidate resolution | Evidence required before advancing |
| --- | --- | --- |
| Canonical low Windows addresses | High Wine allocation plus explicit translated access/alias; general software guest addresses where necessary | API-based and literal `0x7ffe0000` reads return the same live shared data; writes fault; child processes install independent valid mappings |
| Native ARM64EC uses reserved x18 for TEB | Transform relevant instructions to a call-preserving thread-data veneer | Original destination changes only as specified; other GPRs, flags, FP/SIMD and stack survive; distinct thread values survive scheduling/signals; unsupported encodings rejected |
| 4 KB guest protection on a 16 KB host | Software permissions and page-aware memory slow paths | Scalar/vector read and write faults are precise, including a denied second page; cached permissions invalidate correctly |
| x86 atomicity/order and exceptions | Correct translated atomics, ordering and fault reconstruction | Concurrent native translated tests, cross-page/alignment cases, guest RIP/register preservation; microbenchmarks alone insufficient |
| Executable memory, PE relocation and unwind | Normal macOS JIT write/execute discipline plus guest/native code address maps | Real ARM64EC/FEX calls, callbacks, exceptions and thread entry/exit with verified module identity |
| Steam helpers and process isolation | Preserve macOS Wine processes and normal Steam launch chain | Real child process/IPC/TLS lifecycle; determine required 32-bit helpers from behavior rather than assume every helper is optional |
| D3D11 quality and frame pacing | DXMT integration after the ABI/process gate | Readback + visible rendering; then unchanged-quality gameplay with frame-time distribution, not menu FPS |
| Official online | Unmodified Steam/game authentication in functioning runtime | Actual official matchmaking connection; no bypass/fake success codes |

## Local evidence gathered in this investigation

The isolated probe uses the existing WIE CPU crate and runs actual x86-64 bytes in
its Cranelift ARM64 JIT. It neither loads Wine/FEX nor implements Windows API mocks.
Its report explicitly leaves Windows/Steam/CS2/graphics false.

- Low memory: literal guest `0x7ffe0000` can be read from backing above 4 GB in an
  ordinary thin ARM64 executable with no restricted entitlement.
- Scalar protection: distinct 4 KB permissions, changes after warm execution, and
  cross-page scalar reads/writes passed the initial strengthened tests.
- Flat-buffer host interface: translated guest storage worked with a real POSIX
  pipe, including rejection of denied writable/cross-page host spans. This is not
  proof of nested Windows structures, callbacks or the whole Wine ABI.
- Concurrency: the original synchronized locked-XADD test lost updates (about
  252–259 thousand observed versus 400 thousand expected), all through JIT code.
  The initial unsynchronized test had passed; it was insufficient evidence.
- Vectors: enabling Cranelift's verifier caused the tested MOVDQU sequence to fall
  back to interpretation. A diagnostic run with verification off exposed a second
  defect: a cross-page vector store modified its first half before faulting on the
  protected second half. Verification remains required in the acceptance runner.
- Timing: raw counter-loop timings are diagnostic only. They do not isolate memory
  translation cost, model gameplay, or predict FEX/CS2 FPS.

Artifacts live under the local development root, in `work/gamebridge-memory-probe`.
`result.json` binds source/compiler/binary/log hashes; prior failing reports/logs
are archived on subsequent runs. Compiler workers: one. No additional game copy.

Only selected PE headers were read from the existing Steam/CS2 install:
`steam-cs2-binary-architectures.json` and `steam-helper-architectures.json`.
`steam.exe`, `steamclient64.dll`, `steamwebhelper.exe`, `libcef.dll`, 64-bit overlay,
and CS2 are x64. The install also contains x86 SteamService and other helper
executables. This removes the assumption that Steam's main process must be x86;
it does not establish that every x86 helper can be omitted. Account files were
not read and Steam was not launched during this investigation.

## Completed implementation and independent review

The final CPU acceptance run passes 30/30 cases (10 cases in each of sticky, slow
and pin memory modes), with Cranelift verification enabled and no interpreted
instructions in the tested sequences. Source inputs remained unchanged during
the run. The corrected CPU source and full input diff are bound to the receipt.

Concrete fixes in the existing WIE CPU:

- Locked XADD now routes to an atomic helper; the synchronized two-thread test
  retains all 400,000 updates. Width tests cover 8/16/32/64-bit forms, normal and
  cross-page addresses, carry/overflow/parity flags, source-register width and
  denied-write nonmutation. A missing XADD flag-state writeback and invalid
  32-bit IR conversion were also found and corrected.
- SIMD bitcasts now use explicit byte order accepted by the Cranelift verifier.
- The tested 128-bit vector store validates the entire span before mutation,
  preventing a partially committed write when the second guest page is denied.
  This is precise fault behavior, not a claim of a concurrently atomic 128-bit
  store.

LOCK XADD's unaligned software fallback serializes with other XADD operations.
It does not establish atomicity against ordinary accesses or general x86 ordering.
Existing LOCK CMPXCHG, locked arithmetic/bit operations and implicit memory XCHG
still need a shared correct implementation. These limits disqualify the current
WIE CPU from being declared a complete Windows execution engine.

The separate native test patches two synthesized ARM64 instructions into
call-preserving branches using public `pthread_getspecific` and MAP_JIT. It
accepts exactly `MOV X0,X18` and `LDR X0,[X18,#0x60]`, and rejects nearby unsupported
forms. Two pthreads use distinct TEBs through 10,000 yields each. Return values,
representative GPR/SIMD registers, NZCV, FPCR/FPSR and SP are checked. Unwind,
signals, reentrancy, live module patching and other x18 forms are not tested.

Both executables are thin ARM64, linker ad-hoc signed, with no TeamIdentifier or
entitlements. `signature-audit.json` records codesign's successful inspection.
Host checked: macOS 27.0 build 26A428, ARM64. These are observations on this OS;
they cannot guarantee compatibility with a future macOS release.

An independent GPT-5.6 Sol review checked the final receipts and probes and found
no material false-pass within these explicitly bounded claims. The broader app,
Steam and game gates remain open.

## Selected path and next executable gate

22 September development update: the high shared-data mechanism is integrated in
real native Wine, backed by the actual wineserver section rather than a snapshot.
The loader now respects the ASLR-dependent host address minimum and applies final
PE permissions together, avoiding an intermediate W+X host page. Host transitions
and Wine-built native ARM64 PE code use a public pthread TEB bridge. A real Windows
ARM64 executable with 16 KB-aligned sections creates two Windows threads, verifies
separate TLS values over yields, checks LastError, writes output and exits 0.

Evidence: `work/gamebridge-wine-fex/portable-probe/20260922-135312-boundary-aarch64-hostpages/result.json`.
The latest real shared-data test is `20260922-135024-usd-aarch64/result.json` in the
same directory. A deliberately incompatible RX/RW host-page fixture is correctly
rejected (`20260922-135331-boundary-aarch64-mixed`). An ordinary 4 KB-aligned
fixture still fails when the loader makes its import table writable next to code
(`20260922-135334-boundary-aarch64`); that failure now exits cleanly instead of
writing after a failed protection request. This limitation was not removed by
weakening host protection or editing a game binary.

The Windows ARM64 result is a new prerequisite, not the x64/FEX gate below. Full
wineboot, wrapper re-exec, Windows child processes, direct x18 PE assembly,
ARM64EC transitions, FEX-generated code, graphics and games remain open. The
current native bridge explicitly excludes ARM64EC. Preserve the working test
while implementing and measuring that separate ABI transition next.

See [the current runtime README](wine-fex/README.md) for exact reproduction and
the source patch. All builds use one compiler worker; no game/account access,
CrossOver dependency, Rosetta execution or Apple login was introduced.

Proceed with a macOS adaptation of native Wine + FEX + DXMT. Retain real macOS
processes/wineserver. Use Madeira's published mechanisms as implementation
references for high shared-data storage and explicit TEB/low-address handling;
do not copy its iOS pseudo-process model. Record and honor component licenses if
incorporating fork code. The two local probes were written for this investigation.

Keep WIE as a bounded instruction/memory diagnostic and fallback reference. Its
passing probes do not make it interchangeable with FEX and do not justify
reimplementing all Windows services as the primary delivery path.

The next gate is **one real x64 Windows fixture executing through the built FEX
module and native Wine host**, with recorded loaded-module identities. Implement
and verify in dependency order:

1. Wire a high, live Wine shared-data mapping and handle both API reads and
   literal guest `0x7ffe0000` reads. Demonstrate matching data and denied writes;
   simply skipping the failed allocation is not a pass.
2. Inventory actual ARM64EC TEB-access instructions and implement their required
   rewrites, FEX assembly access and per-thread initialization. Validate callbacks
   and exception state. Reject unsupported forms with the exact module/offset.
3. Demonstrate 4 KB guest protection behavior on the 16 KB host, including vector
   faults and synchronized execution, through **FEX/Wine**, not the WIE probe.
4. Run the fixture's real child-process/TLS/IPC checks. Add DXMT readback and
   visible presentation only after the ABI/process tests pass.
5. Then test unmodified Steam, its required helpers, CS2 launch and official
   matchmaking; measure frame-time distributions with preserved graphics quality.

A failed gate must identify the exact missing contract and produce a regression
case before the next edit. Do not retry Apple sign-in, repeat the known unchanged
CS2 launch, disable security, invent successful API responses, or declare a game
pass from a version string, fixture build or menu screenshot. If mandatory low
address/pointer contracts cannot be contained, reconsider the full guest-address
model explicitly, with its native-pointer bridge cost, rather than quietly
expanding one alias into an unreviewed memory model.

Reproduction commands (one compiler worker; outputs remain in local storage):

```sh
python3 GameBridge/EnginePrototype/wine-fex/probe-software-memory.py
python3 GameBridge/EnginePrototype/wine-fex/probe-teb-rewrite.py
```

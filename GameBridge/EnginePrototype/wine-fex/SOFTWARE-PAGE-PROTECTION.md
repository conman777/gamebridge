# Software 4 KB guest page protection on 16 KB hosts

Plan dated 16 October 2026. Replaces the Apple 4 KB process-mode route.

## Why the route changed

Apple's 4 KB process mode is not available to native ARM64 code. On macOS 27.0.1
`posix_spawnattr_set_4k_page_size_np` succeeds, but spawning any ARM64 image with
it fails with `EBADMACHO` (88) — including Apple's own `/usr/bin/true`. The same
request on an x86_64 image succeeds, and that child already runs with 4096-byte
pages under Rosetta. The mode is reserved for Rosetta; no linker layout or
self-granted entitlement changes that. The
[4 KB process candidate](patches/wine-native-4k-process-candidate.json) is
retired and kept only as reference.

The problem it was meant to solve is still real. Windows protects memory in
4 KB pages; the host protects 16 KB pages. Wine records exact 4 KB protections
(`pages_vprot`) but applies the **union** of the four guest pages to the host
page (`get_host_page_vprot`, `virtual.c:1119`). A read-only or no-access guest
page next to a writable one therefore stays writable or readable, and FEX's
direct loads/stores never notice. Guard-page hits also clear the guard bit on
the whole 16 KB host page (`virtual.c:5084`).

The [pe64 proof](../pe64/README.md#fresh-native-windows-memory-proof--october-14-2026)
showed that software-enforced 4 KB permissions work in an ordinary 16 KB
process. This plan brings that idea into the Wine/FEX/DXMT engine, which already
boots a prefix, runs Steam to sign-in and gets CS2 to a D3D11 device. WIE itself
is not the target engine: its Windows API coverage is far too small for Steam
and games.

## Design

The principle: **the host page may be stricter than the guest asked for, never
looser.** When it is stricter, a fault happens, and the fault is resolved in
software using the exact 4 KB table. FEX already works this way for
self-modifying-code tracking, so the machinery largely exists.

### 1. Host protection policy (Wine, `virtual.c`)

- A host page is **uniform** when its four guest pages have the same
  read/write protection. Uniform pages are protected exactly as today, with no
  extra cost. This is the overwhelming majority of memory.
- A host page is **mixed** when they differ. Mixed pages get the
  **intersection** of read/write permissions, so every access the guest is not
  allowed to make faults in hardware. Execute keeps the union: FEX reads x86
  code as data, and ARM64EC code in the same host page must stay executable.
- Guard and write-watch hits clear only the 4 KB page that was touched, not the
  whole host page.

Strictness is a per-prefix setting so it can be measured and rolled back:

| Level | Behaviour | Use |
| --- | --- | --- |
| 0 | Union everywhere (current behaviour) | Fallback and A/B baseline |
| 1 | Exact for protections the program sets at runtime (`VirtualProtect`, `VirtualAlloc`, guard, write-watch); union for the layout of image sections at load | **Proposed default** |
| 2 | Exact everywhere, including image section boundaries | Strict testing |

Level 1 is the default because image section boundaries (`.rdata` beside
`.data`) create mixed pages in every executable, and programs rarely depend on
a write to `.rdata` faulting. Making those exact costs faults and widens the
syscall exposure below for little compatibility gain. A level-2 run over the
test set will show whether that assumption holds.

### 2. Resolving a permitted access on a mixed page

Wine's signal handler (`virtual_handle_fault`) owns the 4 KB table, so it
classifies every fault on a mixed page first:

- **Not permitted at 4 KB:** raise a normal `EXCEPTION_ACCESS_VIOLATION` (or
  `STATUS_GUARD_PAGE_VIOLATION`) with the exact faulting byte. This is the
  correctness win.
- **Permitted at 4 KB:** the access must still be performed, without loosening
  the host page (other threads would then bypass protection). It is performed
  through a private **alias mapping**: a second, read-write view of the same
  16 KB host page, created with `mach_vm_remap(copy=FALSE)` when the page first
  becomes mixed and removed before the page is freed or remapped.

Who performs the access depends on where the faulting instruction is:

- **FEX JIT code (x86 guest).** Wine raises a private exception code that FEX's
  ARM64EC and WOW64 exception hooks claim. FEX reconstructs the guest state and
  re-runs that one guest instruction in single-instruction mode — the same path
  it uses today for inline self-modifying code
  (`Source/Windows/ARM64EC/Module.cpp:706`) — with memory operations routed
  through a checked helper (look up the 4 KB table, access via the alias).
  The guest RIP is then marked **sticky**, and blocks containing it are
  recompiled with checked memory operations, so a hot loop faults once rather
  than every iteration. This is WIE's sticky mode applied to FEX.
- **Native ARM64 code** (Wine's ARM64EC DLLs, DXMT, Wine's Unix side, libc).
  Wine's handler decodes the faulting load/store (LDR/STR and unscaled/paired
  forms, SIMD registers, acquire/release, LSE atomics), performs it through the
  alias and advances the PC. Load-/store-exclusive pairs cannot be emulated
  safely, so ARM64EC DLLs and DXMT are built with LSE atomics
  (`-march=armv8.4-a` or `-mcpu=apple-m1`). Any remaining exclusive drops that
  host page back to union protection, with a logged warning.
- **System calls** do not fault; they return `EFAULT`. The few Unix-side paths
  that write into guest buffers (`read`/`pread`/`readv`, socket receives, and
  the ioctl paths) retry through the alias when the target range is permitted
  at 4 KB. Level 1 keeps this rare: it needs the program itself to protect a
  page next to the buffer it passes in.

### 3. Self-modifying code tracking

FEX's MTRACK write-protects pages holding translated code, at host-page
granularity (`InvalidationTracker.cpp:366`). A data write elsewhere in the same
16 KB currently looks like self-modifying code and needs a needless
invalidation. With the 4 KB table available, the tracker invalidates only when
the written 4 KB page actually holds translated code; otherwise the write is a
permitted access, handled as in section 2. Both kinds of stricter-than-guest
fault then share one resolver.

### 4. Safety valves and visibility

- Per-page fault-rate limiter: a mixed page that keeps faulting after its
  instructions are sticky falls back to union protection and is logged.
- Counters for mixed pages, faults by class (denied, JIT-permitted,
  native-permitted, `EFAULT` retry, SMC), sticky instructions and fallbacks,
  written to the session diagnostics.
- An optional strict oracle (all FEX memory operations checked, like WIE's
  slow mode) for tests only. It is never a shipping default.

## Delivery stages

Each stage has a red test first, then the change, then the evidence. Runtime
fixtures are small authored programs. Steam and game runs still need the user's
go-ahead each time.

| Stage | Work | Done when |
| --- | --- | --- |
| 0 | Baseline. Retire the 4 KB candidate in docs and app text. Run the existing `pe64/native_memory_proof.c` guest (unchanged AMD64 PE) on the current Wine/FEX provider. | Fixture fails as predicted (RO write beside RW does not fault), recorded as the red baseline. |
| 1 | Alias spike in plain C, no Wine: anonymous private, file-backed copy-on-write (PE image style) and shared-section memory; alias created, used, then torn down while another thread is accessing. | Writes through the alias are visible in the original for all three kinds, copy-on-write never writes back to the file, and access after teardown faults predictably. If file-backed COW cannot be aliased, Wine copies image pages into anonymous memory for mixed host pages only. |
| 2 | Wine: strictness levels, mixed-page detection, intersection policy, per-4 KB guard and write-watch, fault classification, alias lifecycle, ARM64 load/store emulator, `EFAULT` retries, counters. | Native ARM64 and ARM64EC fixtures pass: denied access raises the exact exception, permitted access succeeds, guard pages fire once per 4 KB page. |
| 3 | FEX (ARM64EC and WOW64): claim the private exception, single-instruction checked execution, sticky RIPs and block recompilation, MTRACK at 4 KB. Kept as a local patch; never submitted upstream. | `native_memory_proof` passes on Wine/FEX at levels 1 and 2, including the cross-page SIMD store reporting the second page and leaving all 16 bytes unchanged. |
| 4 | Wider fixtures: 32-bit x86 variant (Steam's client is 32-bit), stack growth and `__chkstk`, `GetWriteWatch`, `ReadFile` into a permitted sibling page, threads hammering a page while another thread toggles its neighbour and frees the region, data writes next to translated code. | All pass under bounded supervision with cleanup; no hangs, no leaked aliases. |
| 5 | Regression and cost. Rerun the existing thread/TLS/LastError fixture and the nine DXMT pixel checks. With approval, Steam startup and CS2 startup at levels 0 and 1. | No regressions; fault counters and startup/frame timings at level 1 are within an agreed margin of level 0. |
| 6 | Rebuild and seal a new provider with these patches plus the x18 restore candidate; then app integration. | Provider verifies; `experimental` is only cleared after the S10 Steam and game gates. |

Stages 1 and 2 can start immediately and need no Steam, game or Apple
account. Stage 3 depends on stage 2's exception contract.

## Separate tracks this does not fix

- **Steam's browser** still fails: DXMT rejects cross-process swapchains, and
  software mode renders black. That is the user-visible blocker for signing in
  and can proceed in parallel
  (see the [cross-process candidate](patches/dxmt-cross-process-top-level-candidate.json)).
- The dispatcher suspension race and the unapplied x18 restore candidate.
- Performance of FEX translation in general, anti-cheat and online play.

## Risks

- **Aliasing file-backed copy-on-write memory** may not behave as needed on
  macOS. Stage 1 decides; the fallback is copying.
- **Fault storms** on hot mixed pages. Sticky recompilation and the per-page
  fallback bound the cost; stage 5 measures it.
- **Native code using load/store-exclusive** on a mixed page. Building with LSE
  avoids it for our own code; system libraries rarely touch guest memory that way.
- **Incomplete `EFAULT` coverage** in Wine's Unix side. Level 1 limits exposure,
  and the counters show any `EFAULT` that was not retried.
- **Concurrency**: protection changes racing with in-flight checked accesses.
  Windows gives no ordering guarantee here either; the requirement is only that
  an alias is never used after its memory is freed, which stage 4 tests.
- **macOS 28** is still untested, but this design uses only public, long-standing
  interfaces (`mprotect`, `mach_vm_remap`, signals) and needs no entitlement.

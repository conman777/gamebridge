# Native 4 KiB process mode: source evidence

Source audit dated 12 October 2026. This supports the separate
[experimental Wine candidate](wine-native-4k-process-candidate.json). It does
not establish runtime behavior, Apple production eligibility or macOS 28 support.
The original/frozen sources, FEX and packaged provider were not changed.

## Pinned local inputs

Source root: `GameBridge/.build-artifacts/native-provider-clean-build/sources`.
These are retained patched source snapshots, not pristine upstream release files.
Line references below refer to these exact base files before this candidate.

| Source relative to that root | SHA256 |
| --- | --- |
| `wine-11.18/loader/main.c` | `3be385bc38d70227f30a6b3a73a22864587470e39f2db2903e34dd84e2d5d161` |
| `wine-11.18/dlls/ntdll/unix/loader.c` | `6929386f676671166ee61aaf4cb7bfc416a2fce61fe4bdeae57196c8a3a0b3bb` |
| `wine-11.18/dlls/ntdll/unix/virtual.c` | `49db3e3e13c7c0aaed653fb51b8f98bdd9e2edc7339a8559aec5f0102169a216` |
| `wine-11.18/dlls/ntdll/unix/unix_private.h` | `8791730d07290f54cb158b9c0fb627ef08cdfbbc3d8cf052d55fd4ad430f3097` |
| `wine-11.18/dlls/ntdll/unix/process.c` | `d2b284cc0222b8dfc0985fdf88b7f2d33096ae0dee4386dc26463e818c4593ff` |
| `FEX/FEXCore/Source/Interface/Core/JIT/MemoryOps.cpp` | `e39a4fa1b71fed1208702ba3a8579236332d7b2aefd352dbd512b80f5e9212d5` |
| `FEX/FEXCore/Source/Interface/Config/Config.json.in` | `3149641dd74169918d04e44e93b471a95eed9df739a3cda9e96b4e4c069dc022` |
| `FEX/FEXCore/Source/Interface/Core/Core.cpp` | `ad7f95e06f2c0f6b934aa114be88e304af8ada035a9175e37fbe741927ea7728` |
| `FEX/Source/Windows/Common/InvalidationTracker.cpp` | `a1ed5939fbaa007153ed71a3e26f8c5a6523b9ea891c4d95ed64e763069f2dbe` |

The retained FEX generated `ConfigValues.inl`, line 81, has SHA256
`0063291cffa6b3f4914722c945a9baea7e2e759e045b56dc720fad929549b02e`.
Its path is `build/fex-arm64ec/include/FEXCore/Config/ConfigValues.inl` under the
same clean-build root.

## Why actual process pages matter

Wine guest pages are 4096 bytes (`unix_private.h:185`). `virtual.c:3995` obtains
host granularity from `sysconf(_SC_PAGESIZE)`. At `virtual.c:1133`, it ORs the
permissions of every guest page within one host page; `1392–1404` converts that
union to Unix protection, and `2027–2048` applies host-aligned protection.
`NtProtectVirtualMemory` still records 4 KiB changes at `6052–6064`.

FEX ordinary stores at `MemoryOps.cpp:1639–1652` emit direct ARM64 stores without
a Wine guest-permission lookup. Consequently, on a 16 KiB map, a writable sibling
can keep a read-only/NOACCESS 4 KiB guest page physically accessible. This is source
dataflow evidence; no protected-access fixture was executed. The repository
`integration.c:430–477` is an existing runtime acceptance check for this exact
arrangement.

Guard handling at `virtual.c:5084` clears guard bits across an entire host page.
When MTRACK is selected, code-write traps can also be defeated by writable
siblings: `InvalidationTracker.cpp:366` removes write permission for tracking.
MTRACK is the retained declared/generated default (`Config.json.in:549` and
generated `ConfigValues.inl:81`); runtime configuration can override it. FULL
instruction CRC checks (`Core.cpp:644–675`) do not enforce guest data permissions.

A verified 4 KiB process map makes this particular permission union cover one
guest page. Changing a constant or image section alignment cannot establish that
map. Actual hardware faults, guard behavior, SMC and shared graphics mappings
remain later acceptance requirements.

## Wine entry and child paths

| Base source location | Integration significance |
| --- | --- |
| `loader/main.c:213–223` | Initial native loader enters here and loads ntdll at line 219. The candidate checks/request pages before that load. |
| `process.c:418–444` | PE creation double-forks, preserves session/stdin/socket setup, then calls `exec_wineloader`. This code is unchanged. |
| `ntdll/unix/loader.c:509–531` | Sets SIGPIPE default and existing server-socket/reservation environment before loader replacement. Unchanged. |
| `ntdll/unix/loader.c:466–500` | Shared PE loader replacement currently falls through to ordinary `execv`; the candidate's portable branch uses checked SETEXEC plus the public 4 KiB attribute and terminates on any returned result. |
| `ntdll/unix/virtual.c:3983–3995` | Secondary guard checks the actual task map and libc before TEB/memory initialization. |
| `ntdll/unix/loader.c:248–255` | Unix wineserver uses default spawn attributes. Its page mode is outside this candidate. |

The retained Wine configuration leaves `HAVE_WINE_PRELOADER` undefined
(`build/wine-arm64/include/config.h:674`). Future preloader builds, foreign loader
architectures, wineserver and arbitrary Unix helpers are separate gates. This
candidate covers native Wine client entry and its PE loader replacements, not all
native child executables.

The candidate retains the original argv values, PE arguments and live environment;
canonical validated native paths select executables. It adds only the finite
`WINE_GAMEBRIDGE_4K_REEXEC` retry marker. Marker presence never proves capability:
every entry must obtain a successful, sufficiently sized TASK_VM_INFO reply and
matching libc page size. A second 16 KiB entry, mismatch, missing API or returned
spawn result is terminal. No private spawn flag or entitlement is added.

Independent contract review checked
[Apple's nullable-PID wrapper and argument forwarding](https://github.com/apple-oss-distributions/xnu/blob/ac9718fb1af618d5ce8678d0dc6e8a58f252216f/libsyscall/wrappers/spawn/posix_spawn.c#L2865-L2990)
and [SETEXEC replacement](https://github.com/apple-oss-distributions/xnu/blob/ac9718fb1af618d5ce8678d0dc6e8a58f252216f/bsd/kern/kern_exec.c#L4500-L4520).
The SDK's `posix_spawn(2)` and `posix_spawnattr_setflags(3)` manuals describe
preserved non-CLOEXEC descriptors with no actions and normal exec signal-reset
semantics. The candidate adds neither signal overrides nor CLOEXEC_DEFAULT;
existing session/stdin/SIGPIPE setup is unchanged. This supports the intended
source contract; child-process runtime behavior remains untested.

## Immutable Apple source evidence

XNU tag `xnu-12377.121.6`, commit
[`ac9718fb1af618d5ce8678d0dc6e8a58f252216f`](https://github.com/apple-oss-distributions/xnu/commit/ac9718fb1af618d5ce8678d0dc6e8a58f252216f).
Use this identity rather than the older cached `main` branch.

| Primary source | Verified source behavior |
| --- | --- |
| [Public setter](https://github.com/apple-oss-distributions/xnu/blob/ac9718fb1af618d5ce8678d0dc6e8a58f252216f/libsyscall/wrappers/spawn/posix_spawn.c#L2516-L2528) | Validates initialized attributes and sets the dedicated `psa_4k` boolean. Setter success does not establish target eligibility. |
| [Map selection](https://github.com/apple-oss-distributions/xnu/blob/ac9718fb1af618d5ce8678d0dc6e8a58f252216f/bsd/kern/mach_loader.c#L699-L760) | ARM64 starts with 16 KiB image maps; the explicit attribute selects a 4 KiB map. |
| [Hardware pmap selection](https://github.com/apple-oss-distributions/xnu/blob/ac9718fb1af618d5ce8678d0dc6e8a58f252216f/osfmk/arm/pmap/pmap.c#L2849-L2853) | Forced mode selects actual 4 KiB translation-table attributes, rather than merely changing a reported size. |
| [Fork map creation](https://github.com/apple-oss-distributions/xnu/blob/ac9718fb1af618d5ce8678d0dc6e8a58f252216f/osfmk/vm/vm_map.c#L11950-L11974) | Fork preserves the original map page shift and forced pmap. |
| [Ordinary exec preparation](https://github.com/apple-oss-distributions/xnu/blob/ac9718fb1af618d5ce8678d0dc6e8a58f252216f/bsd/kern/kern_exec.c#L5648-L5690) | Fresh image parameters have no inherited spawn attribute. Each image replacement needs an explicit request. |
| [TASK_VM_INFO](https://github.com/apple-oss-distributions/xnu/blob/ac9718fb1af618d5ce8678d0dc6e8a58f252216f/osfmk/kern/task.c#L5546-L5556) | Returns the queried task map's page size. |
| [HW_PAGESIZE](https://github.com/apple-oss-distributions/xnu/blob/ac9718fb1af618d5ce8678d0dc6e8a58f252216f/bsd/kern/kern_mib.c#L462-L467) | Numeric page-size sysctl queries the current task map. |
| [Target eligibility gate](https://github.com/apple-oss-distributions/xnu/blob/ac9718fb1af618d5ce8678d0dc6e8a58f252216f/bsd/kern/mach_loader.c#L916-L945) | Tests private 4 KiB entitlement or compatibility helper; fatal policy rejects an ineligible target. Nonfatal policy is not a shipping strategy. |
| [Published helper](https://github.com/apple-oss-distributions/xnu/blob/ac9718fb1af618d5ce8678d0dc6e8a58f252216f/osfmk/arm64/x86_64_compat.c#L42-L46) | Unsupported stub returns false. Telemetry names do not disclose sufficient production grants. |

Apple Libc commit `4e34d0559e3a1b081afeb8604d9e204a1f31321d`
(`Libc-1752.120.2`) provides the
[sysconf](https://github.com/apple-oss-distributions/Libc/blob/4e34d0559e3a1b081afeb8604d9e204a1f31321d/gen/FreeBSD/sysconf.c)
and [getpagesize](https://github.com/apple-oss-distributions/Libc/blob/4e34d0559e3a1b081afeb8604d9e204a1f31321d/gen/FreeBSD/getpagesize.c)
chain to that task-dependent sysctl. `host_page_size()` instead reports kernel
granularity; the candidate does not use it as process evidence.

The installed macOS 27 SDK declares the public setter at `usr/include/spawn.h:165`
with macOS 26.0 availability. This annotation is not proof of support on every
26.x release or of Apple eligibility on macOS 28. The kernel reads the target
executable's signing policy. The source audit does not establish an accepted
production entitlement/provisioning route, and none was added or inspected from
accounts. The existing experimental provider and compilation results do not
establish a sufficient production grant.

## Verification boundary

The exact final candidate applied to fresh private copies with zero fuzz/offsets.
All three full Darwin ARM64 translation units compiled to isolated objects using
the recorded clean-build commands, macOS 27 SDK, `-O2` and original minimum OS
14.0 options. Directory macros were expanded from the pinned Makefile; includes
were read-only and outputs/caches stayed in owned scratch. This establishes source
compilation only, not a macOS 28 engine build or runtime result.

Exact commands, output, diagnostics, source/object hashes and unchanged protected
identities are in the ignored local receipt
`GameBridge/.build-artifacts/verification/native-4k-process-final-2lk88n6a/result.json`.
An initial unavailable diagnostic helper was corrected; its failed compilation
output remains in `native-4k-process-ekgvh8sv/result.json`. These local drivers,
objects and receipts are development evidence and are not shipped tooling.

The separately authored platform fixture's compile receipt is
`GameBridge/.build-artifacts/verification/native-platform-macos28/build-result.json`,
SHA256 `d8a73a93f1987ac9986cf5a6df0e11d79c084e21d11861b465ae79131ac04818`.
Its three variants compiled, without execution. The explicit PAGEZERO request
`0x170000000` produced actual `0x100000000` and a linker warning that the request
was too large. That requested layout remains unmet; this static result does not
identify a cause for any unexecuted spawn/API rejection.

No linking, full engine build, provider activation, process-page probe, hardware
fault fixture, Wine, Steam, game or GUI execution occurred for this candidate.
Independent review status and receipt identity are recorded in the candidate JSON.
Apple target eligibility, actual pages and protected accesses in parent/child
processes, server/graphics sharing, x18/TEB behavior and macOS 28 acceptance remain
explicit gates before shipping.

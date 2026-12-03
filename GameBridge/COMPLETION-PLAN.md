# GameBridge completion plan

Prepared 11 October 2026 from source inspection and the repository's development reports.

## Outcome and working boundary

Deliver a macOS application that can set up its own supported engine, manage multiple Windows Steam game profiles, launch genuine Steam games, report their actual state, recover from failures, and install/update without this developer machine's prepared folders.

The native ARM64 Wine/FEX/DXMT engine is part of the target. The existing Rosetta engine remains separately identified during the transition. Native CS2 playability, acceptable frame pacing, official online connectivity and macOS 28 support are acceptance requirements that cannot be established by writing application code alone.

The original 11 October assessment was a plan-first checkpoint and performed no builds or launches. Subsequent authorized implementation and offline checks are tracked in [implementation status](IMPLEMENTATION-STATUS.md). Final runtime/interface testing remains separate. If final testing exposes a defect, implementation and the affected checks must repeat before claiming completion.

Preserve the existing uncommitted work. Keep the user's current runtime, game files, graphics quality, resolution and established CS2 120 FPS profile intact. Use original Steam/game binaries, independent Wine and open-source engine components; no CrossOver, UTM, authentication bypass or anti-cheat bypass. Adding a profile does not establish ownership, installation or compatibility. Account sign-in remains in genuine Steam.

The initial product scope is Steam Windows games on Apple Silicon Macs. Other stores, all-Windows-game compatibility, a native rewrite of CS2 and cloud saves/account management are outside this version's completion boundary. Public release preparation is included; publication and credential-dependent release operations are separate actions.

## What exists and what the evidence establishes

### Feasibility gate — October 13, 2026

October 14 update: the user declined Apple posting and authorized a local native
alternative. The [new Windows x64 memory/SEH proof](EnginePrototype/pe64/README.md#fresh-native-windows-memory-proof--october-14-2026)
passes on freshly rebuilt native ARM64 WIE in an ordinary 16 KB process. Software
guest permissions avoid the Apple-mode prerequisite for that prototype. A
cross-page fault-address correction is verified through 72 actual JIT fault
returns, with zero interpreter attempts at the critical instructions. This does
not accept the full WIE engine or replace the app's frozen provider yet.
The final source also passes all 141 CPU library tests with strict verification;
fault metadata and SIMD conversion defects were corrected and rebound to fresh
Windows execution receipts. The next
local gate is concurrent memory/protection lifetime behavior and Windows/native
interface coverage; graphics and game acceptance remain later work.

The user authorized small controlled runtime tests before further native product
work, with Steam and games closed. The [platform proof](EnginePrototype/loader/README.md#apple-requirements-investigation--october-13-2026)
passes all seven ordinary ARM64 controls but cannot start any requested 4 KB
child on macOS 27.0.1. All return `EBADMACHO` before child code; the result persists
outside the development sandbox. The original three linker variants have identical
actual segment geometry, including 4 GiB PAGEZERO. Four additional no-chain builds
include two with actual 5.75 GiB PAGEZERO; all still reject 4 KB spawn. A separate
public API query confirms underlying kernel cross-architecture feature presence.

Wine/FEX Apple-mode feasibility remains blocked. Establish a supported Apple executable-layout
and provisioning configuration, rerun the platform proof, then proceed to authored
Windows CPU/context and graphics tests. Do not treat further package builds or app
features as progress past this gate. Hardware behavior, engine integration,
distribution eligibility and macOS 28 remain unverified. The existing app work is
preserved, and no Steam/game testing is authorized by this controlled-test phase.

Continue without the Xcode interface, as directed by the user. The existing
command-line compiler, SDK and bounded test supervisor are sufficient to build
and exercise the platform fixtures. Xcode GUI access is not an acceptance gate.
On October 14 the same previously authorized Personal Team provisioning request
was retried with SDK 27 using only the command line. It again failed to include
the candidate entitlement in a profile; the current toolchain did not resolve
that route. No device registration or fixture execution was requested.

### Native route — software page protection, selected 16 October 2026

Apple's 4 KB process mode is closed to native ARM64 code: on macOS 27.0.1 any
ARM64 image spawned with `posix_spawnattr_set_4k_page_size_np` fails with
`EBADMACHO`, including `/usr/bin/true`, while an x86_64 image succeeds under
Rosetta. The 4 KB process route (12–14 October) is retired; its candidate patch
and platform fixtures are kept as reference only. Further linker, PAGEZERO or
provisioning attempts are not planned.

The underlying blocker remains: Wine applies the union of four 4 KB guest
protections to each 16 KB host page, and FEX accesses guest memory directly.
The user selected software-enforced 4 KB guest protection on ordinary 16 KB
pages, building on the October 14 pe64 proof. Mixed host pages take the
intersection of guest permissions; Wine resolves the resulting faults from its
exact 4 KB table, FEX re-runs permitted x86 accesses through a checked path and
marks them sticky, and native ARM64 accesses are emulated through an alias
mapping. Full design, stages and risks:
[software page protection plan](EnginePrototype/wine-fex/SOFTWARE-PAGE-PROTECTION.md).

| Priority | Concrete work | Required evidence |
| --- | --- | --- |
| 1 | Baseline: run the existing `native_memory_proof` guest on the current Wine/FEX provider | Recorded failure where a read-only page beside a writable one does not fault |
| 2 | Alias-mapping spike for anonymous, file-backed copy-on-write and shared memory | Plain C fixture results, including teardown during concurrent access |
| 3 | Wine: strictness levels, mixed-page policy, per-4 KB guard/write-watch, fault classification, ARM64 load/store emulation, `EFAULT` retries, counters | Native ARM64/ARM64EC fixtures pass for denied and permitted accesses |
| 4 | FEX (ARM64EC and WOW64): checked single-instruction re-execution, sticky recompilation, 4 KB-aware SMC tracking | `native_memory_proof` passes on Wine/FEX at strictness levels 1 and 2 |
| 5 | Wider fixtures, regression and cost | 32-bit, stack, write-watch, I/O, concurrency and SMC fixtures; existing CPU and DXMT checks; with approval, Steam/CS2 startup timing at levels 0 and 1 |
| 6 | Rebuild a separately identified provider (with the x18 candidate) and app integration | Sealed package; `experimental` cleared only after S10 Steam and game gates |

The Steam browser's cross-process swapchain (S3) is independent of this work
and can proceed in parallel. macOS 28 remains unverified, but this route uses
only public interfaces and needs no Apple entitlement or account. Steam and
games stay closed unless the user approves a specific run.

### Original assessment — 11 October 2026

| Area | Inspected current implementation | Remaining gap |
| --- | --- | --- |
| Application | SwiftUI Library, Engine and Activity screens; manual profiles; search/filter; local persistence | General installation discovery, profile editing, durable operation states, accessibility validation |
| Current app runtime | Wine Staging 11.17 download with SHA-256; prefix setup; genuine Steam launch commands | The standalone setup does not provision the prepared DXMT/Metal stack; repair/update/rollback is incomplete |
| Native engine | Separate Wine/FEX/DXMT build and diagnostic tooling | Development paths and scripts are not a packaged app engine provider |
| Steam browser | Native report records sign-in startup and a blank software browser; local DXMT rejects cross-process window swapchains | Normal native Steam browser rendering and authentication remain unresolved |
| Verification | Core Swift and offline Python tests exist; reports record earlier CPU and graphics fixture successes | Those historical results were not rerun; native CS2 gameplay and the release environment remain unverified |
| Delivery | Local app/ZIP build and ad-hoc signing | Clean-machine provisioning, release identity, notices/source inventory, signing/notarization and update distribution |

Primary local evidence: [app overview](README.md), [runtime service](Sources/GameBridgeCore/Runtime.swift), [application model](Sources/GameBridge/App.swift), [library model](Sources/GameBridgeCore/GameLibrary.swift), [native engine report](EnginePrototype/wine-fex/README.md), [native launcher](EnginePrototype/wine-fex/run-native-cs2.py) and [build script](build.sh).

Apple currently states that general Rosetta availability ends after macOS 27, with a limited older-game exception from macOS 28. There is no evidence that GameBridge's runtime qualifies for that exception, so it cannot serve as the compatibility strategy. See [Apple's current guidance](https://support.apple.com/en-us/102527) and [the local compatibility requirement](MACOS-COMPATIBILITY.md).

## Execution order and section ledger

`INSPECTED` means source or documentation was examined. It does not mean the section is implemented completely or behaviorally verified. The implementation work below is planned; final execution evidence is still absent.

| ID | Section | Dependencies | Current status | Completion evidence collected at the end |
| --- | --- | --- | --- | --- |
| S1 | Baseline and requirements | None | INSPECTED | Preserved work, current component inventory and measurable acceptance contract |
| S2 | Shared engine and safe preflight | S1 | INSPECTED | Relocatable provider plans; read-only inspection never starts or changes a runtime |
| S3 | Native runtime and Steam browser | S2 | INSPECTED | Exact-component CPU/graphics fixtures and normal visible Steam browser success |
| S4 | Setup, installation and recovery | S2; native package from S3 | INSPECTED | Clean setup, fault recovery, repair, update and rollback on a fresh environment |
| S5 | Multi-game library and profiles | S1, S2 | INSPECTED | Correct per-game actions, migration/recovery and persistent edits |
| S6 | Sessions and process ownership | S2; integration with S3–S5 | INSPECTED | Correct handoff/running/failure states and bounded cleanup of owned sessions |
| S7 | Diagnostics and performance evidence | S2, S6 | INSPECTED | Useful bounded/redacted reports, scoped network advice and controlled comparisons |
| S8 | Finished native UI | S4–S7 | INSPECTED | Complete normal/error states, keyboard/VoiceOver and actual interface validation |
| S9 | Release package and maintenance | S3–S8 | INSPECTED | Reproducible clean artifact, component/source inventory and release-install checks |
| S10 | Final testing and acceptance | S1–S9 candidate implementation | PLANNED | Recorded results from offline checks through real supported-machine gameplay |

S5 and parts of S6/S7 can progress independently of the native browser fix. S3 remains the largest release risk. Packaging and UI completion do not establish that the native engine works.

### S1 — Preserve the baseline and make requirements explicit

- Inventory the existing tracked/untracked changes and separate implemented work from experimental candidates without discarding either.
- Record pinned Wine/FEX/DXMT/LLVM/toolchain sources, patches, package architectures and the currently configured runtime. Reconcile the newer native engine report with older investigation documents.
- Define the target supported Mac/OS matrix and per-game compatibility states. Set explicit final criteria for launch, input, audio, graphics, offline play, online play, recovery and performance.
- Record the actual quality/resolution and CS2 120 FPS cap to preserve during final comparison. Choose a reproducible gameplay scenario and acceptable frame-time/network thresholds before measuring; do not invent a performance improvement target from existing reports.

Exit criterion: a traceable candidate baseline and acceptance contract, with unresolved hardware and compatibility requirements identified.

### S2 — Introduce the shared engine provider and read-only preflight

- Separate engine identity, CPU translation, renderer, environment construction, prefixes and process lifecycle from game/store profiles.
- Describe complete providers with version/component hashes, architecture, OS requirements, dependencies, installation layout and capabilities. Support explicit provider selection and prevent mixing incompatible Wine/FEX/DXMT components or reusing an active prefix under a different engine.
- Replace hardcoded lab/build-tree paths with installed, relocatable package paths. Keep development overrides explicit.
- Add a validated dry-run/preflight plan to native diagnostics and the app service. It must return before Wine boot, FEX installation, launch, prefix mutation or cleanup. Show the selected provider, prefix, drive mappings and literal argument arrays without claiming gameplay readiness.
- Make app startup read installed metadata rather than execute Wine automatically. The current model starts a version check during initialization; CLI `status` also creates directories and executes Wine. Keep active verification a separately labeled operation.

Exit criterion: one engine interface shared by app/diagnostics, and a genuinely passive inspection mode with synthetic process/mutation guards ready for S10.

### S3 — Complete the native engine integration and address Steam rendering

- Audit ordinary-process ARM64 Wine/FEX boundaries: x18/TEB, ARM64EC dispatch, thread contexts, exceptions/unwind, memory protection, clocks, synchronization and sockets. Preserve source patches and prepare meaningful regressions for unsupported/fragile paths.
- Complete coherent ARM64EC DXMT and native Metal packaging, including dependent libraries, portable load paths and exact build receipts. Reject stale or mixed products after failed builds.
- Isolate the native browser issue with a minimal two-process window/swapchain fixture. The inspected local DXMT implementation returns `E_FAIL` for a window owned by another process; compare the pinned implementation and relevant upstream Wine/DXMT work, then implement the required ownership/rendering bridge.
- Investigate the software-browser blank output separately. A window handle or black `PrintWindow` capture is not evidence of the pixels displayed by Metal.
- Do not promote the diagnostic single-process browser mode or skipped Steam verification into the release defaults. The native single-process trial has not established usability.
- Prepare one combined acceptance runner binding Wine, FEX, DXMT, fixtures and child processes to exact component identities. Include CPU/memory, full graphics/readback, resize/fullscreen, cross-process rendering, input, audio and cleanup. The current portable integration path forces CPU-only and does not establish combined acceptance.

Exit criterion: full fixture success followed by a normally isolated, visibly usable genuine Steam client and native game acceptance in S10. A browser source patch remains a candidate until then. Upstream changes are not assumed to solve the pinned build; [DXMT's current roadmap](https://github.com/3Shain/dxmt/issues/151) still lists cross-process rendering with Wine changes required.

### S4 — Finish first-run setup, provisioning and recovery

- Build a staged setup flow for requirements, runtime download, integrity validation, graphics provisioning, prefix creation, official Steam installation and user sign-in.
- Add useful progress, safe cancellation/retry, interrupted-download recovery, disk-space checks and protection against concurrent setup/update operations.
- Validate component manifests and archive layout before promotion. Treat damaged existing destinations as repairable states. Preserve a previous working provider and restore it if promotion or final validation fails.
- Implement versioned readiness markers and engine-scoped prefixes rather than a permanently trusted presence flag. Separate installed, integrity-checked and runtime-tested states.
- Define the official Steam installer authenticity/update policy beyond the current HTTPS and `MZ` header check. Preserve Steam's own game download/update behavior.
- Provide provider updates, explicit repair and rollback. Store runtime/game data outside the application bundle; remove profiles without removing installed games. Offer targeted cleanup of owned cache/log/download files.

Exit criterion: a fresh user can install, interrupt, retry, repair, update and roll back without prepared development folders or losing their existing library/game data.

### S5 — Finish the multi-game library and profiles

- Discover installations from the minimum necessary user-selected installation metadata/files. Support multiple libraries, moved folders and temporarily offline volumes without reading account/entitlement files.
- Distinguish unknown, missing, installing/updating, installed and unavailable. The current installation lookup and reveal action are CS2-specific; generic profiles cannot currently confirm installation.
- Drive Play/Install/Manage/Reveal actions from those states. Make source and freshness explicit; adding a numeric Steam ID never means compatibility is established.
- Add profile editing, validated literal launch arguments, provider preference and per-game compatibility evidence. Move CS2's cap into its profile while retaining the existing behavior.
- Version the saved library format with backward migration, backup and explicit corrupt-file recovery. Retain atomic writes and duplicate/invalid-ID protection. Preserve selection and relevant preferences across reopening.
- Keep artwork provenance explicit and fallback layouts useful without bundling Valve game assets.

Exit criterion: multiple profiles behave consistently and survive edits, relocation, corruption recovery and reopening; compatibility claims remain tied to actual evidence.

### S6 — Make sessions truthful and reliably owned

- Model checking/downloading/setting-up/launching/running/stopping/failed states, including Steam's forwarded launch requests and child-process lifetime. A successful launcher exit does not prove the game is running.
- Prevent duplicate launch requests and conflicting setup, verification or provider-switch operations. Add appropriate cancel/retry actions and preserve earlier failure details.
- Track only owned runtime/prefix sessions. Do not terminate unrelated Steam/game processes or switch an active game's engine.
- Implement bounded stop/wait and interruption recovery with durable receipts. Review cleanup paths outside `finally` and normalize absent-server outcomes correctly: the native launcher currently treats final `wineserver -k` status 1 as failure even though that can mean no server is running.
- Define app-close/reopen and multi-window behavior without losing session ownership or multiplying polling tasks.

Exit criterion: launch handoff, child exit, cancellation, timeouts, crash, app reopen and shutdown produce correct observable state and preserve unrelated sessions.

### S7 — Finish useful diagnostics and performance work

- Replace transient strings with bounded structured operation/session events: stage, game/provider, timestamp, outcome and recovery action. Retain actionable earlier errors.
- Add an explicit diagnostic export of approved app/runtime data with privacy filtering and component versions. Avoid automatic account/log scans.
- Keep network checks advisory, scoped to the tested endpoint and recent measurement. Validate replies, bound platform subprocess queries as well as DNS/probing, and make cancellation/retry predictable.
- Keep renderer/timing instrumentation opt-in and bounded. Prepare controlled baseline/candidate comparisons with unchanged quality/resolution/cap; measure frame-time percentiles, hitches and networking during the actually affected interval.
- Investigate render/network causes from evidence. Neither the historical experiments nor a synthetic network probe establishes that Rosetta, Wi-Fi or a particular compiler is the remaining jitter cause.

Exit criterion: reports help explain and reproduce failures without overclaiming connectivity/performance or collecting unrelated private data. Any performance change must survive final controlled comparison.

### S8 — Complete the native interface

- Retain the existing visual direction while finishing first-run guidance, setup progress, provider selection, profile editing, actionable recovery and session controls.
- Make Library/Engine/Activity read the same structured state and capability data. Keep installed, launch-tested and gameplay-validated labels distinct.
- Complete empty/loading/offline/corrupt/update/failure states and long-title/error layouts. Label network advice with its scope and recency.
- Add explicit selected/focus semantics, keyboard flows and accessible progress/error announcements. Prepare checks for VoiceOver, contrast, reduced motion, minimum window sizes and longer text.
- Add a temporary-data/fake-service UI mode for final native interface validation without launching Wine or games.

Exit criterion: the actual interface passes the normal and failure flows in S10, including keyboard and accessibility checks; source reading alone is insufficient.

### S9 — Prepare a distributable, maintainable application

- Separate development/release builds. Release artifacts must omit `Development.plist`, machine paths, prepared prefixes, account data and game assets. Remove the fixed Xcode-path assumption.
- Set stable application identity/version/icon; package the diagnostic CLI deliberately. Produce reproducible archives and exact component/source manifests.
- Inventory the licenses/notices and corresponding-source/build-patch obligations for every shipped component; include the required material in the actual package. Decide the application's own license. Respect upstream contribution policies when preparing changes for others.
- Prepare a release-signing/notarization/stapling pipeline and appropriate native/JIT entitlement handling. Developer ID credentials, any restricted capability and acceptance by Apple are external dependencies; an ad-hoc signature does not settle them. See [Apple's notarization requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).
- Prepare authenticated app/runtime update metadata, rollback and a documented recovery route. Draft installation instructions, compatibility matrix, known limitations and support/diagnostic guidance. Keep chronological experiment history separate from authoritative current status.
- Add focused automation for the eventual offline verification and artifact checks, without a CI trigger that starts a game automatically.

Exit criterion: a clean, relocatable candidate with complete provenance and recovery. Public distribution follows final acceptance and release authorization; it is not implied by building a ZIP.

### S10 — Test at the end, then fix until the required gates pass

Do not execute these checks during the planning/implementation stages under the user's current testing-at-the-end constraint. Writing regression fixtures and reviewing code can happen earlier.

1. **Offline and artifact gate.** Run the existing Swift/Python suites and meaningful new installation/migration/process failure tests with synthetic data. Build the candidate and verify architecture, signatures, manifest identities and release contents. Fail if developer paths or private/game data are packaged.
2. **Isolated engine gate.** Run account-free CPU, exception/memory/thread, clock/socket, graphics/cross-process rendering, input/audio and bounded cleanup fixtures using the installed provider. Record failures separately rather than collapsing them into a single “engine works” flag.
3. **Application gate.** Use fresh temporary app data and the fake service to exercise all Library/Engine/Activity states, persistence/recovery, keyboard/VoiceOver and layout. Then check real provider setup, repair, update/rollback and clean-machine installation; verify exact components actually used.
4. **Genuine Steam/game gate.** Only when the user explicitly permits starting the game for this final phase, let them authenticate in official Steam and launch through GameBridge. Validate visible menu/gameplay, resolution/quality, mouse/keyboard/controller where applicable, audio, window/fullscreen changes and normal exit/recovery. Do not automate login credentials or inspect unrelated account state.
5. **Gameplay/performance/online gate.** Evaluate the agreed scenarios and thresholds, actual frame-time/hitch behavior and official online connectivity without bypasses. Repeat across selected additional games and the declared supported Mac/OS matrix. Test macOS 28 on that OS before advertising it. Report unsupported combinations honestly.
6. **Release gate.** With the required credentials and release authority, sign/notarize/staple, check quarantine/Gatekeeper and a fresh install/update of the exact artifact. Publish only after an explicit release instruction.

If a gate fails, retain the evidence, correct the relevant section and rerun that gate plus affected adjacent checks. Do not claim the app is complete while a required native/browser/gameplay gate remains unresolved.

## Coverage and outstanding uncertainty

Inspected: current Swift app/core/CLI and test source, build/configuration, diagnostic/build scripts, engine fixture/graphics source relevant to the browser issue, and project status/compatibility/storage reports. Independent read-only reviews covered UI/library, engine and delivery.

Not inspected or reverified in this task: current visible app behavior, runtime execution, full historical experiment receipts/logs, signed-in account state, actual game settings/data, clean-machine outcomes, supported-hardware performance, signing credentials/Apple capability eligibility and macOS 28 execution. No email access occurred. This plan does not require email access.

Older storage notes describe unrecovered cloud placeholders; their current state is unknown. Do not label them recovered or build a release around the development folder. Treat any required unavailable artifact as a scoped dependency to resolve, preserving unrelated data.

The application integration, library, lifecycle and delivery work has concrete implementation paths. Native Steam rendering, broader Windows compatibility, sustained native CS2 performance and actual macOS 28 behavior remain technical acceptance risks. They require investigation and final evidence, and cannot honestly be assigned a guaranteed completion date now.

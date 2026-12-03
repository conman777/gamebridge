# October implementation status

This tracks the implementation authorized after the [completion plan](COMPLETION-PLAN.md). The source changes preserve existing development work. Steam and games must remain closed throughout this task; runtime, renderer and gameplay acceptance are not implied by offline checks.

## Latest native feasibility decision — October 14, 2026

The user authorized finding a native route locally, with Steam and games closed
and no Apple posting. A freshly rebuilt WIE runtime now passes a new authored
Windows AMD64 memory/SEH proof in all three software-memory modes on this Mac.
It uses ordinary 16 KB native ARM64 processes and software 4 KB guest permissions.
The test exposed and verified a correction to cross-page fault-address metadata;
all 72 critical faults execute through Cranelift with zero interpreter attempts
at those instructions. Full-guest API/control code includes measured interpreter
fallback and is not claimed entirely JIT-compiled. See [the exact proof and limits](EnginePrototype/pe64/README.md#fresh-native-windows-memory-proof--october-14-2026).
The same final source also passes all 141 CPU library tests with strict IR
verification after a separate correction to 22 invalid SIMD bitcast flag sites.
The [sealed final proof](.build-artifacts/verification/native-engine-proof-20261014.json)
binds this source, the final binary and the three new Windows executions.
This is a separately scoped working native prototype; the app's frozen Wine/FEX
provider remains blocked, and full-app/game acceptance remains open.

The previously authorized Personal Team provisioning attempt was repeated using
the updated command-line SDK 27, without opening Xcode or running the fixture.
It again failed with build exit 65: the candidate unmanaged cross-architecture
entitlement could not be included in a profile. No embedded profile was produced;
the structured diagnostic does not distinguish local validation from a service
rejection. The [current provisioning check](EnginePrototype/loader/README.md#current-command-line-provisioning-check--october-14-2026)
rules out the older toolchain as the only obstacle. The native launch evidence
below is unchanged, and a supported configuration remains unresolved.

The newly authorized controlled platform tests are **blocked at 4 KB process
creation** on macOS 27.0.1 (26A434). Outside the development sandbox, all seven
authored ARM64 baseline builds pass with matching 16 KB task/libc pages. Every
4 KB request returns setter success followed by spawn error 88 (`EBADMACHO`)
before child execution. SIP is enabled, signatures verify and input hashes are
unchanged. Hardware protection, TSO/x18, Wine/FEX and graphics remain unverified;
they were not executed after the failed prerequisite. Steam and games stayed
closed. This is current-host evidence, not a macOS 28 result.

The public kernel feature query returns true. Four additional builds remove
chained fixups, and two actually obtain the requested 5.75 GiB PAGEZERO reservation;
all four still fail 4 KB process creation. This corrects the earlier general
linker-cap inference without changing the original receipts. The frozen Wine/FEX engine
cannot yet be treated as a proven full-app foundation. Its next gate is an
Apple-supported target layout and capability/provisioning configuration, followed
by the same minimal execution proof. Error 88 alone does not establish the cause.
Current public documentation does not establish the exact grant or free-team and
distribution eligibility. The user has excluded the Xcode interface from further
work. GUI access is not a prerequisite: command-line compilation and supervised
execution already work. See the [reviewed investigation and evidence](EnginePrototype/loader/README.md#apple-requirements-investigation--october-13-2026).
The October 12 compile-only and offline records below remain historical evidence.

## Implemented scope

| Stage | Candidate implementation | Evidence boundary |
| --- | --- | --- |
| S1 | Preserved baseline, component inventory, measurable completion and acceptance gates | Original dirty work retained; historical engine results remain historical |
| S2 | Shared provider manifest, component hashes, architecture/OS/Rosetta preflight, relocatable environment and passive plans; safe default startup | Passive inspection does not invoke Wine; experimental providers are gated |
| S3 | Complete isolated clean Wine/FEX/DXMT build/install/package with all three candidates; rebuilt ARM64/macOS14 host dependencies; compiled ABI/export/dispatch and portable-loader checks | Original engine/source folders are unchanged. Source audit confirms a 4 KiB/16 KiB memory-protection blocker. Supported Apple 4 KB process integration/provisioning and actual loader/renderer acceptance remain unmet; provider is experimental and launch-blocked |
| S4 | Staged pinned downloads, archive/path/hash validation, progress/cancellation, destination protection, concurrent-operation locks, interrupted promotion recovery, repair/rollback, versioned prefix receipts and translator binding; real full native archive file-install/repair/rollback integration | Files install without a prepared development folder. Live prefix/Steam setup, fresh-machine OS/runtime acceptance and trusted hosting remain pending |
| S5 | 24-game catalogue, generic Steam library discovery, installation states, editable literal arguments/provider/compatibility, versioned persistence, backups and recovery | All catalogue compatibility starts untested; no account/entitlement data is read |
| S6 | Persist-before-launch game and auxiliary reservations, duplicate/provider conflict guards, exact owned child handles, truthful handoff/exit/failure states, reopen recovery and bounded stop | A forwarded game is not adopted or killed; actual gameplay detection remains unconfirmed without an owned observation |
| S7 | Bounded structured app history, explicit filtered diagnostic export, bounded advisory UDP parsing/querying, opt-in performance tools | No automatic network probe, Steam/game log scan or performance claim |
| S8 | Library/Catalog/Engine/Activity/Preferences, profile editing, recovery actions, progress, keyboard shortcuts, focus/selection semantics, temporary synthetic demo mode | Actual interface/layout/accessibility checks are separate from source review |
| S9 | Clean arm64 app/CLI/icon packaging, exact companion manifests, native archive with 102 notice paths, 75,307-file preferred-source materials bound to final receipts/archive, authenticated metadata with system CryptoKit, and signing/notarization plans | No publication; exact compiler-runtime/source closure, owner license, release credentials, trusted hosting and final acceptance remain gates |
| S10 | Supervised offline automation with live status, bounded process-group cleanup, repeated-stop handling, concurrent-run lock and complete reruns on restart | Real engine/Steam/game/OS and public release gates remain separate |

## Catalogue

Twenty Windows-game discovery entries include CS2, PUBG, ELDEN RING, both GTA V editions, Monster Hunter World/Wilds, Hogwarts Legacy, The Witcher 3, Red Dead Redemption 2, HELLDIVERS 2, Satisfactory, Palworld, Risk of Rain 2, Skyrim, Fallout 4, BeamNG.drive, Deep Rock Galactic, Raft and Lethal Company. Four entries point out native Mac alternatives: Baldur's Gate 3, Cyberpunk 2077, Valheim and Stardew Valley.

Selection is based on current official Steam charts and store/publisher evidence, not a measured Mac-demand ranking. API, anti-cheat, launcher and DRM constraints are separate from popularity. A provisioned D3D11 renderer cannot satisfy a D3D12 requirement. Native Mac availability does not validate the Windows edition through GameBridge. See [the source catalogue](CATALOG-SOURCES.md).

## Selected native priority

On October 12 the user selected the native path for macOS 28. Wine's current
host-page permission union and FEX's direct stores cannot preserve isolated
4 KiB RO/NOACCESS protections beside writable guest pages on a 16 KiB host.
Actual Apple 4 KB process mode is the selected remedy; changing linker/PE
alignment or reporting a smaller guest page size is insufficient. Public kernel
source confirms a mode request and a platform gate, but does not establish a
sufficient production provisioning configuration. The earlier free-account
attempt obtained no required grant. No purchase or private entitlement is assumed.

The October 12 compile-only checkpoint below is historical; the October 13
runtime and expanded layout results above supersede its unexecuted status.

The authored platform fixture requires both per-task kernel and libc page
sizes of 4096, exact-address RO/NOACCESS hardware faults in one aligned 16 KiB
range with writable siblings, low-address mapping, TSO and x18 checks. It is
compiled in three ARM64 variants using SDK 27 and deployment floor 26.6. All
three retain a 4 GiB PAGEZERO reservation; the larger requested reservation is
capped by the linker, with the warning preserved. Eleven builder checks pass.
No built fixture or signing tool was invoked. Execution, Apple provisioning and
macOS 28 runtime acceptance remain unverified. The [completion plan](COMPLETION-PLAN.md)
records the selected order and the [loader documentation](EnginePrototype/loader/README.md)
keeps the historical provisioning failures separate.

## Safety and ownership

Normal app startup is passive. Execution requires an explicit `--allow-launches` app opt-in or `--execute` diagnostic flag, and `GAMEBRIDGE_SAFE_MODE=1` overrides both. Demo mode uses temporary synthetic data. Runtime file installation does not require opening Wine; prefix setup and Steam installation do, so those operations remain gated.

Saved receipts never authorize signalling a PID from an earlier app process. A successful Steam launcher exit produces an unresolved handoff, not a running-game badge. User-directed End tracking only ends tracking. Stop acts on an exact live launcher this app instance owns. Provider replacement and preference changes are blocked while requests are active or unresolved.

The standalone Wine package declares no graphics backend. Native packages remain experimental until accepted; neither file integrity nor a nine-pixel historical fixture establishes a usable Steam browser or a playable game. Existing quality, resolution and CS2's 120 FPS profile are preserved.

## Final verification record

Automated and direct artifact verification completed on October 12, 2026 with app, Steam, Wine and game launches disabled. The ledger below distinguishes code/file checks from live acceptance:

| Check | Observed result |
| --- | --- |
| Swift core suites, debug and optimized release | 115 checks in each configuration; no failures. The sandbox skips one loopback-binding check; that exact check passed separately with approved loopback access |
| Python release/native/platform/tool suites | 315 checks pass: 48 release/source-material, 199 native-tool, 11 platform-builder and 57 tool/CLI checks, with no skips or failures. Final logs and artifact hashes are recorded in [candidate-verification.json](.build-artifacts/verification/candidate-verification.json). System CryptoKit supports public RFC8032 signatures, runtime/app envelopes, wrong-key and tamper checks. Native tooling also covers content seals, build locks, resume gates and isolated host/provider recipes |
| Packaged release CLI | Six integration checks pass, covering all 24 catalogue entries, passive plans, integrity information versus launch blockers, damaged DLL/registry prefix blockers, FIFO/symlink rejection and forced-safe-mode rejection before mutation. The actual complete native provider also passes passive status/planning without creating a data directory |
| Clean release candidate | Native arm64 app and CLI built. Exact 13-file manifest and local ad-hoc signatures verify. `releaseReady` remains false |
| Native candidate source patches | Cross-process, image-identity and portable-layout candidates were applied with zero fuzz to exact pinned private source copies; original active source trees stayed unchanged |
| Complete isolated native build/package | Clean Wine build completed in 270.638s, FEX in 16.485s and DXMT in 20.711s. The provider inventories 1,232 components plus `provider.json`, 51 ARM64 Mach-O images, 757 Windows images and 102 notice paths. Every final native image declares macOS14.0. The archive is 351,097,507 bytes, SHA256 `450a94f7ada0cb25ab8e09c64fdeaaa7f36669050760a5cbea144eccf472a3ab` |
| Compiled ABI/export/loader audit | New remote exports/imports, both 135-slot tables and slots132–134 agree. Actual packaged portable loader replaces the development tools wrapper. All 178 load dependencies, including 57 non-system resolutions, pass confined static checks. Runtime dispatch, relocation and pixels remain unverified |
| Actual native file installer | Fresh 55.278s supervised check against the final Core passes initial install, cached no-op, corruption detection, repair preserving the intact backup inode, quarantine, metadata-only version promotion, atomic rollback and redo. All 1,232 components and the manifest verify across 13 checkpoints; four output-path guards pass; zero download sessions/requests and no prefixes. Current Core source hashes remain stable and are bound to the compiled checker. An additional OS sandbox was unavailable; the proven local transport guard and reviewed file-only APIs supplied the check's boundary |
| Signed native update | The actual gzip archive passes the final bounded checksummed decoder and exact tar inventory/mode/hash validation. Its existing public RFC8032 fixture envelope verifies through system CryptoKit and the final packaged CLI; tampering is rejected. Inputs remain unchanged; no owner keys/trust settings, download, runtime execution or publication is involved ([final receipt](.build-artifacts/verification/native-update-final-prefix/result.json)) |
| Preferred source/notice materials | 75,307 exact captured files include 75,164 preferred source files, pinned host archives, notices and receipt bindings. The final provider archive and all source/material hashes verify. Full CC0 text is already included through LLVM's BLAKE3 notice; an earlier conservative missing-text claim is superseded. Compiler-runtime source closure and owner licensing remain unresolved |
| Account-free graphics fixture | Compiled a valid AMD64 PE32+ executable with warnings treated as errors ([build receipt](.build-artifacts/verification/cross-process-fixture.wWEu3l/build-result.json)). The executable was never run; displayed pixels and lifecycle behavior remain unverified |
| Combined account-free fixture | Fresh sealed workspace builder compiled the authored combined fixture as ordinary AMD64 PE32+, with stable source/helper/compiler/header identities and strict PE checks. Nine builder tests pass. [Final receipt](.build-artifacts/verification/native-combined-fixture-final/build-result.json); no runtime launched |
| Packaged native acceptance controls | Twenty-three synthetic/system-worker checks and independent review pass. Full/CPU/historical-cross passive plans each verify all 1,232 files with no output prefix or runtime. Bounded logs, repeated-stop cleanup, exact combined provenance and failed final-prefix revalidation are covered. Historical weak cross receipts are passive-only. The known frozen-provider protection blocker prevents full API acceptance. [Receipt](.build-artifacts/packaged-acceptance-verification-final2/verification-result.json) |
| ARM64 platform fixture | All three compile/static-image checks pass with SDK 27 and floor 26.6. All actual PAGEZERO reservations are 4 GiB; the larger request is capped, not honored. Inputs and private snapshots are unchanged; hardware-protection, provisioning and macOS 28 checks remain unverified. [Receipt](.build-artifacts/verification/native-platform-macos28/build-result.json) |
| Portable x18 restoration candidate | Two exact-base signal-context loops changed only in an unapplied Wine patch. Baseline/candidate ARM64 object compilation and independent disassembly review pass; seven protected hashes remain unchanged. [Metadata](EnginePrototype/wine-fex/patches/wine-portable-x18-restore-candidate.json). Neither the memory model nor dispatcher suspension race is fixed |
| Native 4 KB process candidate | Exact private three-file Wine patch requests the public 4 KB mode at initial entry and PE child image replacement, validates task/libc pages, limits reexec and rejects fallback. Three full ARM64 objects compile; independent source/control-flow review passes; twelve protected identities remain unchanged. [Metadata](EnginePrototype/wine-fex/patches/wine-native-4k-process-candidate.json) and [primary-source audit](EnginePrototype/wine-fex/patches/wine-native-4k-process-audit.md). It is unapplied to the frozen provider; Unix-server/shared-graphics and actual provisioning/runtime gates remain |
| Automated supervision | Nine regression checks pass for stop/restart, initial/between-step reporting, lock contention, timeout, failure, nested workers that ignore TERM, and repeated TERM/INT cleanup. The updated ten-step offline pipeline finished `passed` in 149.750s |
| Headless app-model startup | Optimized standalone worker passes all five synthetic demo scenarios and four negative guards with owned temporary-data cleanup. It compiles only the model/Core and calls no App.main, views, windows or NSApplication; no runtime or real user data. [Receipt](.build-artifacts/verification/headless-app-startup/result.json) binds unchanged sources and binaries |
| App interface | Not verified. Inspection of GameBridge's own prior crash report locates SIGABRT in HIServices application registration via NSApplication initialization, before model startup; the registration failure's cause remains unresolved. The rebuilt interface has not been inspected. Computer-use access was not approved, and the user deferred visual checks. The successful headless model check does not resolve or verify GUI startup |

The release catalogue check initially exposed an optimized-build initialization failure that debug checks missed. Identifier validation now uses explicit ASCII bytes; the regression passes in the full release suite and packaged CLI. Packaging automation includes optimized tests and actual packaged CLI checks. Signing output containment and escaped diagnostic-secret regression checks also pass. Passive prefix readiness uses the same receipt, directory, translator hash and registry checks as launch validation. Checksum inputs are descriptor-validated bounded regular files, reject final symlinks/FIFOs/devices before reading, and fail if size or metadata changes while hashing. Automated cancellation gives owned groups bounded TERM cleanup, escalates to KILL, reaps the exact child, and completes cleanup even if interrupted again. It does not adopt a stored PID or target an unrelated process.

On October 12 the user authorized automated coding/build/test control and log monitoring without native Terminal computer-use access. The offline workflow needs no Terminal app permission and makes no changes to computer-use permissions or security settings. Visual checks remain deferred; Steam, Wine and games remain closed.

The candidate is [dist/candidate/GameBridge.app](dist/candidate/GameBridge.app), with its ZIP and companion manifest alongside it. Native files and their archive are under [.build-artifacts/native-provider-clean-build](.build-artifacts/native-provider-clean-build). Evidence includes the live/latest [auto-status.json](.build-artifacts/offline/auto-status.json), [final pipeline log](.build-artifacts/verification/auto-offline-native28-preparation.log), [clean native build](.build-artifacts/native-provider-clean-build/build-state.json), [package receipt](.build-artifacts/native-provider-clean-build/provider.package-result.json), [compiled static audit](.build-artifacts/verification/native-static-exports-clean/result.json), [current-Core file installer](.build-artifacts/native-installer-integration-current-core-20261012/integration-result.json), [installer supervision/provenance](.build-artifacts/native-installer-integration-current-core-build/supervised-result.json), [source materials](.build-artifacts/native-provider-source-materials/source-materials.json) and [separate loopback result](.build-artifacts/verification/loopback-deadline.log). Earlier receipts remain preserved. These ignored local artifacts are development evidence, not public release approval or a bit-reproducible build claim.

## Required remaining acceptance

- When the user resumes visual checks, inspect the rebuilt app in its isolated demo mode and verify startup, layout, profile actions, progress, recovery and keyboard/accessibility behavior in the real interface. These checks are currently deferred by the user.
- Resolve the native memory model with supported Apple 4 KB process mode, matching provisioned signing and exact loader/PE-child enforcement; then validate account-free full engine fixtures, displayed cross-process pixels, resize/fullscreen, input/audio and cleanup when runtime checks are explicitly resumed. The frozen 16 KiB candidate is not accepted.
- With new explicit permission, verify visible genuine Steam browser/sign-in and actual game/menu/gameplay, normal exit, settings, online connectivity and frame pacing. The current task forbids these launches.
- Validate fresh-machine provider setup/update/repair, the declared Mac/OS matrix and macOS 28 on that OS. General Rosetta availability is not a macOS 28 strategy.
- Complete runtime licenses/corresponding-source obligations, choose the application license, configure release credentials/trust keys/hosting, and obtain separate public release authority.

Until these pass, the work is a development candidate and stages with those exit criteria remain partially verified.

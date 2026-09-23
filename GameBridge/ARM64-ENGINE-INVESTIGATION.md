# Independent ARM64 engine investigation

September 12, 2026. Outcome: a credible candidate exists, but an independent working engine has not been built. Current CS2 launch settings and runtime were not changed. Follow-on implementation has produced an [ARM64 platform fixture](EnginePrototype/loader/README.md) and an [isolated FEX Darwin helper](EnginePrototype/fex-darwin/README.md). The helper's native tests pass; the provisioned 4 KB loader gate remains unmet.

## Candidate and evidence

Retain the native GameBridge UI. Build native ARM64 Wine with FEX's WoW64/ARM64EC instruction translation modules; build DXMT's Windows-facing components for ARM64EC and its macOS Metal bridge for arm64. Original Steam and CS2 remain Windows binaries. This would remove the architectural dependency on Rosetta, not turn CS2 into a native game port.

The [August 7 Wine developer announcement and September 8 replies](https://list.winehq.org/hyperkitty/list/wine-devel@list.winehq.org/thread/CKG5CEN2BE5VRXZ7O7NX4YUSBH3247WH/) describe ARM64 Wine plus FEX working in a CrossOver preview. They identify new macOS facilities for x18 ABI switching, 4 KB process pages, low address mappings and hardware TSO. Restricted entitlements and provisioning are required. The September reply still describes upstream patches/documentation as planned; a participant reported trouble obtaining the capability through a free account. This is third-party demonstration evidence, not verification of our build or account eligibility. No CrossOver application or runtime was used in this investigation.

[FEX's ARM64EC documentation](https://wiki.fex-emu.com/index.php/Development:ARM64EC) explains the CPU-only emulator modules and native Wine boundary. Unlike its Linux application runner, this design does not require translating an entire x86 Linux userspace. Public source still needs platform work.

[DXMT's ARM64EC cross file](https://github.com/3Shain/dxmt/blob/4ddb20e54672c0cb56115ce80d6db1beef94ae28/build-arm64ec.txt) is present, including in our pinned v0.80 source. Its Meson logic selects arm64 for the native compiler when the Windows target is aarch64. Build configuration is evidence of an intended architecture, not proof of a working CS2 renderer.

## Local and source checks

| Check | Result and limit |
|---|---|
| Native probe | Compiled and ran as arm64 on macOS 27.0 / 26A428. Unsandboxed `sysctl.proc_translated` returned 0. Ordinary process page size: 16 KB. |
| OS symbols | All four relevant spawn, TSO and x18 API symbols resolved. Restricted modes were not enabled; symbol presence does not prove entitlement access. |
| Linker layout | Xcode 26.6 accepted the layout-emulation flag, but capped the requested `0x170000000` PAGEZERO at 4 GB. Load commands confirmed the cap. This first compile-only probe needs refinement; no restricted executable was launched. |
| Our Wine 11.17 source | No matches for the four new integration call/flag names. This scoped search does not establish that all possible public branches lack support. |
| Public Wine MR 11638 | API reported `opened`, with no merge date. This separate native Windows ARM proposal does not establish Intel Steam/CS2 emulation. |
| Pinned FEX native helper | Unmodified source failed a macOS syntax check at `sys/prctl.h`. It uses Linux `prctl` for TSO and other services; its build also links `rt`. A Darwin implementation and semantic review are needed. |
| Game outcome | No FEX-powered Steam/CS2 session, online test, FPS or jitter comparison performed. macOS 28 remains untested. |

FEX source inspected at `4b652eb91b9535370794cf30248acbcffd733e3e`; native helper [source](https://github.com/FEX-Emu/FEX/blob/4b652eb91b9535370794cf30248acbcffd733e3e/Source/Windows/UnixLib/FEXUnixLib.cpp) and [build](https://github.com/FEX-Emu/FEX/blob/4b652eb91b9535370794cf30248acbcffd733e3e/Source/Windows/UnixLib/CMakeLists.txt). The top-level build rejects a Darwin native target; that does not rule out cross-building the Windows emulator DLLs.

Raw local evidence is in `../work/gamebridge-arm64-investigation/`: native probe source and JSON, pinned helper source with URL/hash manifest, compile diagnostics, repository metadata and Wine MR response. The sandboxed architecture query returned EPERM; the separately recorded unsandboxed run resolved it. No account files were inspected.

## Alternatives considered

[Box64's upstream Wine guide](https://github.com/ptitSeb/box64/blob/main/docs/WINE.md) documents its 32-bit WoW64 module but describes ARM64EC as future work. It is not the strongest primary candidate for this 64-bit game. [Hangover](https://github.com/AndreRH/hangover) already integrates FEX for x64, but targets ARM64 Linux; it supplies integration references rather than a ready macOS engine. Writing our own general x86 translator would expand the project substantially without evidence of an advantage over these existing cores.

## Next implementation gate

First produce a separately provisioned ARM64 loader that can use the required process layout with SIP enabled. Refine the linker invocation and establish an eligible development provisioning profile; do not treat adding an entitlement string or ad-hoc signing as sufficient. Public documentation and this investigation do not establish whether the user's developer account can obtain the capability.

Then pin and integrate the Wine platform patches and FEX Darwin helper. Run account-free x86 and x64 fixtures for loading, exceptions, threading, clocks, atomics and UDP. Rebuild the full DXMT/Metal dependency chain for the matching architectures and verify shader output and presentation. Only after those pass, use an isolated Steam/CS2 test and compare frame-time percentiles and network diagnostics with the present engine at identical graphics settings. Test macOS 28 separately before advertising support.

This work could improve translation overhead, but neither the source evidence nor the probes show that Rosetta caused the observed jitter or that FEX will be faster.

## Free-account test — September 14

The existing Xcode Personal Team successfully obtained an ordinary development profile for the prototype. Xcode rejected the unmanaged cross-architecture entitlement, and the decoded profile contains no cross-architecture grant. The signed restricted-mode comparison therefore remains blocked. This does not establish that paid membership resolves it. See the [loader result](EnginePrototype/loader/README.md) and `../work/gamebridge-arm64-investigation/loader/free-account-result.json`.

## Ordinary-process alternative — September 14

Subsequent research established a separate CPU/memory primitive that does not depend on the restricted Apple loader facilities. A locally adapted ARM64 Blink build executed three self-authored x86-64 ELF probes with `sysctl.proc_translated=0`, 16 KiB host pages, ad-hoc signing and SIP enabled. Its software-memory mode stopped a prohibited write to a 4 KiB guest page; linear mode incorrectly allowed that write. Guest exception-handler delivery, Windows PE/WinAPI, graphics, Steam and CS2 are not tested by this result.

This makes software-managed guest memory plus an ordinary ARM64 JIT a concrete research alternative to the provisioned direct-mapping path. WIE is an experimental PE64/macOS source reference, but lacks major CS2 requirements; combining it with Wine or a native DXMT bridge would require substantial ABI work. See the [alternative architecture report](../work/cs2-alternatives-research/REPORT.md) and [reproducible probe record](../work/cs2-alternatives-research/experiments/README.md). The existing game runtime and graphics settings were not changed.

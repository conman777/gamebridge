# Account-free PE64 runtime prototype

This isolated prototype evaluates WIE as a native ARM64 host for self-authored Windows x86-64 executables. It does not change the installed CS2 runtime, launch Steam, or claim CS2 compatibility.

Acceptance for the foundation iteration:

1. Build and identify the native ARM64 engine, with explicit local toolchain and source pins.
2. Compile a real PE64 fixture and execute Windows API calls through the engine.
3. Probe guest 4 KiB memory permissions, SSE2 calculations, threads/TLS/events and exception behavior; distinguish passes, failures and missing support.
4. Open and inspect a window created by a self-authored Windows executable, then verify input and close behavior.
5. Preserve commands, outputs and the resulting capability limits. Passing the foundation does not establish Steam, online play or game performance.

The subsequent graphics milestone is now implemented and verified: opt-in Windows D3D11 texture calls reach the Metal GPU and return validated pixels. Its full scope, controls and limits are recorded in [GRAPHICS.md](GRAPHICS.md).

Builds, immutable test snapshots and retained evidence are under `work/gamebridge-pe-lab/`. The GUI uses a separate temporary runtime, recorded in `work/gamebridge-pe-lab/gui-runtime-path.txt`; its launcher recreates that directory if macOS cleans it. The signed app is built outside the synced Documents tree, at the path in `gui-app-path.txt`, with a durable `GameBridge PE64 Test.zip` in the lab. Re-run packaging if macOS cleans the temporary app. Source pin: WIE `34c5f6b698bfa6e48bf8a6dae46b99a0f259a8f3`. The source and test bundle retain WIE's LGPL-3.0 license and notices.

## Verified result — 14 September 2026

This is a working experimental PE64 foundation with important compatibility gaps. It is not a replacement CS2 engine yet. No Apple developer account, provisioning profile, Wine, CrossOver or Rosetta was used to execute these fixtures. WIE is an existing open-source engine; our contribution here is the test harness, local launcher and the focused patches below.

| Capability | Result | Evidence / limit |
|---|---|---|
| Native host | Pass | `file` and `codesign` identify a thin ARM64 executable, ad-hoc signature, no TeamIdentifier. The native launcher reports 16,384-byte host pages. |
| Genuine Windows x64 input | Pass | Zig emits AMD64 PE64 executables with imported Windows APIs. This is emulation of guest instructions and APIs, not recompilation of the guest into a native macOS application. |
| Console / API failure behavior | Pass | `WriteFile` produces the expected text and exact byte count. `INVALID_HANDLE_VALUE` is rejected with `ERROR_INVALID_HANDLE`. |
| Guest 4 KB pages | Pass, scoped | Two adjacent guest pages retain distinct protection flags; the second remains writable. `VirtualQuery` and release state are checked. Forbidden writes are blocked in the separate exception test. |
| SSE2 sample | Pass, scoped | Actual packed arithmetic, scalar comparison and high-lane unpack instructions execute correctly on JIT and iced paths. This does not certify the full SSE/AVX instruction set or MXCSR exception semantics. |
| Threads / TLS / events | Pass, scoped | Worker creation, parameter transfer, completion, exit code, thread-local value isolation and auto-reset event behavior checked. |
| C structured exception recovery | Pass, scoped | The original protected-page fixture now recovers. Additional fixtures validate exception address/access data, aligned context and EFlags, 1,536 bytes of filter locals with a nested call, and ordered nested filters including a constant handler. All pass on both CPU paths. |
| Window / physical input / exit | Pass for the earlier foundation bundle | Computer use clicked the Windows control, pressed G, observed its updated text, then closed the window. The guest recorded `WM_DESTROY`, successful `WM_QUIT` and `ExitProcess(0)`. |
| Opening the bundle through Launch Services | Pass for the earlier foundation bundle | Normal macOS launch now succeeds with the engine as the actual bundle executable. Warm and fresh-runtime starts passed. This earlier bundle passed physical input and guest shutdown; the newer graphics executable is tested offscreen. |
| D3D11 offscreen texture prerequisite | **Pass, experimental subset** | Windows x64 COM calls create an Apple M5 Metal texture, clear to two colors, copy and verify every pixel on JIT and iced paths. Additional lifetime/failure/export controls pass. No shader draw or presentation support yet. |
| Steam / CS2 / online / performance | **Unverified** | None was exercised by this prototype. The existing CS2 installation and graphics settings were not changed. |

The final command-line matrix has **16 passing cases and no failures**, with eight fixtures run under both CPU paths. `results/latest-run.json` identifies the complete immutable run (`20260914T154259.566046Z`). Each record binds results to executable snapshots and hashes captured before execution. Modified source is retained as a patch; new source is retained separately because `git diff` omits untracked files. Normal-launch evidence and final bundle hashes are in `results/gui-normal-launch/`. Earlier failing runs remain available for comparison.

The final graphics/control matrix (`20260914T154247.764726Z`, linked by `results/latest-graphics-run.json`) passes **12/12 cases**. Both CPU paths pass the two-color GPU readback, COM/resource-lifetime validation, real-DLL export isolation with the experiment on and off, default-disabled behavior and explicit rejection of unsupported drawing. The last control intentionally expects a runtime error and verifies that execution never reaches its false-success marker. GPU error-scope regression tests additionally pass **2/2**, and the CPU package passes **115/115** tests.

The bridge uses WIE's existing native ARM64 instruction/API infrastructure and a new bounded D3D11 provider backed by wgpu 30's Metal backend. It requires `WIE_D3D11_EXPERIMENTAL=1`; normal runs keep it disabled. The device reports the requested `11_0` enum inside this controlled experiment, but the provider is **not a feature-level-complete DirectX 11 implementation**. Textures are limited to RGBA8, one mip/sample/array layer and 1024×1024. Shader execution, draw calls, DXGI swapchains, presentation, Steam and CS2 remain unsupported or untested.

The earlier missing-library result (`20260914T150756.244363Z`, 0/2) is retained. Initial GPU execution under the tool's restricted sandbox found no Metal adapter; the authorized local-GPU run selected **Apple M5 / Metal** and passed. No software-renderer fallback, Apple account, provisioning profile or security-setting change was used. Readback checks actual GPU render-pass clear/copy results; it does not establish GPU throughput or game FPS.

See `results/d3d11-metal/verification.json` for final evidence and source snapshots. API contracts follow [D3D11CreateDevice](https://learn.microsoft.com/en-us/windows/win32/api/d3d11/nf-d3d11-d3d11createdevice), [ClearRenderTargetView](https://learn.microsoft.com/en-us/windows/win32/api/d3d11/nf-d3d11-id3d11devicecontext-clearrendertargetview), and [Map](https://learn.microsoft.com/en-us/windows/win32/api/d3d11/nf-d3d11-id3d11devicecontext-map).

Two additional adjacent-page checks with the default host protection configuration passed on both CPU paths. Their evidence is in `results/20260914T124544.936108Z/default-mprotect.json`. Normal probes explicitly use `WIE_MPROTECT=0`, which disables WIE's optional host-page protection layer; software checks of guest permissions remain active. No macOS security protection was disabled.

## Local changes and review

1. Corrected the ambiguous `CMPSD` decoder path: scalar SSE2 comparison had been treated as a string comparison using RSI/RDI. Implemented the eight legacy predicates, preserved the upper lane and added register/memory/NaN/discriminator regression coverage. The JIT falls back to iced for this instruction.
2. Implemented missing `UNPCKHPD`, with register and memory tests. These CPU changes, including the subsequently added `MOVMSKPS`, passed **115 package tests**. They model values, not MXCSR status flags or unmasked floating-point exceptions.
3. Corrected the GUI idle wait so a timeout returns to message processing instead of being retried indefinitely. Two focused runtime tests passed.
4. Replaced the C launcher that executed a second binary with startup inside the actual ARM64 bundle executable. That removes the observed Launch Services/accessibility identity failure. The bundle rejects external launch arguments, strips inherited WIE settings, creates private runtime directories and redirects logs before starting threads. Local ad-hoc signing needs no Apple account. File Provider repeatedly added Finder metadata to the app in Documents and invalidated strict signature checks, so packaging now signs outside that tree and preserves the result as a ZIP in the workspace. Both the live app and a fresh extraction passed strict signature verification; their executable bytes match. No quarantine or macOS security settings were changed.
5. Added scoped AMD64 C exception dispatch: recognized main-executable import identity, scope-table order, dynamic/constant filters, real exception records and control/integer context, plus a filter call stack below those objects. The three executable SEH fixtures passed on both CPU paths after independent review corrected stack overlap, ordering and context-data defects.
6. Added the opt-in D3D11/Metal texture bridge, reference-counted COM objects, validation and real GPU readback. Review corrected export isolation and GPU error cleanup/polling. The validation probe exposed missing `MOVMSKPS`; its implementation now extracts all four sign bits, including signed zero/NaN patterns, and clears the upper GPR bits. The real-DLL control exposed rejection of valid import-free PE images; the parser now treats an absent import table as an empty import set. Final executable controls validate both fixes.
7. Independent review corrected an unreliable negative handle control, checks around `GetMessage` error versus clean quit, binary/result attribution and launcher initialization. Runtime files and builds remain separate from Steam and the working CS2 setup.

The broader WinAPI regression run passed **937 tests**, with **three failures** in existing tests that deliberately create a global bottle under the user's Application Support directory. Two report `PermissionDenied`; the third receives an invalid file handle on that same global path. Those writes are outside this workspace's permitted scope. This is not a clean full-suite pass; the isolated executable matrix above is fully passing. See `winapi-regression-tests.log`.

Exception support remains bounded: recognized C handlers in the main executable at its preferred image base; no demonstrated DLL-handler support, mixed C++/C dispatch, `CONTINUE_EXECUTION`, complete termination-handler unwinding, or floating-point context capture. Unsupported continuation requests stop with an error. The new path advertises only control/integer context fields. This work follows the record/filter model documented in [Microsoft's exception-dispatch overview](https://learn.microsoft.com/en-us/windows/win32/debug/exception-dispatching) and [try/except semantics](https://learn.microsoft.com/en-us/cpp/cpp/try-except-statement?view=msvc-170); the tests establish only the cases listed here.

One final GUI run retained an old trailing word when repainting a static label. This is a remaining cosmetic GDI redraw issue; the mouse, keyboard and shutdown checks passed. The window test does not establish complete Win32 rendering compatibility.

The source diff is saved as `work/gamebridge-pe-lab/results/gamebridge-wie.patch`. This assessment does not establish that changing WIE's timer handling fixes CS2 jitter: CS2 is running through a different runtime.

## Reproduce locally

From the task workspace, using the private toolchains already installed there:

```sh
python3 GameBridge/EnginePrototype/pe64/build-engine.py
python3 GameBridge/EnginePrototype/pe64/build-fixtures.py
python3 GameBridge/EnginePrototype/pe64/run-probes.py
python3 GameBridge/EnginePrototype/pe64/run-probes.py --suite graphics
python3 GameBridge/EnginePrototype/pe64/package-window.py
open "$(cat work/gamebridge-pe-lab/gui-app-path.txt)"
```

The graphics command opts into the experimental provider and preserves the core result pointer while writing a separate graphics pointer. It returns zero only when all 12 controls pass; hardware Metal access is required. The harness stages the authored companion DLL beside its executable and checks its hash before execution. The last command uses normal macOS app launch. Click **Test mouse input**, press **G**, then click **Close test**. Closing before both input checks intentionally fails the guest test. The app is a local test artifact, not a distributable launcher. `GAMEBRIDGE_PE_TRACE` enables optional verbose diagnostics; normal startup keeps that off.

`build-engine.py --fetch` is only needed when the private Cargo cache is incomplete and requires network access. WIE is pinned, Cargo uses `--locked`, and normal builds are offline. Rust 1.97.0 and Zig 0.16.0 are task-owned; no global toolchain is replaced. The Xcode SDK and linker are explicitly matched.

## What this changes for the project

An ordinary ARM64 macOS process can execute these Windows x64 fixtures through software translation without the Apple entitlement path that blocked the earlier experiment. That removes the account/profile requirement from this particular prototype; the new bridge also establishes a hardware-backed texture path. Neither result supplies complete graphics APIs or game compatibility.

The next implementation requirement is shader translation, actual D3D11 drawing and a DXGI/macOS presentation path, verified through a visible window and pixel tests. Steam startup, IPC, authentication and CS2 online behavior would each need their own verified gate after that. High frame rates and preserved visual quality cannot be inferred from these tiny fixtures. The existing Wine-based CS2 setup was not changed or retested here.

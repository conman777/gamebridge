# GameBridge checkpoint — 11 September 2026

The product is our own macOS application. Wine is a separately maintained open-source dependency underneath it. CS2 is the first experimental game profile; it is not yet a supported or verified playable game. The original request for a native CS2 rewrite is superseded for this app route by the user's willingness to use Wine.

## Verified

- SwiftUI app and companion diagnostic CLI compile on this Apple Silicon Mac.
- Seven backend tests pass, including literal argument handling, authentication-preserving Steam commands, error reporting, and cancellation that reaps the exact child PID.
- The pinned 193,354,896-byte Wine Staging 11.17 archive matches its upstream SHA-256.
- The app's service installs the standalone runtime and executes `wine --version`, returning `wine-11.17 (Staging)`.
- The service prepares a separate Steam environment. This also passed against a completely fresh prefix, after correcting the registry-flush race with `wineserver -w`.
- Valve's Steam installer completed through the runtime using its unattended installation option. The 2024 bootstrapper initially requested a slow 32-bit client update.
- Reused the existing 64-bit Steam vendor files: 6,553 files, 801,849,713 bytes, checked against the vendor installation manifest's sizes and CRCs. Account data was not copied. The old bootstrapper remains in `../work/gamebridge-data/imports/steam-installer-bootstrap-backup`.
- Steam itself installed and verified client version `1788652215` (updater built 2 September 2026). Its log records “Update complete, launching Steam,” followed by successful installation verification.
- Steam's web helper created a `SP DesktopLoginWindow_uid0` sign-in window and reported it shown at 09:33:53. This is log evidence, not visual inspection. Steam automatically disabled its browser GPU acceleration after detecting a graphics limitation.
- Imported a separate APFS clone of CS2: 3,166 files, 71,579,849,148 bytes. All relative file paths and sizes match the source; five main binaries also match SHA-256 and have distinct inodes. Steam's app-730 manifest is present, with old account-owner metadata removed. See `import-verification.json`.
- The ZIP was extracted outside Documents and passed strict code-signature verification and plist validation. Its app executable is native ARM64.
- A read-only independent review identified process cleanup and failure-reporting issues; these were corrected. The final reporting loop retains or handles each process in one pass.

## Not yet verified

- Actual app-window appearance and interaction. Computer Use returned: “Computer Use was not approved to use GameBridge.” No alternative method was used to control or capture that UI.
- Steam login and a game launch. The user saw a black Steam window after both the normal launch and the software-browser restart. The third, temporary single-process browser test succeeded: the user confirmed signing in. The user subsequently authorized starting CS2 through Steam, and only that Steam action. Account settings, account files, other Steam actions, and account logs remain outside scope. The setup and launch service were exercised through the companion CLI; the app's controls remain visually unverified.
- CS2 graphics, input, audio, performance, or a genuine online match.
- Public distribution, Developer ID signing, notarization, and runtime licensing/source packaging.

The application remains a development preview. Build success, Wine startup, and prefix creation do not establish playable CS2.

## Local artifacts

- `dist/GameBridge.app`: native macOS development bundle, ad-hoc signed.
- `dist/GameBridge.zip`: development bundle archive with extended attributes excluded.
- `../work/gamebridge-data`: the primary development runtime and Steam prefix.
- `../work/gamebridge-fresh-check`: a fresh-prefix integration check. Its runtime is a symlink to the verified development runtime; its prefix is separate.
- Each data directory's `logs/` contains runtime and initialization output.

The default app data location is `~/Library/Application Support/GameBridge`. To use the already prepared development environment, launch the app with `--data-dir` pointing at the absolute `work/gamebridge-data` path. No CrossOver runtime or existing bottle is used by GameBridge.

File Provider repeatedly adds FinderInfo metadata to the loose bundle under Documents after the build, causing later strict signature checks of that loose copy to fail. The generated ZIP excludes that metadata; its extracted bundle passed strict verification in `/tmp/gamebridge-bundle-check.IGRFJ0`. Use the ZIP for the development handoff. The build clears only FinderInfo and ResourceFork attributes from its generated bundle; it does not disable Gatekeeper or remove quarantine.

## Next acceptance gate

Steam sign-in is confirmed by the user. Latest permission: we may start CS2 through Steam, and only that Steam action. Do not inspect account state or logs, change Steam settings, or perform other Steam actions. The user requested the normal DirectX 11 renderer. A request is pending for the user to remove their earlier `-vulkan` launch option before our next game start. Steam may need to update the imported game before it can join current servers. Only after successful offline gameplay should Steam/VAC matchmaking be tested. Keep compatibility status experimental until those checks have direct evidence.

The bounded Vulkan review did not identify a missing mandatory extension. The renderer explicitly requires `VK_KHR_swapchain`, which this MoltenVK runtime advertises. Several advanced requirements are conditional and default off in the inspected configuration. This supports attempting the existing Vulkan profile; it does not prove that it will work.

## Steam black-window investigation

- Normal launch: CEF reported an ANGLE driver-query error and an unsupported GLES 3.0 context. Steam automatically disabled GPU acceleration; the user still saw black.
- Software launch at 09:37:50: `-cef-disable-gpu -cef-disable-gpu-compositing` reached the browser, and its graphics log confirmed software compositing. Those graphics errors stopped, but the user again confirmed a black window. This attempt failed the visible acceptance gate.
- DXMT v0.80 was downloaded and verified against upstream SHA-256 `8f260e36b5739e68f3bad613381441385c4dc7b85b78ba8de653d5a6a264529d`. It was **not installed**: our Wine mac driver lacks the exported functions DXMT uses to attach Metal views.
- Built `Tools/steam-browser-probe.c` with the checksum-verified official Zig 0.16.0 compiler, targeting Windows x86-64. A separate Wine fixture passed literal arguments, empty arguments, quoted arguments, Unicode, a trailing backslash, and exact child exit-code propagation.
- At 09:52, `Tools/probe-steam-browser.py` temporarily substituted the diagnostic launcher, which ran an unchanged copy of Valve's helper with `--disable-gpu --single-process`. Steam logged the exact flags and created its sign-in window at 09:52:05. The user subsequently confirmed they had signed in, providing direct user-reported evidence that the sign-in interface worked.
- The script restored Valve's official `steamwebhelper.exe` after startup and checked its original SHA-256: `f9ee1d1cc0f06fad16c9a277136a2e1b00b6b668901e28454a7dd8af29afde0d`. No persistent `steam.cfg` update block was written. `-noverifyfiles` was supplied for this diagnostic launch only.
- The diagnostic session reduces browser process isolation. It is not the app's normal launch behavior or a release-ready solution. Its additional original-helper copy must remain available while that session runs and can be removed after it exits.
- Evidence: `../work/gamebridge-data/experiments/browser-single-process/verification.json` and `../work/gamebridge-browser-probe/fixture/verification.json`. Visual result: the user confirmed successful sign-in. CS2 gameplay and online play remain unverified.

A subsequent diagnostic-only review added a kill-on-close process job, termination-signal restoration, and preservation of unexpected Steam updater replacements. The revised wrapper passed its argument/exit-code fixture again and a separate test proving its child exits when the wrapper is terminated. These revisions were tested in the separate fixture prefix, not the signed-in Steam session.

## First user-run CS2 attempt

The user supplied a screenshot of `CRenderDeviceMgrDx11::Init(): Failed to create DirectX 11 render device!` after launching from Steam. This establishes a Direct3D 11 initialization failure, not an established hardware limitation. Our existing GameBridge CS2 command already adds `-vulkan`; a manual Steam launch does not receive those app-supplied arguments. Next step: the user adds `-vulkan` in CS2 launch options and retries. No private Steam files, logs, or UI were accessed to diagnose this screenshot. The Vulkan launch result remains unverified.

## User-run Vulkan attempt

The user reports that CS2 loads briefly and then stops after the requested Vulkan test. This does not identify the failing component. The standalone runtime contains winevulkan, the Vulkan loader, and MoltenVK; presence of those files does not establish game compatibility. Permission has been requested to read only CS2 startup/crash diagnostics and GameBridge graphics logs. The private Steam account boundary remains in force pending a reply; no such logs have been read after sign-in.

## DirectX 11 runtime repair

- The user expressly requested DirectX 11 and allowed starting CS2 through Steam. No Steam UI, account files, game files, or signed-in Steam logs were accessed during this repair.
- A standalone D3D11 probe in the separate fixture prefix reproduced device creation failure for feature levels 11_0 and 10_1 with both built-in Wine renderers. The OpenGL trace identifies Apple M5 / OpenGL 4.1 and a maximum Direct3D feature level of 9_3.
- Upstream DXVK-macOS `v1.10.3-20230507-repack` passed feature-level 11_0 device creation and GPU clear/readback. The native-DLL experiment was app-local to the standalone test only.
- The official builtin archive SHA-256 matched `810b1e5caf8ce975b784fae866a130ad23fa0ea233b0e5609cbc4a45f3ef6f00`. Its two 64-bit DLLs were tested in a private Wine clone, with no app-local DLLs and no DLL overrides. Wine logged builtin loading and DXVK initialization.
- The stronger test created a DirectX 11 window, compiled and ran vertex/pixel Shader Model 5 shaders, verified the expected triangle pixel `(127,64,64,255)`, and presented 762 frames in approximately 10 seconds without device loss. This is graphics-probe evidence, not CS2 performance or gameplay evidence. Direct Computer Use visual inspection was not performed.
- `Tools/install-tested-dxvk.py` installed only builtin `d3d11.dll` and `d3d10core.dll` in GameBridge's own Wine runtime using replacement directory entries and backed up the originals. Wine's DXGI and Steam/game files were preserved. The active runtime then independently passed the device/readback probe with builtin DXVK loading.
- Backup/manifest: `../work/gamebridge-data/graphics/backups/wine-staging-11.17` and `../work/gamebridge-data/graphics/dxvk-runtime-install.json`. Probe evidence: `../work/gamebridge-d3d11-probe/verification.json` and `active-runtime-verification.json`.
- GameBridge's CS2 command now sends only `-applaunch 730`, allowing the game's default DirectX 11 renderer. Seven backend tests pass, and the development app/ZIP were rebuilt. The runtime repair is currently reproducible through the diagnostic installer script; it is not yet wired into a fresh user's app setup flow.
- Upstream DXVK license is retained in `ThirdParty/DXVK-macOS/LICENSE`. No async shader option or trust/anti-cheat bypass was enabled; the diagnostics explicitly disabled async. Wine remains an independent dependency, and this is not a native CS2 port.
- Next gate: after the user confirms removal of their Steam `-vulkan` option, start CS2 through genuine Steam and obtain its actual outcome. No CS2 launch with the repaired DirectX 11 runtime has occurred yet. Gameplay and online matchmaking remain unverified.

## User report after DirectX 11 runtime repair

The user reports CS2 is still crashing on DirectX 11. Both installed replacement DLL hashes still match the tested builtin package; GameBridge still launches without its former Vulkan flag. This does not establish that the game loaded the new backend. The precise symptom and game failure location remain unknown. Requested clarification: same DirectX device dialog versus silent exit versus a different error. Requested narrow permission for CS2 crash report and graphics diagnostic output; no game/account diagnostics were read while this permission is pending. Do not treat the successful standalone probes as successful CS2 gameplay.

## Confirmed CS2 menu and relay failure (latest evidence, September 11)

Supersedes earlier pending/crash-only entries: the user supplied a screenshot of CS2 rendering its main menu. Official matchmaking reports that all UDP relay pings failed. This does not establish Steam API failure. Gameplay and online matchmaking remain unverified; the user reports low frame rate without a measured FPS.

The user approved read-only CS2 crash, graphics, and networking diagnostics; Steam account files and other account activity remain excluded. macOS application firewall is disabled. Standalone UDP DNS requests returned matching responses on both native macOS and the isolated Wine fixture. This proves only UDP port 53 connectivity, not Valve relay reachability. Existing filtered game output supplied no relay error details.

The active log exceeded 1 GB with recoverable MoltenVK descriptor warnings. GameBridge now sets MVK_CONFIG_LOG_LEVEL=1 to retain errors while suppressing that flood on a fresh session. No FPS gain is claimed. The app was rebuilt and seven backend tests pass. A dry-run-checked launch-cs2-diagnostic.py prepares a 1280x720 DirectX 11 launch with FPS display and console logging; it does not stop Steam or change stored Steam settings. Its actual game behavior remains unverified. Explicit permission has been requested to close CS2 and restart only the GameBridge Steam session for this test; no restart was performed during this diagnostic step.

## Performance retest

User reports over 100 FPS in the 1280x720 window, versus previously below 25. Resolution and logging both changed, so individual contributions are unmeasured. User found the window too small. Closed only CS2 gracefully and relaunched via the existing Steam session with -fullscreen -w 1920 -h 1080. Verified running CS2 PID 76949 received those arguments. Actual fullscreen appearance and gameplay FPS remain awaiting verification.

## Severe frame pacing issue

User reports about 160 FPS at startup but unplayable stutter. The game VProf capture covers 512 included frames and 13 one-second intervals (94 frames excluded): average 73 FPS, P1 4.6 FPS, FrameTotal P99 217.94 ms, Present_RenderDevice P99 213.82 ms. This localizes most recorded tail latency to presentation; it does not identify the underlying cause. Sanitized evidence: work/gamebridge-cs2-diagnostics/stutter-vprof.txt.

A standalone triangle Present-call timing test passed with no device loss. After 30 warmup frames, immediate Present p99 was 9.498 ms (max 15.088), and synchronized Present p99 was 9.523 ms (max 12.549). These measure API duration on a small workload, not game frame pacing. Neither reproduces CS2's tail stalls. A 60 FPS engine cap experiment is prepared with the same 1920x1080 window and graphics backend. Waiting for menu/match state before restarting to avoid interrupting a live match. No smooth-gameplay claim.

## Visual quality constraint (current user instruction)

Do not lower resolution, textures, shadows, effects, or substitute upscaling to improve FPS. Preserve the intended visual quality and target runtime/translation overhead, synchronization, shader handling and frame pacing. Highest-setting playability is a target requiring evidence, not an established capability. Do not automatically maximize settings during an unrelated runtime experiment.

## Latest performance and Metal lab checkpoint (September 11, 2026)

The user reports substantially better smoothness, but residual stutter and 40–60 FPS. That session used an explicit 60 FPS cap; it is not a measurement of the M5 maximum. CS2 had exited, so it was relaunched through the existing Steam session with the same 1920×1080 window and a 90 FPS cap. Process 81050 confirmed those arguments. Quality, saved resolution, and shader caches were preserved. The higher-cap gameplay comparison is pending.

The temporary graphics trace is stopped. Of 907 graphics-pipeline creation calls, 118 took at least 50 ms and the slowest took 485.7783 ms. During later capture there were six more such long calls. This makes shader/pipeline preparation the strongest measured long-call source, but aggregates cannot attribute every hitch to a frame. The DXVK cache persists and has grown from 524 to 1022 loaded entries. The forced FIFO test did not improve jitter and was removed; saved VSync is 0.

An isolated Metal backend lab now contains pinned Wine 11.17 and DXMT v0.80 source. Five narrow Wine visibility annotations and a DXMT window bridge avoid reading the obsolete Wine 8 private window structure. The DXMT source passes syntax checking; neither patch has been runtime-tested or installed. Meson, Ninja, and CMake were installed inside the lab only; LLVM 15 and Bison build preparation is underway. This work must pass standalone rendering, presentation, and window lifetime tests before any CS2 swap.

Computer Use remains authorized but cannot attach to Wine/CS2 (timeoutReached -10005 on another direct app attempt). User-facing gameplay verification still relies on the user's actual test; no visual inspection or final playability is claimed.

## Metal backend compilation and standalone verification

LLVM 15.0.7 and the patched Wine 11.17 macOS driver compiled successfully. The driver exports all five required functions. Rebuilt the DXMT v0.80 Unix bridge and shader compiler from the pinned source, using the matching unchanged official v0.80 Windows DLLs. A cloned lab runtime preserves the original active runtime.

Both the current DXVK renderer with the rebuilt driver and the new DXMT renderer passed the new standalone probe: feature level 11_0, SM5 vertex/pixel shaders, nine numerical pixel checks, 72 presented frames, 640×360 to 800×450 resize, and swapchain recreation on the same top-level HWND, with no device loss. Evidence is under work/gamebridge-metal-lab/logs. This is functional test evidence, not CS2 gameplay/performance evidence.

The first DXMT attempt failed because the new WineMetal DLL was absent from the test prefix; installation fixed it. Added an explicit preflight check before the experimental Steam launch to avoid repeating that missing-module condition. The Metal driver cache path override is unavailable and falls back to the system Metal cache; DXMT's own shader cache path remains task-owned.

Saved only CS2 video settings for comparison, added the matching WineMetal support DLL to the owned Steam prefix, and restarted the owned Steam session using the lab runtime and the already-authorized temporary browser workaround. CS2 launch and quality verification are the next gate. Original runtime remains available for rollback.

## Current user test: DXMT / Metal, unchanged video settings

CS2 process 6702 is running through genuine Steam using the lab winemac.so, winemetal.so, DXMT d3d11.dll and dxgi.dll; lsof verifies these exact paths. The game identifies Apple M5 and successfully creates a DirectX 11 FlipDiscard / AllowTear swapchain. Launch flags are windowed 1920×1080 and fps_max 90. This is a Wine compatibility runtime, not a native CS2 port.

The first Metal game launch automatically reset graphics for the new adapter. Closed only CS2, restored the prior video settings while retaining the Apple adapter VendorID/DeviceID, disabled AutoConfig, and relaunched. The final diff of every saved setting.* key against the pre-Metal snapshot is empty. No quality reduction or upscaling change was intentionally applied. The existing saved profile is not evidence of maximum-quality playability.

The new Metal runtime also cannot be attached to with Computer Use (-10005). Asked the user to verify visible output, FPS range and stutter in the same area. That experiential check is pending; do not claim the FPS or stutter target has been met. Heavy builds and standalone probes have stopped. The original DXVK runtime and pre-Metal video configuration are preserved for rollback.

## User-confirmed Metal improvement and local Practice preference

The user confirms the new game run was playing, felt a lot better, and topped out at 90 FPS. That was the configured cap. The completed engine report includes 4,979 frames across 68 one-second intervals, excluding 651 frames: average 83.6 FPS, P1 58.0 FPS, FrameTotal P99 17.24 ms. Rare stalls remain (1-second maximum FrameTotal P95 217.61 ms). These are different scenes/captures from earlier runs, so avoid a controlled-causal performance claim.

User requests future tests in local Practice on the current default map, rather than requiring online play. The last diagnostic identifies Dust II. Added --practice-dust2 to the diagnostic launcher, using the game's normal game_type/game_mode/map startup commands. Started a new run with cap 120, the same 1920×1080 window and identical saved video settings. Process 7137 arguments confirm the setup; the console confirms Dust II, loopback and competitive_offline config and VProf start.

Computer Use by the Counter-Strike 2 app name also failed with -10005 and exceeded its requested 30-second timeout. Do not repeat that attachment pattern or claim an interactive playthrough. The new 120 FPS outcome remains pending; game is left running for the user.

## Fullscreen repair on the user-confirmed ~100 FPS Metal setup

The user confirms the 120-cap DXMT run worked really well at about 100 FPS, but fullscreen was unusable. They also report that Computer Use opened the wrong Counter-Strike installation and CrossOver. Read-only CUA inventory exposes an inactive CrossOverHelper shortcut, not the running GameBridge process. Do not select Counter-Strike 2 by that registered app name; launch only the verified owned Steam/game/runtime paths.

Added a standalone fullscreen probe and a read-only CS2 window geometry diagnostic. The fullscreen probe passed in the account-free graphics prefix: 1920x1080 backbuffers throughout, complete monitor coverage in fullscreen, 72 successful presents, nine numerical pixel checks, no device loss, and restored original window geometry. No ALLOW_MODE_SWITCH or ResizeTarget was requested.

Backed up CS2 video settings and replaced saved -1 dimensions with the established 1920x1080 comparison resolution. First fullscreen launch (PID 8811) loaded local Dust II but was observed minimized and subsequently exited; exit cause remains unverified. Disabled only setting.fullscreen_min_on_focus_loss and relaunched through the existing GameBridge Steam session. Current PID 9374 has the verified fullscreen / 1920x1080 / cap120 / local Dust II arguments. The game log confirms 1920x1080 rendering and competitive_offline. Win32 diagnostics confirm a non-minimized foreground CS2 client covering the entire 3024x1964 monitor.

The game automatically set nowindowborder=1; all other saved graphics settings remain unchanged. Fullscreen geometry is verified, but visible output, aspect ratio, input, FPS and smoothness in this new run still require the user's test because Computer Use cannot identify this Wine application. Game is left running. Evidence: work/gamebridge-metal-lab/cs2-fullscreen-verification.json and logs/cs2-fullscreen-focus-test-window.log. No highest-quality or completed product claim.

## User screenshot disproves prior fullscreen presentation claim

User's September11 15:12 screenshot shows the game image restricted to the upper-left, with black unused space, despite full-monitor HWND geometry. The prior geometry/backbuffer tests did not verify visible presentation. A temporary bounded Unix-bridge diagnostic found CS2 requested Metal output changing from1920x1080 to3024x1964 while its scene render targets remained1920x1080. The acquired drawable matched the requested layer size; the proposed cached-vs-actual drawable mismatch was not reproduced.

Expanded standalone fullscreen coverage to presentation before ResizeBuffers and to explicit display-mode switching. Physical mode selection substitutes1920x1200 for1920x1080. Wine EmulateModeset correctly keeps1920x1080 in both global-fixture and executable-specific fixture tests. However, applying it only to cs2.exe caused startup failure before DirectX: Wine reported virtual allocation failures, experimental OpenGL framebuffer surfaces, and c0000005. The setting was restored to its exact previous state and read back; do not reapply it as a verified fix. Setting coop_fullscreen=1 was reset to0 during CS2 loading and did not repair the output mismatch.

Native-resolution baseline: changed only the saved render width/height to3024x1964, preserved all other current quality settings, and launched the same local DustII Practice at cap120. PID10835 has matching3024x1964 scene render targets and full-monitor non-minimized client geometry. This increases pixel workload and is not a proven~100 FPS result. User visual and FPS feedback is pending.

Restored the original quiet winemetal.so (sha2567ed2aa89deb7d9878ac93f4f19a13f3e959878a03b6a208c4b60f4478094c999) using atomic replacement. Temporary diagnostic source is archived under work/gamebridge-metal-lab/diagnostics; the working source has its instrumentation removed. No behavior-changing backend DLL patch was installed. Lower-resolution fullscreen scaling and complete visual playability remain unresolved.

## Online jitter: software checks and one-tick comparison

The user reports an 88 ms network jitter reading and explicitly directs the investigation toward CS2/software, saying Wi-Fi is not the issue. Earlier native route/link/timing measurements are retained under `work/gamebridge-cs2-diagnostics/jitter`; they are ICMP/host measurements and must not be equated to CS2 UDP jitter. No router, Wi-Fi, firewall, VPN or other network configuration was changed.

The prior online game log records roughly 3.9–8.6% late user commands in four-second summaries, predominantly zero dropped commands, and SteamNetworkingSockets lock holds up to 40.5 ms. These warnings do not establish a particular Wine defect. An earlier completed 107 FPS VProf report is from local Practice, not the problematic online interval.

Checked Valve's public GameNetworkingSockets source at a424b7db649438acafb60c99cae6667587c42732. Its Windows service thread requests THREAD_PRIORITY_HIGHEST and uses an event wait around socket processing. This is reference-source evidence, not proof of the exact implementation in the installed proprietary CS2 build. Read-only macOS thread metadata identifies the running CS2 SteamNetworkingSockets thread at base/current priority 40, above the usual game-thread base 31. Thus a missing priority boost was not reproduced; periodic metadata does not measure lock waits or rule out starvation under match load.

Added narrowly scoped CS2 thread metadata and localhost UDP timing tools. The UDP helper uses WSAEventSelect and WaitForSingleObject at the same requested thread priority, sharing the owned Wine prefix/server. Two runs each completed 960 Wine and 960 native echo round trips without timeout. Wine p99 was 0.405/0.401 ms; maxima were 0.577/2.751 ms. No round trip exceeded 16 ms. These synthetic, menu-time measurements include echo-server scheduling and both socket paths; they neither reproduce nor explain the reported 88 ms online spikes. No game process memory, stacks, packet contents from actual gameplay, or Steam account data were read.

Added explicit optional --network-telemetry and --net-buffer-ticks launcher flags. Preserved the original five network/telemetry values in `buffer-test-before.json`, launched only CS2 through the existing owned Steam session, and verified PID12275 uses the expected game and Wine Metal Lab modules. CS2 confirms cl_net_buffer_ticks=1 at16:46:25; saved telemetry settings match the requested values. The saved video file SHA-256 is identical to before this experiment. The one-tick buffer adds roughly15.6 ms receive margin/latency; it may reduce missed packet deadlines but does not remove raw jitter. Runtime binaries and graphics quality were not changed for this test.

Independent review corrected the metadata query to use an exact cs2.exe lsof file filter with numeric/no-DNS options, replaced opaque pthread addresses with actual kernel thread IDs, and tightened the probe's timeout bound. Re-ran the corrected metadata collector and rebuilt/re-ran the UDP probe. macOS process discovery must handle Windows backslash executable paths; an endswith('/cs2.exe')-only filter misses this Wine process. No game process was killed during this investigation.

Current result is partial: buffering and detailed telemetry are active, but their online effect remains unverified. The user has been asked to compare the same online server and report jitter, packet misdelivery and perceived movement smoothness. No online match was queued automatically. The correct Wine game still cannot be directly inspected with the available Computer Use app attachment; do not open the unrelated CrossOver shortcut or claim a visible/interactive playtest. Evidence and remaining gates are in `work/gamebridge-cs2-diagnostics/jitter/verification.json`.

Final diagnostic review added a shared total deadline and cancellation to the native echo collector and a fresh failure report for a Wine timeout/launch failure. A mocked timeout completed in0.103s with failure124 and no game/process launch or real-result overwrite. The final rebuilt helper passed another960+960 echo run: Wine p990.380ms, maximum0.538ms, no timeout. Three bounded runs were used as the diagnostic implementation changed; none constitutes an online CS2 test.

## Direct game-window observation and persistent multiplayer jitter

Native targeted window capture now works: verify the owned CS2 PID with the thread diagnostic, enumerate its windows using Tools/cs2-capture-window-list.m (CGWindowListOptionAll), select the full-size3024x1964 window, then use screencapture -x -o -l WINDOW_ID to a task-owned image and inspect it. This avoids the inactive CrossOver shortcut. Direct CUA interactive input remains unavailable; window captures are still images, not proof of perceived smoothness.

The user's17:11 screenshot shows Cache at74FPS average, ping26ms, incoming jitter79ms/outgoing78ms, incoming misdelivery18.6% and loss4.5%. Logs from that match include223ms frames dominated by Client Rendering. CS2 and Steam subsequently exited; no process was killed by us. Relaunched only the owned Steam/game with saved display, cap120 and local Practice on installed de_cache using the new --practice-map option. PID13315 reached competitive_offline; native capture cache-practice-window.png shows54–56FPS and max31ms with zero local misdelivery. Saved video SHA-256 remained unchanged. These different scenes/modes are not a controlled FPS comparison. A five-second sample completed, but translated Windows stack unwinding is largely unresolved/repetitive; do not claim it identifies a specific blocking function.

The user then joined multiplayer. On request, captured that live match without interrupting it: multiplayer-live-1.png shows de_ancient_night, ping6ms, incoming jitter85ms/outgoing76ms, incoming misdelivery8.2%, zero loss in that displayed interval, average89FPS and instantaneous71FPS. Earlier in the same match, a223.85ms frame at17:24:04 spent211.37ms exclusive/213.68ms inclusive in Client Rendering, with21/22-iteration presentation wait warnings. The metrics demonstrate persistent packet timing spikes and separate rendering stalls; a causal relationship is unproven.

The later17:26 synthetic packet probe completed, but its simultaneous CS2 identity check failed. Do not label it a verified test under multiplayer load. Full evidence and exact metrics: work/gamebridge-cs2-diagnostics/jitter/multiplayer-observation.json. One-tick buffering remains an unverified mitigation, not a completed fix. No rendering/runtime/network configuration change was applied during live observation.

Independent DXMT source review identified unproven candidates: shader/PSO workers grow from2 up to2xhardware_concurrency and request TIME_CRITICAL; encode/finish threads also request TIME_CRITICAL, and pipeline consumers can block on compilation. v0.80 has no runtime compiler-count/priority knob; changing this requires an isolated PE rebuild. d3d11.preferredMaxFrameRate is a supported Metal pacing control that preserves image contents, but cannot remove compilation stalls. No such change has been applied. The earlier macOS stack sample is insufficient to attribute current jitter to compiler contention.

## Compiler scheduling trial rejected; source build now reproducible

Built pinned DXMT v0.80 PE64 baseline and a separate patch adding compiler worker-count/priority and Metal concurrent-compilation controls. The actual scheduler passed 256 dependent jobs, checksums and priority checks with one worker, four workers and upstream automatic scheduling. Both rebuilt graphics variants passed standalone shader pixel/resize tests; the scheduling candidate also passed fullscreen transitions. Build commands, pinned dependencies and immutable versioned DLL manifests are under work/gamebridge-metal-lab/builds/pe-build. No proprietary CrossOver runtime was used.

Tested four above-normal compiler workers and disabled maximized Metal compilation in real Steam CS2, using a cloned runtime and backed-up prefix DLLs. The game started; its graphics log confirms the settings. The later direct capture shows Nuke (not the requested Cache Practice), average90FPS, instantaneous37FPS, max33.1ms, incoming jitter83ms and outgoing78ms. The user reported unchanged feel. This trial did not fix the reported jitter and must not be described as a performance improvement. Exact original prefix DLLs were restored, and saved video-file hashes remained unchanged. Evidence: work/gamebridge-cs2-diagnostics/jitter/scheduler-trial.json and work/gamebridge-metal-lab/rollback/steam-before-scheduling/receipt.json.

Independent integration review found and corrected stale passing checkpoints, ignored cleanup failures, missing prefix/native-bridge hash checks, and acceptance of incorrectly named test records. Eight failure-path/dry-run tests pass. The failed scheduler experiment remains an explicit diagnostic option, not the normal runtime.

## Direct socket arrival timing diagnostic

Built an opt-in native Wine diagnostic that records only aggregate socket timing, counts and numeric socket IDs for cs2.exe (plus the task-owned fixture executable). It does not log packet payloads, peer addresses or Steam account data. Logging is capped at360 rows and180seconds. It compares macOS SO_TIMESTAMP arrival timestamps with Wine receive time, strips its private native control header before Windows conversion, and reserves extra ancillary space. Timestamp clocks that jump are flagged. Thread-local socket slots and final partial intervals limit coverage; this is not a complete packet trace or a measurement of NIC/wire arrival.

SCM_TIMESTAMP_MONOTONIC cannot be directly subtracted from Rosetta mach_absolute_time on this Mac: a native ARM fixture passed, while the x86 fixture produced a bogus~112million ms difference. SO_TIMESTAMP wall timestamps passed the Rosetta fixture instead. Known0/5/20/80ms receive delays measured0.036/6.281/25.018/85.008ms. The final Wine fixture measured~81–82ms when an80ms delay was inserted, stayed silent when disabled or run as an unrelated executable, and preserved Windows IP_PKTINFO without exposing its native timestamp. All96 echo packets returned correctly in each of four final checks.

The original staging runtime uses server protocol962, whereas pinned upstream Wine11.17 uses961. The diagnostic clone therefore uses a source-built matching upstream ntdll.so and wineserver; it is not an otherwise identical staging runtime. Corrected only the clone's winemetal.so dependency from ntdll.so to @rpath/ntdll.so and ad-hoc signed it. Original runtime binaries remain unchanged. The clone passed original-backend shader/resize/fullscreen tests before game use. Manifest and limits: work/gamebridge-metal-lab/builds/network-timing/manifest.json.

September12 local Cache Practice launched through genuine Steam as PID22204. Direct capture udp-practice-window.png fills3024x1964 and shows67FPS average,58 instantaneous, max19.1ms and zero local misdelivery. Saved graphics hashes are unchanged. Actual CS2 startup/local-session UDP aggregates contain170 receives, max socket queue7.112ms and no queue samples over16ms. These include relay discovery/probes; no affected multiplayer interval was captured, so this does not explain or disprove the user's online jitter.

A separate localhost event test ran while that exact game PID was verified before and after:960 Wine round trips, p990.5039ms, max1.29ms, none over16ms;960 native round trips, max2.383375ms. This verifies the synthetic event path during local game load, not actual multiplayer packet processing. The owned diagnostic session is stopped after the test to avoid mixing its protocol961 server with the usual staging runtime. Overall jitter remains unresolved. The next useful evidence is the new arrival/receive measurement during the actual affected online interval; do not repeat unsupported compiler or graphics-quality tweaks.

## September 12: renderer wake-up code correction

Re-examined existing multiplayer recordings instead of treating them as missing: SteamNetworkingSockets recorded a 120.6 ms lock hold, and a separate frame recorded 223.85 ms total / 211.37 ms exclusive Client Rendering. Valve's public reference source measures elapsed outer-lock hold duration, including time a thread is descheduled; its tags are not per-function CPU timings. It releases the global lock around the ordinary socket event wait. The warning therefore does not prove Wine's receive call took 120.6 ms or that Wi-Fi is responsible. The source may differ from CS2's proprietary build.

Found and reproduced an avoidable wait delay in our Zig/libc++ PE rebuild: Windows atomic waiting uses timed polling and a no-op platform wake function. In 216 synthetic wake observations, the worst polling wake delay was 47.7578 ms versus 0.0729 ms using explicit Windows address wakeups. The original downloaded DXMT DLL instead uses GNU's condition-variable implementation, confirmed by disassembly, so the rebuild defect must not be claimed as the original jitter's established cause.

Implemented a seven-file DXMT patch replacing the command queue, CpuFence and pipeline-ready wait/notify pairs with explicit Windows address waits. Predicate rechecks, memory ordering, native-host behavior, compiler policy and graphics contents are preserved. The failed scheduler patch is absent from this candidate's PE build. Four sizes each passed 4,096 handoffs; actual CpuFence passed 8,000 signals and four waiters. Exact candidate DLLs passed numerical shader/resize/fullscreen checks. Twelve launcher gate tests pass. Evidence and reproduction notes: work/gamebridge-metal-lab/builds/atomic-wake/README.md.

Created a separate Wine Native Wake.app clone with the original staging core and quiet native bridge. Backed up only the owned Steam-prefix renderer modules, staged the coherent candidate DLLs, and started genuine Steam CS2 with saved display and cap120. Process26289 and all three loaded candidate modules were verified. Saved video hashes are unchanged. Direct native window capture shows full3024x1964 output, but the observed session is Shelter Deathmatch rather than requested Cache Practice, so no controlled FPS improvement is claimed.

The game still logged a222.05ms frame with216.56ms exclusive Client Rendering, presentation wait warnings, network lock holds and late commands. A five-second sample still has largely unresolved translated Windows stacks; observed Metal completion waits are not sufficient to diagnose the hitch. The measured rebuild correction is valid, but overall stutter and multiplayer jitter remain unresolved. The user reports movement is 'About the same', so this trial failed as a jitter fix. After the user confirmed leaving the match, the owned session was shut down and the three original prefix modules restored with exact hashes and unchanged video settings. No normal runtime promotion. Rollback is available at work/gamebridge-metal-lab/rollback/steam-before-native-wake/receipt.json. The requested independent reviewer remained pending and did not complete a review; direct source review and executable tests were completed locally.


## September 12: native Metal call timing and online test protocol

The native-wake trial failed the user's comparison ("About the same") and was rolled back after the user left. Added an isolated Wine Metal Timing clone retaining the original staging core and original downloaded DXMT PE modules. Only its native bridge adds opt-in elapsed/calling-thread CPU timing around eight Metal wrappers. It logs completed calls at least50ms, with120rows per operation, and emits an activation marker only for cs2.exe or our graphics/clock fixtures. Disabled/unrelated processes stay silent. There is no shader, account, packet-payload or address recording. Regular-file output is bounded but instrumentation adds overhead; this is not an FPS benchmark.

Calibration rejected CLOCK_THREAD_CPUTIME_ID under Rosetta: one busy loop reported60ms while process accounting showed2.46s CPU. Replaced it with Mach THREAD_BASIC_INFO, retaining a five-second fixture deadline and checking against process getrusage. Final busy result:60.079ms elapsed/60.002ms thread CPU; sleep84.863ms/30us CPU. Clock opt-in, unrelated-process silence and120row cap pass. The exact signed bridge then passed numerical shader/resize/fullscreen checks with its ready marker, and a disabled graphics control without any marker. Sixteen launcher tests pass. Independent review found no remaining clock/arithmetic/Mach-port ownership defect; limitations are retained in builds/metal-timing/install.json.

Real CS2 PID27299 loaded all three expected original PE modules and the timing bridge, confirmed by exact-path lsof. Its3024x1964 output and saved video hash remained unchanged. Initial Cache Practice was followed by a user-selected remote Deathmatch on Overpass. At08:48:57, a79.359ms render-pipeline wrapper completion coincided at one-second game-log resolution with a108.78ms frame and99.65ms exclusive Client Rendering. Earlier loading had pipeline calls up to154.659ms and a132.2ms networking lock hold in the same second. This is correlation, not proof of full causality.

Targeted capture at08:49:19 shows Overpass Deathmatch,84average/82instantFPS,6ms ping,91/82ms incoming/outgoing jitter and0% incoming loss. Late user commands continued in subsequent four-second summaries. The eight-call trace does not explain persistent network jitter, and no behavioral fix is promoted. The process subsequently exited; the exit cause was not established. Evidence: work/gamebridge-cs2-diagnostics/jitter/metal-timing-live.json and metal-timing-live-game.txt.

The user's updated required gameplay test is genuine online matchmaking Deathmatch in any of the four offered map groups, with the agent actually moving/playing while diagnostics run. Practice and still images are insufficient for this acceptance criterion. Saved graphics and resolution must remain unchanged. The computer-use inventory still exposes only the inactive CrossOver shortcut, so direct input attachment must be established before claiming an agent-played test. Reopened CS2 at the normal menu with no Practice/map arguments to check attachment.

CS2 reopened as PID27579 via the same verified timing runtime, with no Practice arguments. Its native NSRunningApplication identity was obtained read-only: name wine, empty bundle identifier, and executable/bundle path ending lib/wine/x86_64-unix/wine. Passing this exact observed path to cua.getApp returned Invalid app. Selecting the enclosing Wine application would open a Terminal help wrapper rather than attach to the game, so it was not attempted. This is a computer-control capability blocker, not missing user permission. No agent-controlled movement or Deathmatch entry was performed.

User clarified that online Deathmatch is authorized when useful, not required as the next test or every test. Practice remains available for relevant comparisons; preserve real gameplay validation for smoothness claims. CrossOver is excluded: only independent Wine/DXMT/Metal software is in use.


## Combined arrival/render diagnostic preparation

The isolated Network Timing clone now combines the calibrated native Metal call bridge with a 900-second/1,800-row UDP diagnostic. Fresh known-delay, control-info preservation, disabled/unrelated-process, resize and fullscreen checks passed with exact current binary hashes. The launcher requires both diagnostics to be validated. This remains a diagnostic build using upstream core protocol961; it is not a demonstrated jitter fix. Original graphics quality, video settings and normal runtime are unchanged.

The existing CS2-specific Metal framework cache exists and contains approximately31MB, with updates during CS2 startup. A missing persistent pipeline cache was not established. No redundant mutable binary archive was added. An account-free uniquely bundled Wine host fixture now accepts supported computer-use input; actual CS2 attachment is still being integrated and must be verified before claiming agent-played testing.


## September 12: native library UI priority and working app launch

The user redirected current work toward building the game-selection UI. Jitter remains an open investigation; Wine/CPU translation is a hypothesis, not a confirmed cause. Before that change of focus, the combined diagnostic was launched in genuine CS2 PID29270 through the unique GameBridge CS2 Host.app. Exact executable identity and CUA attachment succeeded, but the attachment took191seconds and no online movement was tested. The session was stopped from its confirmed main menu with the graphics hash unchanged.

Rebuilt GameBridge as a native multi-profile library with game selection, cached CS2 artwork, add/remove, title search, confirmed-installation filter, engine/setup and activity screens. Game profiles persist in task-owned library.json. Numeric Steam IDs and duplicates are validated; corrupted libraries are preserved. Generic games remain untested and do not receive invented installed/compatibility states. No account or entitlement scan occurs. The local app bundle stores development paths only and uses the existing Wine Metal Lab runtime. No Valve assets are bundled.

Fifteen core tests passed and the release app/signature verified. CUA exercised add/select/remove, duplicate handling, search, filtering and persistence after reopening. A long-title truncation was fixed and re-inspected. Independent review caught stale runtime success state and overstated compatibility wording; both were corrected. Temporary profiles are removed. Clicking Play in the app launched the real CS2 PID30403 with exact original DXMT modules/quiet bridge verified and fullscreen3024x1964 visible. Saved video SHA remained ee7d7cc4b3bfce0e6f9077ed6887cf69f44af229a17d7d7ad6cdb536cd7b0087. The game was stopped from its menu; GameBridge is left open. Evidence: ui-launch-verification.json and ui-verification.json.

Remaining product work includes generic installation detection, fresh-machine Metal provisioning and runtime lifecycle management when another diagnostic Steam session is active. This UI milestone does not resolve stutter, establish compatibility of other games or constitute public distribution readiness.


## macOS 28 / Rosetta requirement

The user raised future macOS28 compatibility. Verified local OS27.0/build26A428 and binary architectures: native arm64 UI, x86_64 Wine launcher/game host. Apple Support102527 and September1 developer notice confirm general Rosetta support through27, then a restricted older-game exception. No evidence establishes that our engine qualifies; no macOS28 run occurred. Added MACOS-COMPATIBILITY.md with a separate engine-transition requirement, preserved constraints and concrete validation gates. The sidebar now reports Runtime detected and the Engine page shows the Rosetta dependency, local OS version and macOS28 support not established. No runtime/game/network/graphics behavior was changed.

The compatibility-copy release build passed. Actual Engine page and Runtime detected sidebar were visually verified on native app PID30810. CUA initially timed out after restarting the app; resetting only the CUA tool session restored immediate access. No game test or core test was repeated for this copy-only change.

# Actual CS2 startup work — ongoing

Target: start the installed Counter-Strike 2 client through the independent native ARM64 WIE runtime. This remains **unverified**: no CS2 game interface has appeared through this runtime. Earlier Wine-based gameplay is a separate route and is not counted here.

`run-cs2-startup.py` executes the actual installed `cs2.exe` from an isolated APFS copy-on-write clone under `work/gamebridge-pe-lab/cs2-startup/bottle`. It compares the executable's hash to the installed original, snapshots the engine, limits each diagnostic run, and records the result. No Steam account files are cloned and no game graphics settings are changed.

Observed startup stops, in order:

- `InitializeSListHead`: implemented the Win64 16-byte initialization; authored probe passes.
- `CreateMutexA`: implemented owner-aware recursive mutexes, timed waits, abandonment, and process-local names shared with events/semaphores. Fixed thread-specific error values and thread IDs exposed by contention tests. Forced `TerminateThread` remains explicitly unsupported.
- `PMOVMSKB`, then `BSF`: implemented the CPU operations; added `BSR` and `SHUFPS` coverage and authored machine-code probes.
- `GetWindowsDirectoryW`: found that the existing handler reversed its buffer and size arguments. Corrected; four A/W directory buffer cases pass on both CPU engines, and the existing seeded-directory unit check also passes.

The DLL loader now executes real guest initialization and dependency exports. The captured combined core run `work/gamebridge-pe-lab/results/20260914T164822.684724Z/probes.json` passed 24/24 cases across JIT and interpreter, including mutex teardown and DLL lifecycle. An expanded DLL-only test subsequently passed both engines at `results/dll-lifecycle-20260914T170107.802283Z/results.json`, including low-address modules, no-export entrypoints, and concurrent error-state checks. The latest complete core-suite run predates the fixture readiness correction, so a fresh full run remains due. CPU unit tests passed 119/119, runtime guest-stub checks 13/13, and the targeted directory API unit check 1/1.

The latest actual startup evidence at this writing is `work/gamebridge-pe-lab/cs2-startup/runs/20260914T170225.010488Z/result.json`. Three read-only, unnamed file mappings (PAGE_READONLY, maximum size zero) are required for game signature files. The diagnostic-only mapping handler currently rejects these explicitly. Startup then reaches the launcher CPU feature check and displays an SSE4.2 requirement; CPUID currently returns zero features. Instructions and a verified feature model are being developed. The error path subsequently faults at a null pointer. This is not a successful game launch.

Graphics work independently verified real DXBC → Metal library → pipeline → GPU draw/readback on Apple M5; see `../metal-shaders/README.md`. Integration with guest D3D11 rendering is ongoing. It does not establish CS2 graphics compatibility or performance.

Known substantial gaps include static PE TLS, parts of the Windows API surface, complete D3D11/DXGI rendering and presentation, Steam client integration, and real game validation. These are ongoing implementation work, not silently successful stubs. The test launcher deliberately records `game_interface_verified: false` until direct UI evidence establishes otherwise.

## Subsequent verified integration — 17:40 UTC

The core suite at `results/20260914T173844.106389Z/probes.json` passed **34/34** on JIT and iced, now including real coherent file-mapping aliases, cancellable Sleep, actual SSE4.2/POPCNT instructions and a conservative CPUID model. CPU unit tests passed **129/129** in `cpu-sse42-exact-tests.log`; the exact packed-string test checks output masks/indices and flags for all four forms across 256 immediates. Graphics passed **14/14** in `results/20260914T173653.213037Z/probes.json`, including a real guest shader draw through native Metal. The feature model does not advertise AVX, XSAVE, FMA, SSE4.1 or other unverified feature families.

Actual CS2 retries still do not start the game interface. The JIT run `cs2-startup/runs/20260914T173916.627761Z/result.json` now enters the read-only signature mapping path, but its SSE2 wide-string scan overruns the executable image at RIP `0x140010563`. The iced comparison `.../20260914T174009.069379Z/result.json` passes that code and stops at unsupported `USER32.dll!wsprintfW`. This is a concrete JIT/interpreter divergence under investigation; no game bytes or signature checks were patched. USER32 formatting is being implemented to expose the following real-game diagnostic.

A read-only PE audit at `cs2-startup/dll-initialization-audit.json` establishes that tier0.dll and engine2.dll require static TLS templates and executable callbacks. Their callback code reads per-thread `gs:[0x58]`; a global buffer cannot correctly implement that requirement. CPU segment-base and loader/thread-lifecycle changes are staged separately and remain unverified in the full engine.

The USER32 formatter now passes A/W register-and-stack argument, Unicode literal, precision, numeric width/sign and CP1252 conversion controls. Unmappable Unicode-to-ANSI conversions fail explicitly instead of emitting HTML character references. The full core matrix passed **38/38** at `results/20260914T175301.776880Z/probes.json`. The subsequent iced CS2 run `cs2-startup/runs/20260914T175407.401709Z/result.json` read gameinfo.gi and gameinfo_branchspecific.gi, then mapped the original 37,585,560-byte client.dll. The 30-second diagnostic limit ended the run there; no game interface or further error was observed. This does not establish that the mapped library was initialized or its validation finished.

## Direct-chain comparison and local relocation

The full authored string loop reproduced the actual JIT failure only with direct block chaining enabled. Actual CS2 run `cs2-startup/runs/20260914T180519.871701Z/result.json` used `WIE_JIT_CHAIN=0`, passed the string scan and advanced to loading `tier0.dll` in about nine seconds. It stopped at the explicit static PE TLS guard, followed by missing FormatMessageA on the error-reporting path. This comparison is a diagnostic, not the final CPU fix.

After moving resident development data outside iCloud, `cs2-startup/runs/20260914T184134.736308Z/result.json` reproduced the same tier0 stop in about ten seconds. The original game executable remained unchanged. Existing workspace paths resolve through a link to local Application Support; see `../../LOCAL-STORAGE.md` for the relocation and separate unresolved cloud-only recovery issue.

DLL static TLS code and a bounded FormatMessageA/W implementation are now in source. Their combined build and runtime gates are pending GS/FS CPU integration and the generic JIT chain correction. The startup harness offers `--static-tls` explicitly; it must not be used as evidence of working initialization before authored controls pass. The game interface remains unverified.

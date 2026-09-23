# Real DLL initialization foundation

This change targets the isolated WIE PE64 prototype. It does not install or change Wine, CrossOver, Steam, or the existing playable CS2 runtime. It is not evidence that CS2, Steam authentication, or a complete Windows loader works.

## Behavior being implemented

`LoadLibrary` allocates distinct owned image reservations, maps/relocates PE sections, loads dependency images, and resolves imports against actual dependency exports. It only uses the existing host API dispatcher for virtual system libraries. A dynamically encountered unknown host import is rejected instead of allocating a fake address in a private dispatch-table clone that the executing runtime cannot see.

New images initialize in dependency-first order. The existing guest callback bridge provides the Win64 argument registers, aligned stack and 32-byte shadow space. The runtime waits for the actual guest DLL entrypoint to return before advancing the transaction or returning from `LoadLibrary`. Intermediate initializer returns are not reported as completed loads.

Successful repeated loads increase the reference count without rerunning initialization. Final `FreeLibrary` calls the parent and then unreferenced dependencies with `DLL_PROCESS_DETACH` before releasing image allocations. `HMODULE` equals the image base.

An entrypoint returning FALSE receives detach itself; successfully attached dependencies are then detached in reverse order, owned images are released, acquired references are rolled back, and `LoadLibrary` returns NULL with error 1114. Mapping, dependency and export-binding failures roll back registration rather than leaving a module that a second load can incorrectly return as successful.

These entrypoint/return contracts follow [Microsoft's DllMain documentation](https://learn.microsoft.com/en-us/windows/win32/dlls/dllmain). Constructors are executed only insofar as an actual supported CRT entrypoint executes them; this work does not synthesize CRT initialization.

## Explicit limits

- PE static TLS directories are rejected before image allocation with `ERROR_NOT_SUPPORTED`; TLS templates, indexes and callbacks are not implemented by this change. Existing dynamic `TlsAlloc` support does not establish static TLS support.
- Worker-thread loader callbacks and overlapping/reentrant loader transactions are rejected rather than exposing partially initialized DLLs. A complete process loader lock/worker callback implementation remains outstanding.
- PE export forwarders, ordinal-only exports, complete path/search flags, loader notifications for new threads/process exit, and Windows loader exception unwinding remain broader work. Existing `LoadLibraryEx` flags handling is incomplete.
- Allocations currently use the guest VirtualAlloc machinery so ownership, collision rejection and release are correct; this does not establish full Windows `MEM_IMAGE` metadata semantics.
- A failure while executing a guest callback can stop the prototype rather than reproduce all Windows loader recovery behavior. No runtime compatibility or performance claim follows from authored fixtures.

## Authored controls

Build: `python3 GameBridge/EnginePrototype/pe64/build-dll-lifecycle.py`

Run after the coordinated engine build: `python3 GameBridge/EnginePrototype/pe64/run-dll-lifecycle.py --profile debug`

The control program observes actual dependency values, entrypoint side effects, attach counts, HMODULE/image-base identity, repeated loads, delayed detach until final release, parent-before-dependency detach order, failing attach/detach event sequences, preservation of an independently held dependency, repeated missing-dependency/export failures, clean unload/reload, and explicit static TLS rejection. All DLLs and import libraries are authored fixtures. Two negative DLLs copy the authored parent image with one fixed-length import-name change; they are not modified game files.

The runner snapshots the engine and fixture hashes, records commands and output, and requires both a successful process exit and the completion marker. It tests JIT and iced independently. Core-harness integration must stage **all** `dll_lifecycle_*.dll` files, including `dll_lifecycle_missing.dll` and `dll_lifecycle_missing_export.dll`; otherwise missing-dependency tests degenerate into missing-parent-file tests.

The first run exposed the original loader's overlapping preferred-base allocation: `mem_map` is intentionally idempotent and cannot detect a DLL collision. Both engines rejected first load. The source was corrected to use owned, collision-checked reservations; final results must be taken from the subsequent captured runner output, not the initial failure or this implementation description.

## Captured verification

The coordinated core run `work/gamebridge-pe-lab/results/20260914T164822.684724Z/probes.json` passed all 24 controls, including DLL lifecycle on both JIT and iced. The earlier TLS error-code wrapper overwrite was fixed before that run. Independent review subsequently identified callback thread-identity activation, low-base export dispatch and absent-export-directory cases; `review_gamebridge` owns those follow-up corrections and their regression verification. This report does not claim those later changes were covered by the earlier run.

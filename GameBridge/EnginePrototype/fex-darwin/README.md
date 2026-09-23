# Experimental FEX Darwin UnixLib helper

This is an isolated native ARM64 helper prototype, **not a working FEX/Wine engine**. Nothing here is installed in GameBridge, Wine, Steam, or CS2. The parent loader/signing investigation remains a separate prerequisite.

## Provenance and ABI

The verbatim `FEXUnixLib.h` comes from FEX commit `4b652eb91b9535370794cf30248acbcffd733e3e`, [`Source/Windows/UnixLib/FEXUnixLib.h`](https://github.com/FEX-Emu/FEX/blob/4b652eb91b9535370794cf30248acbcffd733e3e/Source/Windows/UnixLib/FEXUnixLib.h). Its SHA-256 is `89d62b3ddca282f191e9107b754f5e70a769b120845ab0403e486dc4d717fb34`.

The Darwin adapter follows the handler order and argument contracts in the matching [`FEXUnixLib.cpp`](https://github.com/FEX-Emu/FEX/blob/4b652eb91b9535370794cf30248acbcffd733e3e/Source/Windows/UnixLib/FEXUnixLib.cpp), SHA-256 `15b1c8ccba37bbe287976e6972e0f27d71c0b076bd9f222fd3c52c7784203eb7`. It is a separately maintained experimental implementation; original investigation source files are untouched. The upstream MIT license is preserved in `FEX-LICENSE`; new files also use MIT. No CrossOver code or binaries are used.

The dylib exports the seven-entry `__wine_unix_call_funcs` table with the pinned structure layouts. Native tests link the produced dylib and call that table. This verifies the helper's native interface only: no Windows ARM64EC caller, Wine Unix-call loader, FEX JIT, graphics bridge, or Steam integration has been tested.

## Implemented and deliberately unsupported behavior

| Handler | Prototype behavior |
| --- | --- |
| `MapFile` | Maps a nonempty, sufficiently large regular file read-only/shared; consumes the Wine-translated duplicated file descriptor on success and failure. Rejects invalid sizes/types rather than allowing a later beyond-EOF fault. Caller unmaps the result. |
| `Madvise` | Explicitly translates Linux values 0–3 to Darwin normal/random/sequential/will-need hints. Linux `MADV_DONTNEED` and all other values return `STATUS_NOT_SUPPORTED`; no accidental numeric pass-through. |
| `GetSHMStatsVMA` | Reserves a process-owned region, maps a shared writable prefix, and grows that prefix only inside the tracked reservation. Data and base address survive growth. Rejects shrinkage, foreign pointers, mismatched maxima, and duplicate initialization. |
| `DeleteSHMStatsFile` | Unlinks only an object created and tracked by this helper, closes its retained descriptor, and leaves caller mappings alive. Missing ownership is an error, not an unconditional success. |
| `SetHardwareTSOControl` | `STATUS_NOT_SUPPORTED` for enable and disable. Does not call restricted APIs or alter thread modes. Symbol presence is insufficient evidence of entitlement or safe restoration. |
| `SetKernelUnalignedAtomicControl` | `STATUS_NOT_SUPPORTED`; Linux's kernel atomic emulation/backpatch interface has no implemented Darwin equivalent here. |
| `SetVMAName` | `STATUS_NOT_SUPPORTED`; Linux anonymous VMA naming has no implemented equivalent here. |

Null arguments to argument-bearing handlers return `STATUS_INVALID_PARAMETER`. System-call failures return an explicit failure, not a successful stub.

## Shared-memory differences and limits

The test Mac uses 16 KiB native pages. Both requested statistics sizes must be exact multiples of the process's `sysconf(_SC_PAGESIZE)` value; otherwise the adapter returns `STATUS_INVALID_PARAMETER`. The test checks rejection during initialization and growth. This avoids exposing a rounded-up writable page past a nominal guard boundary. A future process actually running with 4 KiB pages can use 4 KiB sizes through the same check, but this prototype does not enable or verify that mode. A FEX caller assuming 4 KiB in a normal 16 KiB process will fail explicitly.

On this Mac, a second `ftruncate` of a POSIX shared-memory object fails with `EINVAL`; the lifecycle test confirms this. The adapter therefore creates backing storage at `MaxSize` once and grows the accessible mapped prefix without resizing the backing object. The visible object size differs from upstream Linux's current mapped size. Compatibility with FEX's external statistics readers is **not established**; this design must be reviewed against their header/current-size contract before integration.

Objects use Darwin's leading-slash name `/fex-<pid>-stats` and owner-only mode `0600`. `O_EXCL` avoids truncating an existing object's data. A retained close-on-exec descriptor supports safe growth. Calls are serialized by a process-local mutex. Fork inheritance, arbitrary external unmapping, unexpected process termination cleanup, external name replacement, and concurrent external readers have not been validated; this is not a production lifecycle manager. Callers must delete the object and unmap their reservation; abrupt termination can leave a name, as with the upstream design.

Returning unsupported may require FEX to select a correct slower fallback or fail startup. This adapter does not establish that every caller handles these failures, nor that fallback performance is acceptable.

## Reproduce and evidence

Run from any directory:

```sh
bash /Users/conordart/Documents/Codex/2026-09-06/have-a-look-on-this-mac/GameBridge/EnginePrototype/fex-darwin/build-and-test.sh
```

The script uses the explicit Xcode toolchain and macOS SDK, `-arch arm64`, C++20, and warnings as errors. It builds a dylib plus a dynamically linked native test. Outputs remain under `work/gamebridge-arm64-investigation/fex-darwin/`:

- `FEXUnixLibDarwin.dylib` and `helper-tests`
- `test-result.json`, `sha256.txt`, `exported-symbols.txt`

The execution environment may require permission for process-specific POSIX shared memory: an initial sandboxed run failed `shm_open` with `EPERM`, and the authorized unsandboxed isolated test passed. This is recorded as an environment constraint, not bypassed or reported as a successful sandbox test.

The native test checks file contents, descriptor transfer/failure closure, read-only mapping protection, supported/unsupported advice, ownership collisions, shared-memory data preservation and peer visibility, inaccessible reservation tails, rejected invalid growth, unlink behavior, and descriptor counts over 12 allocation/growth/delete lifecycles. It never launches Wine, Steam, CS2, or an Intel test program and never changes SIP, entitlements, TSO, x18, or system settings.

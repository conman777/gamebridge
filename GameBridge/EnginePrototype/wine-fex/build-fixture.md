# Compile-only combined fixture

`build-fixture.py` defaults to a passive JSON plan. It creates no output and
invokes no compiler in that mode. Explicit compilation uses the existing Zig
cross-compiler; it does not download tools or execute the Windows fixture.

```sh
/usr/bin/python3 GameBridge/EnginePrototype/wine-fex/build-fixture.py
/usr/bin/python3 GameBridge/EnginePrototype/wine-fex/build-fixture.py --build
```

The default output is a fresh
`GameBridge/.build-artifacts/verification/native-combined-fixture` directory.
`--output-dir` can choose another new directory under the workspace's
`GameBridge/.build-artifacts`; existing outputs and symlinked ancestors are
refused. `--compiler` selects another existing standalone `zig` executable with
its adjacent Windows headers. `--timeout` accepts 1–3600 seconds, default 300.

The recipe preserves the old cross-compilation flags, snapshots `integration.c`
and `shaders.h` into its own read-only files, and keeps temporary files, Zig
caches, and compiler module caches inside the output. Parent compiler, loader,
and runtime environment overrides are excluded. Its sole subprocess is the
bounded compiler command, with whole-process-group cancellation and a retained
`build.log`. The old lab fixture, provider, prefixes, and source copies are not
modified.

`build-result.json` records `schema_version: 1`, `fixture: native-combined`,
`build_passed`, source hashes, build-script and compiler identities, selected
Windows-header identities, command/log, and matching before/after input
identities. A passing receipt additionally pins the executable beside it with
`path`, `executable`, `bytes`, `sha256`, and `machine: AMD64`. Passive inspection
requires a bounded regular PE32+ file, valid section ranges, an ordinary AMD64
executable rather than a DLL/ARM64EC image, a file-backed executable entry point,
and the console subsystem. Publication refuses an existing destination.

Successful compilation does not establish runtime acceptance.
`runtime_launched` and `fixture_runtime_verified` remain false, and
`runtime_provider` remains `UNVERIFIED`. Failed or cancelled builds retain their
receipt and diagnostics without a passing executable entry. A packaged-provider
acceptance runner can consume the exact receipt and executable by SHA-256;
execution needs its own explicit action.

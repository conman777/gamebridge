# Isolated native host dependencies

`build-native-host.py` defaults to a passive JSON plan. It does not create an
output directory or execute an SDK query, compiler, or runtime in that mode.

```sh
python3 GameBridge/EnginePrototype/wine-fex/build-native-host.py
python3 GameBridge/EnginePrototype/wine-fex/build-native-host.py --build
```

The explicit build uses the existing SHA-256-pinned GMP 6.3.0, Nettle 4.0,
GnuTLS 3.8.13, and FreeType 2.14.3 archives from
`work/gamebridge-wine-fex/downloads/host`. Its pins, dependency order, library
options, and GnuTLS dependency flags match `build-host-libs.py`; the original
script is never invoked. There are no downloads or system installations.

The default output is `GameBridge/.build-artifacts/native-host-build`, with
private `archives`, `sources`, `build`, `stage/host`, `tools`, `logs`, `tmp`,
and `modules` directories. A build refuses an existing output directory, a
symlinked ancestor, whitespace in the output path, or an output outside the
workspace's `GameBridge/.build-artifacts`. Choose a different `--output-dir`
to retry while preserving a failed snapshot. `--workers` accepts 1 through 8.
The original lab and its redirected workspace paths remain read-only.

Compilation, preprocessing, assembly through the compiler, and linking receive
explicit ARM64, selected macOS SDK, and macOS 14.0 deployment flags. Compiler
wrappers preserve those flags in generated libtool commands. Inherited compiler,
loader, runtime, and make overrides are excluded; temporary files and module
caches stay in the private output. Normal configure compiler feature checks may
execute their own small native test programs. The builder never executes Wine,
Steam, games, finished host products, or runtime acceptance probes.

The controlled configure environment seeds libtool's documented conservative
BSD command-length fallback of 65536 bytes. A denied `sysctl kern.argmax` query
otherwise leaves some libtool versions with an empty limit and faulty repeated
partial links. This changes no source files or deployment metadata.

Every external build or inspection command uses `run_bounded` with a timeout,
whole-process-group cleanup, and a dedicated log. SIGINT or SIGTERM cancels the
owned command group and preserves `build-state.json` with its failed or
cancelled phase. A successful receipt requires all expected products and Nettle's
additional `libnettle`, checks every staged dylib and confines its aliases, and
records `lipo`/`otool` evidence for ARM64, macOS 14.0, install identities, and
dependencies restricted to the private stage or Apple system libraries.

`complete: true` and `deploymentVerified: true` establish this local build and
static deployment evidence. Runtime acceptance and the full provider's source
closure remain unverified. The native provider builder can consume the verified
`stage/host` using its explicit host-stage input; packaging still has to relocate
the absolute install identities and verify the final dependency closure.

# Native provider source materials and release gates

This inventory concerns the isolated Wine/FEX/DXMT provider build and its host
libraries. It is artifact evidence, not a claim of legally complete compliance.
The original development source trees remain read-only. No runtime, Steam, game,
GUI, account data, downloads, installation or publication is involved.

## Evidence and scope

| Section | Status | Evidence and remaining boundary |
| --- | --- | --- |
| S1 Wine/FEX/DXMT preferred sources and patches | CAPTURED | Final isolated patched inputs are captured with complete source-file hashes; historical recorded commits alone do not prove the modified tree. |
| S2 LLVM15 source | INSPECTED | `work/gamebridge-metal-lab/sources/llvm-project-15.0.7` contains `llvm/` and `cmake/`, plus LLVM licenses. This is the source used by the historical LLVM15 build receipt; it is not the full LLVM monorepo. |
| S3 Host source archives | VERIFIED | All four archives match the hashes pinned in `EnginePrototype/wine-fex/build-host-libs.py`. Required selected license files were inspected directly in those archives. These are repository-pin checks, without an independent current upstream signature check. |
| S4 Embedded dependencies and notices | PARTIALLY VERIFIED | Top-level and selected embedded license/source headers were inspected; complete final enabled static/dlopen dependency closure is still required. |
| S5 Corresponding compiler-runtime source | BLOCKED | The llvm-mingw prebuilt toolchain has notices and a pinned binary archive, but exact matching LLVM23/compiler-rt/libc++/libc++abi/libunwind and MinGW source/build inventory is not locally established. |
| S6 Final provider/source binding | VERIFIED FILE BINDING | Final native, rebuilt-host and provider receipt hashes, all captured files and the actual native archive SHA256 verify. Runtime behavior, complete source closure and distribution permission remain unverified. |

The local materials recipe always records `sourceClosureEstablished: false` and
`publicReleaseReady: false`. A missing release artifact prevents declaring that
section complete; it does not prevent independent local coding/build work.

The final local [materials inventory](../.build-artifacts/native-provider-source-materials/source-materials.json)
contains 75,307 captured files, including 75,164 preferred source files, and binds
the clean provider archive SHA256
`450a94f7ada0cb25ab8e09c64fdeaaa7f36669050760a5cbea144eccf472a3ab`.
Its manifest SHA256 is
`f83f206b9dbbde29fd5f198e78812d7f7167c77e3154661d3a341690987d2539`.
The capture note records later recipe inspection/status changes; this evidence
does not claim a bit-reproducible execution of every captured recipe version.

## Available sources and license evidence

| Material | Inspected evidence | Materials to retain |
| --- | --- | --- |
| Wine11.18 | `sources/wine-11.18/LICENSE:4` says LGPL2.1 or later; `COPYING.LIB` is the full text. `NOTICES.md` and `libs/*` contain extensive imports. | Complete actual patched Wine source, AUTHORS, LICENSE/COPYING.LIB, NOTICES.md, vendored licenses/headers, current recipe and patches. Historical `wine-source-manifest.json` records base commit `7b3fff76fa5178f6ce0141b2c776afa2a822f101`; current contents are modified. |
| FEX | Top LICENSE and FEXCore/LICENSE are MIT. Windows Wine-import headers begin with LGPL2.1+ SPDX notices. SoftFloat3e has full BSD3 text inline; musl imports carry MIT notices; range-v3 retains multiple inherited notices. ARM64EC links compiler-selected runtimes statically. | Entire actual FEX source, populated enabled submodules, every license file and relevant inline headers. Historical source-manifest records base `177542e673b1f7d2179307c176ac8dd696784bed` and six submodule revisions; it is not a current pristine-tree claim. |
| DXMT | Core LICENSE is MIT; DXBCParser has Microsoft MIT attribution. `include/tl/generator.hpp:8` references CC0; `src/util/util_svector.hpp:2` identifies dxbc-spirv MIT. `src/util/dxvk.LICENSE` contains the full derived DXVK zlib/libpng notice. DirectX COPYING refers to runtime/LGPL notices. | Actual patched source and all these notices/header attributions. The inspected source's `meson.build:1` declares `v0.1`; do not derive an upstream release version from historical prototype labels. |
| LLVM15.0.7 core | `llvm/LICENSE.TXT` is Apache2 with LLVM exceptions; additional files cover BLAKE3 and imported test/support components. DXMT airconv statically lists LLVM libraries. | Available `llvm/` and `cmake/` preferred sources, complete license files, exact LLVM build configuration and final linking inventory. Other LLVM15 projects are absent from this local tree. |
| GnuTLS3.8.13 | `README.md:183` separates LGPL2.1+ main libraries from GPL3+ tools and GFDL docs; `:199` notes GMP/Nettle's LGPL3+/GPL2+ alternatives. Included minitasn1/unistring and other imports retain their own headers/notices. | Full original archive, COPYING/COPYING.LESSERv2, README licensing section, embedded notices and actual build recipe/flags. Current host recipe disables tools/docs and uses included libtasn1/unistring. |
| GMP6.3.0 / Nettle4.0 | GMP README and Nettle `nettle.texinfo:193` identify LGPL3+ or GPL2+ alternatives. Individual files can differ. | Full archives, all COPYING files and source headers, flags, modifications and rebuilt-host receipt. |
| FreeType2.14.3 | Archive LICENSE.TXT requires choosing FTL or GPL2+; FTL carries documentation credit requirements. BDF/PCF, zlib/HarfBuzz imports have additional notices. | Full archive, LICENSE.TXT, docs/FTL.TXT and GPLv2.TXT, relevant imported headers/notices, flags and rebuilt-host receipt. Extracted source is not required to establish archive availability. |
| llvm-mingw20260908 | Binary archive/toolchain manifest and LLVM LICENSE.TXT are present. `aarch64-w64-mingw32/share/mingw32/COPYING*` contains runtime notices and header exceptions. | Exact runtime notices, toolchain/binary hashes and source/build provenance. A prebuilt compiler archive is not corresponding source for the statically linked runtime libraries. |
| Full CC0 text | `llvm/lib/Support/BLAKE3/LICENSE:8` explicitly identifies CC0 1.0 Universal and contains the full text followed by Apache2. GnuTLS's pinned source archive additionally contains `lib/extras/licenses/CC0`. | The BLAKE3 license is already captured/shipped at `Notices/llvm15/llvm/lib/Support/BLAKE3/LICENSE` (18,691 bytes, SHA256 `6a94bedb8b707ed97f6e310d0d015ab14e0683ffa0a612b02958581b9cc9fc0e`). Preserve that exact file; no provider/package byte change is needed. |

The host recipe enables macOS system zlib/bzip2 for FreeType and disables
PNG/HarfBuzz/Brotli, while GnuTLS disables p11-kit/idn/brotli/zstd/TPM features.
The final build configuration and dependency inspection must establish which
choices actually apply to the resulting provider. Empty unused FEX submodules
and DXMT nvapi (default disabled) are not automatically runtime dependencies.

FEX's source AGENTS.md prohibits AI-generated upstream contributions. This
materials helper does not edit vendor sources or submit upstream changes.
Public contribution and owner licensing decisions remain separate tasks.

## Offline capture recipe

Run from `GameBridge/`, after final native/host build inputs and receipts are
stable. Default inspection reads only the explicitly scoped source trees,
license-bearing files, host archives and supplied receipts; it writes nothing.

```sh
python3 Release/prepare_native_sources.py \
  --lab ../work/gamebridge-wine-fex \
  --build-root .build-artifacts/native-provider-build \
  --llvm-source ../work/gamebridge-metal-lab/sources/llvm-project-15.0.7
```

Add `--prepare --output .build-artifacts/native-source-materials-CANDIDATE` to
write a **new** local folder. It contains verified original host source archives,
available license/notice files, full notice-bearing inline source files,
repository recipes/candidate patches and historical patches. The latter overlap
and are evidence of prior edits, not a patch series to apply cumulatively.
Historical recipes can refer to former development/cache paths; retain them as
provenance and use the current isolated builder for new local build work.
The prebuilt compiler archive is hash-checked when present and recorded as a
binary archive, never copied or labeled as corresponding source.

Add `--snapshot-sources` to include actual Wine/FEX/DXMT and supplied LLVM15
preferred source trees. Source file links are dereferenced only within each
tree; directory/external links are refused. VCS metadata, known compiler build
outputs/caches and executable binary fixtures are excluded. Other source files,
configure/build inputs, copyright headers and binary source assets are retained.
These exclusions are disclosed; the helper does not claim a self-contained
reproducible full toolchain or complete corresponding source.

Bind final receipts with repeatable `--receipt FINAL.json` and additional build
recipes with `--recipe SCRIPT.py`. Use the final native build receipt, the new
rebuilt-host receipt and final provider/package receipt paths selected by the
builder; output names may change. Their exact original SHA256 values are saved.
Copied receipt derivatives redact environment/credential fields and machine
paths, and explicitly retain the original hash. This binds the captured materials
to concrete evidence without putting private development paths in the source
materials. Check the original receipt against that hash during local review.
Add `--provider-archive FINAL.tar.gz` to hash the actual binary archive and bind
it to a supplied package receipt's `archive_sha256`/`archiveSHA256`, without
copying that binary archive into preferred source materials. The archive is
checked again before source capture promotion. `--recipe-note TEXT` records
differences between captured recipe versions and the executed build: later
inspection/status changes do not establish bit-reproducible build execution.
Additional `--recipe` inputs may include current build guides and support files.

Every captured file is listed with SHA256 and size in `source-materials.json`.
Each scoped source tree has a digest of its exact source file set/content hashes.
Those sets/hashes are compared again before promotion, so changing already
copied files or adding/removing source files causes capture failure. Pinned host
archive hashes are rechecked on staged copies before reading notice members.
Receipts changing during capture cause failure too. Output/source overlaps,
including redirected source roots, and existing output directories are
refused before copying. The recipe never replaces any source/build/package.

## Remaining distribution work

Acquire or establish the exact matching compiler-runtime preferred source/build
inventory and all enabled dependencies. Full CC0 1.0 text is already available
in the captured/shipped BLAKE3 license, superseding the initial conservative
missing-text claim. The sealed earlier notice-input report retains its original
bytes/hash as build evidence; this corrected inventory is the current finding.
Preserve complete attribution/license texts and mark
modifications. Decide the available license alternatives and app/provider
license policy with the owner. Establish the appropriate complete source,
relinking and installation-information route against the actual linked package.
Hashes or included top-level licenses do not establish that those obligations
have been met. Final signing, native acceptance and public distribution require
their separate evidence and authorization.

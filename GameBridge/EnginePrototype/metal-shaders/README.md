# Native DXBC to Metal proof

This directory contains a small, independent ARM64 proof of the shader path
needed by a D3D11-to-Metal bridge. `triangle.hlsl` is a local copy of the
upstream DXMT v0.80 file `tests/dx11/shaders.hlsl`; the fixture itself is
authored in that upstream test source. It is compiled to real SM5 DXBC with a
native ARM64 build of the local `vkd3d-shader` compiler, translated by the native ARM64 DXMT
`airconv` tool, loaded by Metal with `newLibraryWithData:`, and exercised by a
real render pipeline and GPU readback in `metal_proof.mm`.

The proof result on the Apple M5 host was:

```text
device=Apple M5
center_rgba=63,125,67,255
render_readback=pass
```

The DXBC and metallib outputs, executable hashes, and reproducible command
list are in `work/gamebridge-pe-lab/metal-shaders/results/`. The first run in
the restricted shell returned no Metal device; the same binary then passed
when run with GPU access. That is an execution-environment limitation, not a
translation failure.

`metal_bridge.h` and `metal_bridge.mm` add an in-process C ABI. The bridge
accepts raw vertex and pixel DXBC, calls DXMT's `SM50Initialize` and
`SM50Compile` directly, loads the returned metallib bytes into Metal, builds a
bounded RGBA8 pipeline, and exposes one triangle-list draw with timeout-bounded
readback. `metal_bridge_test.cpp` covers malformed DXBC, invalid vertex layout,
background, interpolated center, and red/blue interior pixels. Its native link
requires the ARM64 DXMT `libairconv.a`, ARM64 DXBC parser archive, and LLVM
archives recorded in the build command log. These archives are native build inputs. The persistent bridge is now integrated
into the experimental WIE D3D11 provider; see `../pe64/GRAPHICS.md` for the
14 passing guest controls and precise limits.

This is a shader and GPU-path proof only. It does not establish CS2 startup,
D3D11 feature-level coverage, resource binding compatibility for arbitrary
game shaders, frame pacing, or a complete WIE integration. The vkd3d-shader
code is used only as a native build-time HLSL fixture compiler; no Wine runtime,
CrossOver, VM, Rosetta, Steam, or game data is used.

DXMT's MIT notice, DXVK notice, and vkd3d-shader's LGPL notice are retained in
this directory. See `results/SHA256SUMS` and `results/commands.txt` for hashes
and exact commands.

# Experimental D3D11 → native Metal bridge

The independent ARM64 WIE runtime now executes an authored Windows PE64 shader-driven draw through D3D11 COM calls, native DXMT DXBC translation and Metal on Apple M5. This is a bounded offscreen implementation, not evidence that CS2 starts or that D3D11 feature level 11_0 is complete.

## Verified current behavior

`work/gamebridge-pe-lab/results/20260914T173653.213037Z/probes.json` records **14/14 graphics controls passing**, seven on each of the JIT and iced execution paths. The harness snapshots and hashes both the engine and its native Metal dylib.

- Real GPU clear, copy, staging Map/readback and Unmap; two colors detect stale results.
- Vertex/pixel shader creation from DXBC, matching input layout, persistent vertex buffer and triangle-list Draw. The guest sets a full-target viewport, then reads background, center and asymmetric red/blue interpolation pixels from a 64×64 target.
- Texture descriptions, COM identity, device/resource ownership, duplicate-map rejection and remapping.
- Real DLL export isolation with the provider enabled and disabled.
- Provider disabled by default; an unbound Draw explicitly stops and never reaches the false-success marker.

The native bridge also tests malformed DXBC and invalid input layout rejection. GPU access is required: the restricted shell exposes no adapter, while the same authorized native binary selects Apple M5. No Apple account, provisioning, Wine, CrossOver, Rosetta or VM is used by this runtime.

## Implemented boundary

The provider remains behind `WIE_D3D11_EXPERIMENTAL=1`. It uses persistent native Metal context, textures, buffers, shaders and pipelines; DXBC translation occurs in process. Staging Map is the explicit CPU readback boundary.

Textures support RGBA8 UNORM, one mip/array element/sample, dimensions 1–1024, default render-target or read-only staging usage. Four devices, 128 objects and 64 MiB logical texture storage bound this prototype. These are software limits, not M5 hardware limits. Shader/resource/state/swapchain support remains incomplete.

Draw supports one tightly packed vertex stream, triangle-list topology and an explicit viewport matching the entire render target. Nonzero vertex-buffer byte offsets, mismatched stride, partial/shifted/depth-remapped viewports and missing bindings fail explicitly. Input layouts read the supplied DXBC signature. Bound render targets retain their underlying texture. Native indirect vertex buffers declare Metal residency.

GPU submissions currently wait synchronously with bounded waits. This favors observable correctness; it is not a frame-pacing or throughput result. No CS2 FPS, fullscreen or online-play claim follows from these tests.

## Build and packaging

Build `../metal-shaders/build_native_bridge.sh` before `build-engine.py`. The engine builder sets `GAMEBRIDGE_METAL_BRIDGE_DIR` and links with an executable-relative runtime search path. The native dylib has install name `@rpath/libgamebridge_metal.dylib` and is copied beside each diagnostic engine. `package-window.py` now also copies/signs it into the app and records final hashes, but a new GUI package has not yet been executed.

Independent review corrected COM method slots, void-call error propagation, ignored Draw arguments, stride binding order, viewport handling, resource retention, DXBC signature validation, native exception cleanup and dependency packaging. The original wgpu texture milestone remains archived at `results/d3d11-metal/`; its metadata describes the earlier implementation and must not be cited as the current binary's validation.

## Next actual-game work

See `CS2-STARTUP.md`. CS2 has not reached its game interface through this independent runtime. Complete rendering/state/resource support and DXGI presentation remain necessary, alongside the actual executable's current CPU/WinAPI/loader requirements. Earlier Wine-based gameplay is separate evidence.

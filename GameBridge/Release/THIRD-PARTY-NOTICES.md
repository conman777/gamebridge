# GameBridge dependency notices

This application package contains GameBridge's GUI, diagnostic CLI, original
generated icon and metadata. Wine, FEX, DXMT, Steam and game binaries are not
bundled. Apple system frameworks and Swift libraries supplied by macOS remain
system dependencies.

The accompanying `distribution-inventory.json` records separately acquired and
experimental runtime components and their pinned source references where known.
Included notice copies acknowledge the inspected Wine, DXMT, DXVK, FEX and VKD3D
sources. The full LGPL 2.1 text is copied from the pinned Wine source's
`COPYING.LIB`; VKD3D's `COPYING` file is its project notice. These copies are
not a declaration that an independently assembled runtime is ready to distribute.

Before distributing a runtime, bind each shipped binary to its exact source
revision, dependency versions, build settings and patches. Include all applicable
full notices/licenses, corresponding source and modifications, and any required
relinking material. Compiler-linked library code and bundled/included dependencies
must be part of that inventory. Do not label the inventory complete until those
artifacts have been inspected and packaged.

The application's own license has not been selected. `NOASSERTION` in the
inventory records that missing decision; it does not grant distribution rights.
Public release readiness is therefore false. This is a development candidate.

GameBridge is independent of Valve, Wine, FEX and the graphics projects. No game
artwork, game binaries, Steam account data or authentication material is included.

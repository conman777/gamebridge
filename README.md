# GameBridge

GameBridge is an experimental macOS game library and launcher written in SwiftUI. The app source, tests, engine prototypes, and development notes are in [`GameBridge/`](GameBridge/). See the [app README](GameBridge/README.md) for current behavior, requirements, and build instructions.

To build the app on a Mac with Xcode:

```sh
cd GameBridge
bash build.sh
```

Local builds, game data, toolchains, logs, and machine-specific verification records are excluded from this repository. A clone does not include the prepared development runtime or installed games.

The native ARM64 engine remains experimental and has not made CS2 playable. Its status is in the [engine report](GameBridge/EnginePrototype/wine-fex/README.md).

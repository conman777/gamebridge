# Contributing to GameBridge

Contributions, bug reports, and game compatibility reports are welcome!

## Prerequisites
- Apple Silicon Mac (M1 / M2 / M3 / M4 / M5)
- macOS 14+ with Xcode / Swift toolchain installed

## Building & Testing

```sh
cd GameBridge

# Run the full Swift test suite (Core + UI model tests)
swift test --scratch-path /tmp/gamebridge-swift-build

# Build the release macOS app bundle
bash build.sh
```

## Reporting Game Compatibility
When opening an issue or PR for a Windows game, please include:
- **Game title & Steam AppID**
- **Mac model & macOS version** (e.g., M4 Pro, macOS 15.4)
- **Graphics API used** (DirectX 11, DirectX 12, Vulkan)
- **Observed FPS / stability / any required launch arguments**

## Ground Rules
- Never commit Steam credentials (`config/`, `userdata/`, `ssfn*`), copyrighted game files, or machine-specific local paths.
- Keep PRs focused and include unit tests in `GameBridge/Tests/` for runtime or model changes.

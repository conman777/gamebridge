# GameBridge

GameBridge is a native macOS SwiftUI game library and launcher that runs **64-bit Windows Steam games natively on Apple Silicon** using **ARM64 Wine + FEX-Emu + DXMT + VKD3D-Proton + KosmicKrisp** — no Rosetta required.

- **Download Alpha:** [Releases (`v0.3.0-alpha.1`)](https://github.com/conman777/gamebridge/releases/tag/v0.3.0-alpha.1)
- **App source, tests, and packaging:** [`GameBridge/`](GameBridge/)

![GameBridge Library UI](docs/assets/gamebridge-ui.jpg)

## Verified Gameplay (Apple M5, `2294×1490` Direct)

| Game | Graphics Path | Status | Results |
|---|---|---|---|
| **Counter-Strike 2** | DirectX 11 → DXMT → Metal | Verified | **96–114 FPS** local Dust II; **79–82 FPS** official Valve VAC Deathmatch (Mirage, 5 ms ping) |
| **Path of Exile 2** | DirectX 12 → VKD3D-Proton → KosmicKrisp → Metal 4 | Verified | Playable in-zone combat & town exploration with MetalFX upscaling & frame generation |

![Counter-Strike 2 Dust II — 113.72 FPS](docs/assets/cs2-dust2.jpg)

## How It Works

1. Open **GameBridge.app** and click **Install Steam**.
2. GameBridge prepares the native ARM64 Wine/FEX/DXMT/VKD3D prefix and installs the genuine Windows Steam client.
3. Sign into Steam and install **any** Windows game — GameBridge automatically discovers installed games and their Steam artwork.
4. Click **Play** directly from your Library.

## Build from Source

Requires macOS on Apple Silicon with Xcode command-line tools:

```sh
cd GameBridge
bash build.sh
```

Run the Swift test suite:

```sh
cd GameBridge
swift test --scratch-path /tmp/gamebridge-swift-build
```

Local prefixes, game files, toolchains, logs, and user credentials are never committed to this repository.

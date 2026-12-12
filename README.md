<div align="center">

# GameBridge

**Play 64-bit Windows Steam games natively on Apple Silicon — no Rosetta required.**

[![Platform](https://img.shields.io/badge/macOS-Apple%20Silicon%20(M1%E2%80%93M5)-111111?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/conman777/gamebridge/releases)
[![Release](https://img.shields.io/badge/Alpha-v0.3.0--alpha.1-c5f35b?style=for-the-badge&labelColor=141818)](https://github.com/conman777/gamebridge/releases/tag/v0.3.0-alpha.1)
[![Swift](https://img.shields.io/badge/SwiftUI-macOS%20App-F05138?style=for-the-badge&logo=swift&logoColor=white)](GameBridge/)
[![License](https://img.shields.io/badge/License-MIT-blue?style=for-the-badge)](LICENSE)

[**Download Alpha (v0.3.0-alpha.1)**](https://github.com/conman777/gamebridge/releases/tag/v0.3.0-alpha.1) · [**Verified Games**](#verified-gameplay) · [**How It Works**](#architecture) · [**Quickstart**](#quickstart) · [**Build from Source**](#build-from-source)

**Experimental · optional test build**

[**Download GameBridge Experimental for Apple Silicon (ZIP, 1.7 MB)**](https://github.com/conman777/gamebridge/releases/download/v0.3.1-experimental.1/GameBridge-0.3.1-experimental.1-arm64.zip) · [Setup, checksum and feedback](https://github.com/conman777/gamebridge/releases/tag/v0.3.1-experimental.1)

Requires macOS 14 or newer. Choose **Install engine (516 MB)** on first launch. This app uses a separate library by default. It is ad-hoc signed and has no Apple notarization. Gameplay reports below cover earlier builds.

</div>

---

GameBridge is an open-source, native macOS SwiftUI launcher powered by a self-contained **ARM64 Wine + FEX-Emu + DXMT + VKD3D-Proton + KosmicKrisp** engine. Use Windows Steam to install games from your library. Compatibility and performance vary by game, engine and Mac.

[Windows compatibility work in progress](GameBridge/COMPATIBILITY.md) covers the experimental changes and the game-free validation plan. The [competitor review](GameBridge/COMPETITOR-RESEARCH.md) explains the priorities. The gameplay reports below describe earlier builds.

![GameBridge Library UI](docs/assets/gamebridge-ui.jpg)

---

## Verified Gameplay

Measured live on **Apple M5 (`2294×1490` Direct)** with Metal HUD — zero Rosetta, zero mocks.

| Game | Graphics Stack | Online / Anti-Cheat | Status | Observed Performance (M5) |
|---|---|---|---|---|
| **Counter-Strike 2** | DirectX 11 → DXMT → Metal | Official Valve VAC Matchmaking | **Verified** | **96–114 FPS** local Dust II · **79–82 FPS** (5 ms ping) official Valve Deathmatch |
| **Path of Exile 2** | DirectX 12 → VKD3D-Proton → KosmicKrisp → Metal 4 | Online | **Verified** | Playable in-zone combat & town exploration with MetalFX upscaling & frame gen |

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/cs2-dust2.jpg" alt="Counter-Strike 2 Dust II 113.72 FPS" />
      <br />
      <sub><b>Counter-Strike 2 (Dust II)</b> — 113.7 FPS, 10.35 ms GPU, 8.79 ms frame interval</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/cs2-online.jpg" alt="Counter-Strike 2 Official Valve Deathmatch Mirage 82.34 FPS" />
      <br />
      <sub><b>Official Valve VAC Deathmatch (Mirage)</b> — 82.3 FPS, 5 ms ping, 13-player server</sub>
    </td>
  </tr>
</table>

---

## Clean, Minimalist macOS UI

No cluttered developer tabs, no manual Wine prefixes, and no Homebrew setup. GameBridge auto-discovers every game you install in Steam along with its Steam artwork.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/gamebridge-welcome.jpg" alt="GameBridge First-Run Welcome Screen" />
      <br />
      <sub><b>First-run welcome</b> — one click to install genuine Windows Steam</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/gamebridge-settings.jpg" alt="GameBridge Settings" />
      <br />
      <sub><b>Settings</b> — external Steam libraries, diagnostics export, and collapsed Advanced controls</sub>
    </td>
  </tr>
</table>

---

## Quickstart

These steps cover the original alpha. For the separate test app, follow the [experimental setup instructions](https://github.com/conman777/gamebridge/releases/tag/v0.3.1-experimental.1).

### Requirements
- **Mac:** Apple Silicon (`M1` / `M2` / `M3` / `M4` / `M5`)
- **macOS:** macOS 14+ for DirectX 11 games (Counter-Strike 2); macOS 27.2 for DirectX 12 / KosmicKrisp titles (Path of Exile 2)
- **Disk space:** ~80+ GB free for Steam + games

### Install (4 Steps)
1. Download **`GameBridge-0.3.0-alpha.1-arm64.zip`** from [**Releases**](https://github.com/conman777/gamebridge/releases/tag/v0.3.0-alpha.1) and drag **`GameBridge.app`** into **Applications**.
2. The alpha is ad-hoc signed and has no Apple notarization. If macOS blocks it, review [Apple’s safety guidance](https://support.apple.com/en-us/102445) and stop if unsure.
3. Open **GameBridge**, click **Install Steam**, and sign in with your own Steam account.
4. Download **Counter-Strike 2**, **Path of Exile 2**, or any Windows Steam game — it appears in your GameBridge Library automatically.

> **Privacy:** Steam sign-in, cloud saves, downloads, and game ownership stay entirely inside the official Windows Steam client. GameBridge never collects or stores your Steam credentials.

---

## Architecture

```mermaid
flowchart LR
    UI["GameBridge.app (SwiftUI)"] --> Steam["Windows Steam Client"]
    Steam --> Wine["ARM64 Wine 11.18 + FEX-Emu (WoW64 / ARM64EC)"]
    Wine --> DX11["DirectX 10/11 → DXMT"]
    Wine --> DX12["DirectX 12 → VKD3D-Proton → KosmicKrisp"]
    DX11 --> Metal["Apple Metal / MetalFX"]
    DX12 --> Metal
```

- **Pure ARM64 Translation:** Wine 11.18 + FEX-Emu runs 64-bit and 32-bit x86 Windows games without Rosetta 2.
- **DirectX 10/11 → Metal:** Powered by DXMT (`d3d11.dll`, `dxgi.dll`, `d3d10core.dll`, `winemetal`).
- **DirectX 12 / Vulkan → Metal:** Powered by VKD3D-Proton + KosmicKrisp with MetalFX upscaling and frame generation.
- **Built-in Compatibility Fixes:** Automatic Source 2 thread capping (`-threads 3`), ARM64 AFP for Steam Audio (`phonon.dll`), automated `CommonRedist` / `installscript.vdf` handling for VAC Trusted Mode, and VKD3D extension tuning for PoE2.

---

## Roadmap

- [x] Native ARM64 Wine + FEX + DXMT + VKD3D + KosmicKrisp bundled engine
- [x] Counter-Strike 2 verified (local + official Valve VAC matchmaking)
- [x] Path of Exile 2 verified (DX12 + MetalFX)
- [x] Minimalist macOS SwiftUI Library + auto-discovery + Steam artwork
- [ ] Universal `installscript.vdf` & VC++/DirectX baseline prefix prep for arbitrary Steam games
- [ ] Data-driven JSON game-fixes database + per-game Compatibility Mode toggle
- [ ] Lower KosmicKrisp macOS deployment target (macOS 15+) + DirectX 9 (`d3d9.dll`) support
- [ ] Apple Developer ID signing & notarization (zero Gatekeeper prompts)
- [ ] Standalone `.exe` & additional launcher support (Battle.net, GOG, Epic)

---

## Build from Source

Requires an Apple Silicon Mac with Xcode command-line tools:

```sh
git clone https://github.com/conman777/gamebridge.git
cd gamebridge/GameBridge

# Run unit tests
swift test --scratch-path /tmp/gamebridge-swift-build

# Build GameBridge.app
bash build.sh
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines on testing and submitting game compatibility reports.

---

## Credits & Licenses

GameBridge is licensed under the [MIT License](LICENSE). It builds on the incredible open-source work of:
- [Wine](https://www.winehq.org/) · [FEX-Emu](https://fex-emu.com/) · [DXMT](https://github.com/3Shain/dxmt) · [VKD3D-Proton](https://github.com/HansKristian-Work/vkd3d-proton) · [Mesa / KosmicKrisp](https://www.mesa3d.org/)

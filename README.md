<div align="center">

# GameBridge

**Run Windows games and installers on Apple silicon with Wine, FEX or Rosetta, and Metal.**

[![Platform](https://img.shields.io/badge/macOS-Apple%20Silicon%20(M1%E2%80%93M5)-111111?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/conman777/gamebridge/releases)
[![Release](https://img.shields.io/badge/Alpha-v0.3.0--alpha.1-c5f35b?style=for-the-badge&labelColor=141818)](https://github.com/conman777/gamebridge/releases/tag/v0.3.0-alpha.1)
[![Swift](https://img.shields.io/badge/SwiftUI-macOS%20App-F05138?style=for-the-badge&logo=swift&logoColor=white)](GameBridge/)
[![License](https://img.shields.io/badge/License-MIT-blue?style=for-the-badge)](LICENSE)

[**Download Alpha (v0.3.0-alpha.1)**](https://github.com/conman777/gamebridge/releases/tag/v0.3.0-alpha.1) · [**Verified Games**](#verified-gameplay) · [**How It Works**](#architecture) · [**Quickstart**](#quickstart) · [**Build from Source**](#build-from-source)

**Experimental · optional test build**

[**Download GameBridge Experimental for Apple silicon**](https://github.com/conman777/gamebridge/releases/download/v0.3.1-experimental.2/GameBridge-0.3.1-experimental.2-arm64.zip) · [Setup and checksum](https://github.com/conman777/gamebridge/releases/tag/v0.3.1-experimental.2) · [Choose an engine](GameBridge/COMPATIBILITY.md#choosing-an-engine)

Choose **Install engine**, then **Settings → Run engine check**. No Steam account or game is needed for the check. This separate application is ad-hoc signed and has no Apple notarization. The M5 gameplay reports below cover earlier builds.

</div>

---

GameBridge is a SwiftUI launcher for Windows Steam, standalone executables and supported local store manifests. The FEX engines run 64-bit Windows code without Rosetta. The optional Rosetta engine handles 32-bit programs. Compatibility varies with the game, graphics API, macOS version and GPU.

[Windows compatibility](GameBridge/COMPATIBILITY.md) covers the engine checks, limitations and Path of Exile 2 file reuse. The [competitor review](GameBridge/COMPETITOR-RESEARCH.md) explains the priorities.

![GameBridge Library UI](docs/assets/gamebridge-ui.jpg)

---

## Verified Gameplay

Historical results from the original ARM64 engine on **Apple M5 (`2294×1490` Direct)**. Performance on the new engines has not been measured.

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

GameBridge reads local Steam libraries to discover installed games. The images below show the original alpha.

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

For the newer experimental app, follow the [experimental setup instructions](GameBridge/COMPATIBILITY.md#first-run-without-a-game).

### Original alpha

1. Check your Mac first. The binaries bundled in the original alpha target **macOS 27.2 or later** on Apple silicon. An earlier manifest incorrectly said macOS 14. On earlier systems choose the experimental build and a compatible engine.
2. Download [the original alpha](https://github.com/conman777/gamebridge/releases/tag/v0.3.0-alpha.1), unzip and move **GameBridge.app** to Applications. This app is ad-hoc signed and has no Apple notarization. Review [Apple’s safety guidance](https://support.apple.com/en-us/102445) if macOS blocks it.
3. Choose **Install Steam**, sign in with your account and install the Windows build of a game. Confirm the download size and available space in Steam.

## Architecture

Wine implements the Windows calls a game uses. CPU translation and graphics translation are separate jobs. The FEX engines use ARM64 Wine for x86-64 Windows programs. The Rosetta engine uses Intel Wine with WoW64 for 32-bit and 64-bit programs.

- **DirectDraw 2D** uses software rendering for older 2D games. Select it manually because it disables 3D.
- **WineD3D** targets DirectX 8 and 9 through Vulkan and Metal on the experimental Rosetta engine. Windowed drawing still needs testing on physical Macs.
- **DXMT** translates DirectX 10 and 11 to Metal.
- **Mullion** translates DirectX 10 through 12 to Metal. DirectX 12 requires a 64-bit program and additional GPU features.
- **Original alpha** uses DXMT for DirectX 10 and 11, with VKD3D-Proton and KosmicKrisp for DirectX 12.
- **Game profiles** hold launch preferences and reversible game-specific settings. Store clients manage downloads and publisher installation steps. Multiplayer eligibility depends on the publisher.

## Remaining work

- Test launchers, gameplay, input, audio, intro video, saves and repeated frame times on physical Macs.
- Validate DirectX 12 rendering on a GPU supporting Metal residency sets.
- Verify older games and their 32-bit installers independently.
- Complete Developer ID signing and notarization before a stable release.

## Build from Source

Use an Apple silicon Mac with the Xcode command-line tools. The following builds the development launcher. The [experimental packaging workflow](.github/workflows/compatibility.yml) separately builds the Wine host, compiles the Windows checks and assembles the experimental archive.

```sh
git clone --branch development/windows-compatibility https://github.com/conman777/gamebridge.git
cd gamebridge/GameBridge

# Run unit tests
swift test --scratch-path /tmp/gamebridge-swift-build

# Build GameBridge.app
bash build.sh
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines on testing and submitting game compatibility reports.

---

## Credits & Licenses

GameBridge is licensed under the [MIT License](LICENSE). The following upstream projects have their own licenses.
- [Wine](https://www.winehq.org/) · [FEX-Emu](https://fex-emu.com/) · [DXMT](https://github.com/3Shain/dxmt) · [Mullion](https://github.com/dttdrv/mullion) · [VKD3D-Proton](https://github.com/HansKristian-Work/vkd3d-proton) · [Mesa / KosmicKrisp](https://www.mesa3d.org/) · [MetalVulkan](https://github.com/metalsharp/MetalVulkan) · [Zstandard](https://github.com/meta/zstd)

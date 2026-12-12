# Windows games on Mac | Compatibility research

Reviewed 12 December 2026. This is a comparison of published designs and GameBridge source code. It contains no new measurements. An advertised graphics API, a store listing and a game reaching playable content are different kinds of evidence.

## What to build first

A Windows installer, its launcher and the game often need the same registry and libraries. Different editions of one title can also use different launchers. Fix those two gaps before expanding the catalogue. Keep the native ARM64 Wine/FEX path as the primary engine and make every title-specific workaround reversible.

## Commercial products and services

| Product | Documented design | Implication for GameBridge |
| --- | --- | --- |
| [CrossOver Mac](https://support.codeweavers.com/en_US/crossover-mac-user-guide) | A bottle groups programs, settings and a Windows drive. Users can run extra executables in it. Auto graphics uses a proprietary per-game database, with other backends selectable by the user. CodeWeavers also [publishes its open-source components](https://www.codeweavers.com/crossover/source). | Persist shortcuts independently of their Wine environment. Show why a renderer was chosen, allow an override and let users disable a recipe. Maintain our own rules based on reproducible results. |
| [Parallels Desktop](https://kb.parallels.com/en/122485) | Uses a Windows VM. Its gaming guide lists DirectX through 11.1, OpenGL through 4.3 and anti-cheat limitations. | A useful independent comparison for older titles and launcher installers. A VM cannot be assumed to fill the DX12 or multiplayer gaps. |
| [GeForce NOW](https://www.nvidia.com/en-us/geforce-now/how-to-play/) | Streams games and works with connected stores, offering ready-to-play and install-to-play options. | A possible separate route when users want to avoid local installations. Track streaming availability independently from local compatibility, network latency and subscription requirements. |

## Open-source launchers and compatibility projects

| Project | Useful precedent | GameBridge response |
| --- | --- | --- |
| [Heroic Games Launcher](https://heroicgameslauncher.com/faq) | Multi-store library, installed-game imports, custom applications, save syncing and selectable Mac bottles. | Support explicitly selected, already installed games first. Store logins, downloads, patching and cloud saves remain outside this implementation. |
| [Mythic](https://github.com/MythicApp/Mythic) | Native Mac launcher with Epic integration and manual imports. | Surface local shortcuts in the main library. Let users see the executable, working directory and environment before launch. |
| [Sikarugir](https://github.com/Sikarugir-App/Sikarugir) | Separates older DirectDraw and DX8/9 titles from modern Direct3D settings. Its current Apple Silicon instructions require Rosetta. | Split legacy graphics into separate lab cases. Report DirectDraw detection without claiming a translation layer is available. |
| [Whisky](https://github.com/Whisky-App/Whisky) | Approachable bottle management. Its maintainers archived the repository in May 2025. | Treat it as a usability reference. Avoid a dependency on an archived runtime distribution. |
| [Valve Proton](https://github.com/ValveSoftware/Proton) | Linux compatibility tool with per-game configuration, selectable versions and explicit logging. | Keep version-specific caches, reproducible reports and opt-out controls. A Linux success is a lead for investigation on Mac. |
| [UMU database](https://github.com/Open-Wine-Components/umu-database) | Maps different storefront identifiers to title-specific fixes. | Address Steam, GOG and Epic separately. Share a fix across editions only after testing each one. No downloaded code or external fix service is required. |

## Graphics constraints that change the plan

- [Apple's Rosetta guidance](https://support.apple.com/en-us/102527) limits general availability to macOS 27 and earlier. Keep the host stack ARM64 and verify the actual packaged dependencies on future systems. FEX avoids a general Rosetta dependency without proving macOS 28 compatibility.
- [DXMT's runtime notes](https://github.com/3Shain/dxmt/wiki/Device-System-Runtime-Specifications) describe 32-bit and 64-bit guests and requirements on Wine's Mac driver. Validate the 32-bit PE modules, WoW64 translator, Metal bridge and rendering independently. The upstream statement does not validate this ARM64/FEX combination.
- [Khronos' MoltenVK project](https://github.com/KhronosGroup/MoltenVK) recommends KosmicKrisp on Apple Silicon. [Mesa's KosmicKrisp documentation](https://docs.mesa3d.org/drivers/kosmickrisp.html) specifies Metal 4 and macOS 26 or later. A particular binary may require a newer release. Preserve a separate DXMT-only package for earlier systems. Lowering a version string cannot add missing Metal features.
- [DXVK driver requirements](https://github.com/doitsujin/dxvk/wiki/Driver-support) depend on the exact version, features and Vulkan extensions. Treat the presence of a DLL or successful Vulkan enumeration as preliminary. Verify actual draws, presentation and readback for each architecture.
- [Apple Game Porting Toolkit](https://developer.apple.com/games/game-porting-toolkit/) provides an evaluation environment for Windows games. It is a useful developer comparison. No Apple or commercial competitor binaries, proprietary recipes or databases were added.
- [Valve's Proton guidance](https://partner.steamgames.com/doc/steamdeck/proton) describes publisher involvement in supported anti-cheat integrations and kernel-level limitations on Linux. A Steam Deck badge does not establish Mac online compatibility. Record offline and online results separately and respect publisher restrictions.

## Implementation references

The local importer follows [GOG's primary file tasks](https://docs.gog.com/bc-file-tasks/) and the field conventions in [Heroic's GOG launcher](https://github.com/Heroic-Games-Launcher/heroic-gogdl/blob/main/gogdl/launch.py) and [Legendary's Epic manifest model](https://github.com/derrod/legendary/blob/master/legendary/models/egl.py). Epic metadata is treated as a format hint. The user selects the actual folder. Imported command strings never become launch arguments automatically.

[Unity's player options](https://docs.unity3d.com/6000.0/Documentation/Manual/PlayerCommandLineArguments.html) and [Unreal's command-line reference](https://dev.epicgames.com/documentation/unreal-engine/unreal-engine-command-line-arguments-reference) support renderer requests for some builds. Suggest a flag only after an explicit choice. A game may omit that renderer entirely.

## How to measure progress later

1. Build the app and run offline tests. Run the independent lab cases individually, starting with memory and threading. Record driver versions and failed phases. Exclude these results from game counts.
2. Recheck CS2 first-run setup and Path of Exile 2 DX12. Switch back to DX11 in the same Steam environment. Compare against the previous app build on the same Mac with a separate test environment.
3. Expand to a 32-bit DX9 game, a 32-bit DX11 game, Unity and Unreal titles, a Vulkan title, a DX12-only title, a video-heavy game and a separate installer plus launcher. Include GOG and Epic editions where available. Pick titles the tester owns.
4. Use [Valve's compatibility review criteria](https://partner.steamgames.com/doc/steamhardware/compat) as a reference for controls, launcher usability and text. Also require correct graphics, intro playback, audio, save and reload, clean exit and a repeat launch. Record the first failing stage.
5. For each comparable product use the same game and patch, Mac, power mode, resolution, graphics preset, test route and time window. Record cold and repeat runs separately. Measure average FPS, 1% lows, p99 frame time, visible errors and crashes. Keep upscaling and generated frames explicit. Never combine cloud latency with local rendering performance.

Publish the denominator, unknowns and failures for a fixed game list. A verified result must identify the edition, Mac, operating system and provider build. Retest after game or engine updates. Treat submitted reports as observations until independently reproduced.

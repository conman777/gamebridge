# GameBridge catalog sources

Reviewed 11 October 2026. The 24 entries below cover popular Steam Windows games across shooters, RPGs, survival, strategy, simulation, and cooperative play. Four entries identify publisher-provided Mac versions. Every GameBridge compatibility result remains **untested**; catalog inclusion does not establish launch, rendering, performance, anti-cheat, or online compatibility.

[Steam Most Played](https://store.steampowered.com/charts/mostplayed) and [Steam Global Top Sellers](https://store.steampowered.com/charts/topselling/global) provide general Steam popularity context. They do not measure demand from Mac users. The selection also includes established games with substantial review histories on their official store pages. Chart positions change continuously, so the app must not present this curated set as a live ranking.

## Windows targets

All 20 targets have a Windows listing. Graphics values describe publisher requirements or explicitly documented APIs, not a tested GameBridge renderer. “Unspecified” means the current primary source does not establish a graphics API version; it must not become a verified DirectX 11 claim.

| Steam ID | Current official title and source | Catalog genre | Windows graphics evidence | Constraint to display |
| --- | --- | --- | --- | --- |
| 730 | [Counter-Strike 2](https://store.steampowered.com/app/730/) | Competitive shooter | DirectX 11 | Experimental; VAC; official matchmaking untested. |
| 578080 | [PUBG: BATTLEGROUNDS](https://store.steampowered.com/app/578080/) | Battle royale | API needs review | Store declares kernel-level KSS anti-cheat; no compatible GameBridge multiplayer path is verified. Review publisher requirements before testing. |
| 1245620 | [ELDEN RING](https://store.steampowered.com/app/1245620/) | Action RPG | DirectX 12 | Requires an appropriate DirectX 12 runtime; Easy Anti-Cheat; online support untested. |
| 271590 | [Grand Theft Auto V Legacy](https://store.steampowered.com/app/271590/) | Open-world action | Store names DX10, DX10.1, DX11 capable graphics | Rockstar account and kernel-level BattlEye; GTA Online and Story Mode untested. GameBridge does not modify publisher anti-cheat settings. Store entry is unlisted. |
| 3240220 | [Grand Theft Auto V Enhanced](https://store.steampowered.com/app/3240220/) | Open-world action | Publisher update notes require DirectX 12 capable graphics | Needs a compatible DirectX 12 runtime; Rockstar account and kernel-level BattlEye; Enhanced is a separate application from Legacy. |
| 582010 | [Monster Hunter: World](https://store.steampowered.com/app/582010/) | Cooperative action RPG | DirectX 11 minimum, DirectX 12 recommended | Both graphics paths require validation; network play untested. |
| 2246340 | [Monster Hunter Wilds](https://store.steampowered.com/app/2246340/) | Cooperative action RPG | DirectX 12 | Requires an appropriate DirectX 12 runtime; Denuvo activation constraints. |
| 990080 | [Hogwarts Legacy](https://store.steampowered.com/app/990080/) | Action RPG | DirectX 12 | Requires an appropriate DirectX 12 runtime; Denuvo. |
| 292030 | [The Witcher 3: Wild Hunt — Remastered](https://store.steampowered.com/app/292030/) | Open-world RPG | Unspecified in current store requirements | Current listing changed; verify installed edition and graphics API before selecting an engine. |
| 1174180 | [Red Dead Redemption 2](https://store.steampowered.com/app/1174180/) | Open-world action | Publisher documents Vulkan and DirectX 12 | Needs a compatible renderer and Rockstar account; online support untested. |
| 553850 | [HELLDIVERS™ 2](https://store.steampowered.com/app/553850/) | Cooperative shooter | API needs review | Store declares kernel-level nProtect GameGuard; Arrowhead requires an internet connection. Check current publisher account conditions; no compatible GameBridge multiplayer path is verified. |
| 526870 | [Satisfactory](https://store.steampowered.com/app/526870/) | Factory simulation | Publisher support documents DirectX 11, DirectX 12, Vulkan | Renderer selection requires validation; preserve user graphics settings. |
| 1623730 | [Palworld](https://store.steampowered.com/app/1623730/) | Survival and creature collecting | DirectX 11 | Untested; multiplayer untested. |
| 632360 | [Risk of Rain 2](https://store.steampowered.com/app/632360/) | Cooperative action roguelike | DirectX 11 | Untested; multiplayer untested. |
| 489830 | [The Elder Scrolls V: Skyrim Special Edition](https://store.steampowered.com/app/489830/) | Open-world RPG | Unspecified in current store requirements | Verify graphics API and edition; modifications require separate validation. |
| 377160 | [Fallout 4](https://store.steampowered.com/app/377160/) | Open-world RPG | Unspecified in current store requirements | Verify installed update and graphics API; modifications require separate validation. |
| 284160 | [BeamNG.drive](https://store.steampowered.com/app/284160/) | Driving simulation | DirectX 11 | Performance, controller input, and optional Vulkan/OpenXR VR require separate validation. |
| 548430 | [Deep Rock Galactic](https://store.steampowered.com/app/548430/) | Cooperative shooter | DirectX 11 | Untested; cooperative networking untested. |
| 648800 | [Raft](https://store.steampowered.com/app/648800/) | Survival crafting | DirectX 11 | Untested; cooperative networking untested. |
| 1966720 | [Lethal Company](https://store.steampowered.com/app/1966720/) | Cooperative horror | DirectX 11 | Untested; voice and cooperative networking require validation. |

DirectX 12 or Vulkan requirements cannot be satisfied merely by declaring a profile against a DirectX 11 translation layer. Games with kernel-level anti-cheat remain untested discovery entries that require publisher/platform review before live testing; their popularity does not establish Mac translation support. Steam Deck compatibility is a separate platform result and must not be relabeled as GameBridge compatibility.

## Native Mac alternatives

The current official Steam pages list both Windows and macOS. Show the Mac version as an alternative; a native listing does not establish compatibility with every Mac or validate a GameBridge session.

| Steam ID | Official title and source | Catalog genre | Windows graphics evidence | Mac evidence |
| --- | --- | --- | --- | --- |
| 1086940 | [Baldur's Gate 3](https://store.steampowered.com/app/1086940/) | Turn-based RPG | DirectX 11 | macOS requirements explicitly list Apple M1 and macOS 14.7.1 or newer. |
| 1091500 | [Cyberpunk 2077](https://store.steampowered.com/app/1091500/) | Open-world RPG | DirectX 12 | macOS requirements explicitly list Apple M1, 16 GB memory, and macOS 15.5 or newer. |
| 892970 | [Valheim](https://store.steampowered.com/app/892970/) | Survival crafting | DirectX 11 | Current Steam requirements include a macOS section. |
| 413150 | [Stardew Valley](https://store.steampowered.com/app/413150/) | Farming simulation | DirectX 10 | Current Steam requirements include a macOS section. |

## Supporting primary evidence

- [Coffee Stain Satisfactory support](https://www.satisfactorygame.com/support/) explicitly documents DirectX 11, DirectX 12, and Vulkan rendering options. This supports API discovery; it does not establish current feature parity or GameBridge performance.
- [Bandai Namco ELDEN RING patch 1.10.1](https://en.bandainamcoent.eu/elden-ring/news/elden-ring-patch-notes-version-1101), dated 11 January 2024, establishes use of Easy Anti-Cheat. Its SteamOS update is not evidence of Mac support.
- [Rockstar GTA Online BattlEye FAQ](https://support.rockstargames.com/articles/1nenwhZlVrJY6CTFeSS2Fx/grand-theft-auto-online-battleye-faq) distinguishes Story Mode from GTA Online and states that GTA Online BattlEye is unsupported on Steam Deck. Do not install automatic anti-cheat modifications or promise official online play.
- [Rockstar Red Dead Redemption 2 graphics support](https://support.rockstargames.com/articles/2MQafAtBWiOUJrPDLx5I2U/err-gfx-init-error-when-launching-red-dead-redemption-2-on-pc) explicitly describes Vulkan and DirectX 12 graphics APIs.
- [Rockstar GTAV update 1.70 notes](https://support.rockstargames.com/articles/2Bg4OssFDYK9cgg0CBChnU/gtav-title-update-1-70-notes-ps5-ps4-xbox-series-x-s-xbox-one-pc), under the 7 March 2025 PC Enhanced fixes, describe a required DirectX 12 capable graphics card. The Steam store's DirectX 10 sound-card entry must not be confused with the renderer requirement.
- [PUBG official Steam anti-cheat declaration](https://store.steampowered.com/app/578080/PUBG_BATTLEGROUNDS/?cc=ca&l=english) names KSS, or Krafton Security Services, as kernel-level anti-cheat. Older BattlEye support articles do not replace the current declaration.
- [HELLDIVERS 2 official Steam anti-cheat declaration](https://store.steampowered.com/app/553850/HELLDIVERS_2/) names nProtect GameGuard as kernel-level anti-cheat.
- [Arrowhead HELLDIVERS 2 FAQ](https://arrowhead.zendesk.com/hc/en-us/articles/12571604061212-Helldivers-2-FAQ), updated 24 September 2026, requires an internet connection and distinguishes PS5 PlayStation Plus subscriptions from Steam users. It does not establish mandatory PSN linking for Steam. The catalog therefore makes no required-or-optional PSN assertion from the Steam account metadata; check current publisher conditions before live testing.

No local Steam account, Steam application, or game was opened to produce this catalog evidence. Store data is a dated public-source snapshot; installed manifests, executable paths, and runtime results need separate authorized verification.

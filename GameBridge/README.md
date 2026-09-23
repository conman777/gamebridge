# GameBridge — macOS development preview

A native SwiftUI game library and launcher using independent Wine and DXMT/Metal. CS2 is the first experimental game profile. This is a launcher for the original Steam game, not a native CS2 port.

## Product requirement: multiple games

GameBridge must support a library of Windows games on macOS. CS2 is the first
integration and performance test, not the limit of the product.

- Keep CPU translation, Windows APIs, memory, graphics, input, audio and process
  handling in a shared engine. Engine behavior must not depend on CS2's name,
  Steam app ID or installation path.
- Keep game identity, store launch information and any necessary compatibility
  options in separate game profiles. Adding a title should reuse the engine and
  library UI rather than require a separate launcher implementation.
- Validate common runtime behavior with game-independent executable tests, then
  test additional games with different workloads and dependencies. Record launch,
  gameplay, graphics, performance and online support separately for each title;
  success in CS2 does not establish another game's compatibility.
- Preserve the user's graphics-quality requirement across games. Do not silently
  reduce quality or resolution to report better performance.

The native ARM64 engine investigation follows this shared-engine requirement;
its current status is in [the engine report](EnginePrototype/wine-fex/README.md).

## Library UI

- Select games in a visual library, search by title, and filter confirmed installations.
- Add a Steam game with its title and numeric app ID. Profiles persist locally in `library.json`; duplicate IDs are rejected.
- Launch the selected game through genuine Steam, or open its Steam installation flow. Adding a profile does not install a game or establish compatibility.
- Remove profiles without touching installed game files.
- View the configured engine, setup state and session activity.
- Keep game quality and resolution in the game's own settings. The CS2 launch profile retains the established 120 FPS cap.

CS2 installation detection is implemented. Other added games remain marked untested and managed by Steam; automatic installation detection for them is not implemented. The UI does not scan Steam account or entitlement data. CS2 artwork is read from that game's existing local Steam cache and is not bundled in the app.

## Build and open

Requires Xcode. There are no package dependencies.

```sh
bash build.sh
open dist/GameBridge.app
```

When this project’s prepared environment exists, the local build includes a `Development.plist` containing only the paths to `work/gamebridge-data`, the original `Wine Metal Lab` runtime and its shader cache. Double-clicking that build opens the prepared library and uses that runtime. Diagnostic clones are deliberately separate from this local launcher configuration.

Without the development profile, data defaults to `~/Library/Application Support/GameBridge`. Explicit overrides are `--data-dir`, `--runtime-wine`, and `--metal-cache-dir`. The standalone setup flow still downloads pinned Wine Staging; the complete tested Metal provisioning/update flow is not yet packaged for new machines.

Steam retains the runtime/environment of an already-running session. Stop an owned diagnostic session before switching back to the normal app. The launcher does not terminate an active game to replace its runtime.

The companion `gamebridge-check` retains its existing setup/status commands. `open-development.command` uses the project’s prepared environment. Development-only migration/download helpers under `Tools` remain separate from the installation UI.

## Verification on September 12

Fifteen core tests passed, covering library persistence, corrupt-file preservation, duplicate IDs, literal arguments, runtime/cache selection and process handling. The native release build and ad-hoc signature checks pass.

Computer use verified add/select/remove, duplicate errors, search, installed filtering, library persistence after reopening, long-title layout, and Engine/Activity screens. Temporary test profiles were removed.

Clicking the real app's Play button started CS2 PID30403 through `Wine Metal Lab`. Exact-path checks confirmed the original downloaded DXMT modules and quiet Metal bridge. A targeted window capture confirmed the main menu at3024×1964; the saved video hash was unchanged. The game was then stopped from its menu. Evidence: `ui-launch-verification.json` and `ui-verification.json`.

Earlier sessions reached online play. Persistent frame pacing and multiplayer jitter remain unresolved. The new UI is not evidence of improved gameplay performance, and additional games have not been compatibility-tested.

## Runtime and distribution

Pinned Wine Staging11.17 comes from the [Wine macOS package maintainer](https://github.com/Gcenx/macOS_Wine_builds/releases/tag/11.17) and is verified against its release SHA-256. Apple Silicon runs this x86-64 runtime through Rosetta. DXMT translates DirectX graphics to Metal. No CrossOver binaries or app are used.

This is an ad-hoc signed local preview. Public distribution still needs runtime/source/license packaging, stable installation/update/recovery, Developer ID signing/notarization and testing on supported Macs. No Valve game assets or Steam account data are bundled. GameBridge is a working name.

## macOS 28 requirement

The UI is arm64, but the current Wine engine is x86_64 and depends on Rosetta. Apple ends general-purpose Rosetta support after macOS27, keeping a limited exception for certain older games. GameBridge has not been shown to qualify for that exception. macOS28 support is not established; see [the compatibility requirement](MACOS-COMPATIBILITY.md). The Engine screen displays this limitation.

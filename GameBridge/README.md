# GameBridge — macOS development preview

The [current experimental build](COMPATIBILITY.md) lets you choose a Windows engine and test it without installing a game or signing into Steam. It uses a separate data directory at `~/Library/Application Support/GameBridge Experimental`. Run the [hosted workflow](../.github/workflows/compatibility.yml) to reproduce build, packaging and synthetic Windows checks.

The older development and alpha notes below describe earlier milestones. Use [the engine guide](COMPATIBILITY.md#choosing-an-engine) for current CPU, GPU and macOS requirements.

The October implementation added a 24-game starter catalogue, general Steam installation discovery, editable profiles, recoverable local data, transactional runtime installation, durable launcher receipts and clean release packaging. See [implementation status](IMPLEMENTATION-STATUS.md), the [completion plan](COMPLETION-PLAN.md), [catalogue sources](CATALOG-SOURCES.md) and [release instructions](RELEASE.md) for evidence and remaining gates. Native Steam rendering, gameplay, performance and macOS 28 compatibility remain unverified.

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
- Browse the 24-game catalogue or add a title and numeric Steam app ID. Every catalogue profile starts untested. Four entries identify official native Mac versions as alternatives.
- Edit literal launch arguments, installation location, engine preference and compatibility evidence. Profiles use a versioned local library with backups and explicit corruption recovery.
- Launch the selected game through genuine Steam, or open its Steam installation flow. Adding a profile does not install a game or establish compatibility.
- Remove profiles without touching installed game files.
- Inspect selected engine files without starting Wine. Provider manifests bind component hashes, graphics capabilities, relocatable paths and prefix identity. Experimental providers cannot launch through the release app.
- View bounded app activity and exact owned launcher handles. Launcher exit does not prove gameplay, and saved PIDs are never adopted. Stop acts only on a live child owned by the current app instance.
- Keep game quality and resolution in the game's own settings. The CS2 launch profile retains the established 120 FPS cap.

Installation discovery reads selected Steam library metadata and distinguishes installed, missing, installing, updating, unknown and unavailable volumes. It does not read account or entitlement files. Existing local artwork has a fallback; no Valve game assets are bundled. Network checks run only on request and describe one UDP test endpoint, not actual game connectivity. Diagnostic exports contain filtered app events rather than Steam or game logs.

## Build and open

Requires Xcode. There are no package dependencies.

```sh
bash build.sh --release
```

The default output is `dist/release/GameBridge.app`, its ZIP and an exact companion manifest. The build never starts the app, Wine, Steam or a game. It uses separate `.build-artifacts` caches, preserving the existing `.build` and `work` development links. Release bundles exclude machine configuration, runtime binaries, prefixes, account data and game assets.

For local development, sign both the app and `gamebridge-check` with the same
Keychain identity on each rebuild so macOS can recognize the app for Documents
access. Pass `--sign-identity` with the certificate name or SHA-1 fingerprint,
or set `GAMEBRIDGE_SIGN_IDENTITY` for development builds.

```sh
bash build.sh --development --sign-identity "$GAMEBRIDGE_SIGN_IDENTITY"
```

For unattended coding checks, use the supervised offline pipeline:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 Tools/verify-offline.py --run --package
```

Without `--run`, it prints the plan without creating caches or outputs. Execution forces safe mode, runs debug/release core tests and synthetic Python checks, packages a candidate, verifies its manifest/signatures, and checks the actual bundled CLI. Progress appears in the command output and `.build-artifacts/offline/auto-status.json`; each step records its result and elapsed time. Interrupt the active runner to stop its owned process groups. Repeated interrupts finish bounded cleanup before returning. Run the same command again to restart all checks using the existing isolated build caches. A lock prevents simultaneous runs using the same scratch directory. No app, Wine, Steam or game is opened, and no external network advisory runs.

This automates development verification; visual interface and actual engine/game acceptance remain separate. Runtime/application metadata signing uses the installed Apple Swift toolchain and system CryptoKit on macOS, with an explicit OpenSSL option retained for other environments.

The [offline native provider recipe](EnginePrototype/wine-fex/build-native-provider.md) builds Wine/FEX/DXMT and host libraries in isolated workspace snapshots, with live phase logs, controlled stop/resume, input/artifact hashes and private experimental packaging. It never opens Wine, Steam or games. Compilation and packaging do not establish playability.

`--development` deliberately retains the prepared local runtime configuration when it exists. Development overrides are `--data-dir`, `--runtime-wine`, and `--metal-cache-dir`. They do not enable execution.

For eventual app-only interface checks, launch a freshly built candidate with `--demo --safe-mode`. Demo mode uses temporary synthetic app data and never inspects real runtime or game files. `--demo-scenario Library|Installed|Setup|Failure|Offline` exposes useful states. Normal startup is also passive; `--allow-launches` is a separate explicit execution opt-in, and `GAMEBRIDGE_SAFE_MODE=1` always overrides it. Do not use that opt-in while the user's no-Steam/no-game constraint is in force.

Without a development profile, app data defaults to `~/Library/Application Support/GameBridge`. Standalone setup provisions pinned Wine Staging files; Wine alone is not a complete graphics provider and cannot launch a game. Provider packages may supply verified graphics components, prefix files and registry entries. The native package preparation recipe remains experimental until isolated engine and genuine Steam/game acceptance pass.

Steam retains the runtime/environment of an already-running session. Stop an owned diagnostic session before switching back to the normal app. The launcher does not terminate an active game to replace its runtime.

The companion `gamebridge-check catalog`, `status`, `library`, `plan` and `update-plan` commands are passive. Active commands require `--execute`, engine/prefix readiness and execution policy; forced safe mode overrides that flag. `open-development.command` is an older prepared-environment helper, not the current clean-release installation route. Development experiments under `Tools` remain separate from release defaults.

## Historical verification on September 12

The following records describe an earlier development build. They do not validate the October implementation, native engine or catalogue entries.

Fifteen core tests passed, covering library persistence, corrupt-file preservation, duplicate IDs, literal arguments, runtime/cache selection and process handling. The native release build and ad-hoc signature checks pass.

Computer use verified add/select/remove, duplicate errors, search, installed filtering, library persistence after reopening, long-title layout, and Engine/Activity screens. Temporary test profiles were removed.

Clicking the real app's Play button started CS2 PID30403 through `Wine Metal Lab`. Exact-path checks confirmed the original downloaded DXMT modules and quiet Metal bridge. A targeted window capture confirmed the main menu at3024×1964; the saved video hash was unchanged. The game was then stopped from its menu. Evidence: `ui-launch-verification.json` and `ui-verification.json`.

Earlier sessions reached online play. Persistent frame pacing and multiplayer jitter remain unresolved. The new UI is not evidence of improved gameplay performance, and additional games have not been compatibility-tested.

## Earlier runtime and distribution notes

Pinned Wine Staging11.17 comes from the [Wine macOS package maintainer](https://github.com/Gcenx/macOS_Wine_builds/releases/tag/11.17) and is verified against its release SHA-256. Apple Silicon runs this x86-64 runtime through Rosetta. DXMT translates DirectX graphics to Metal. No CrossOver binaries or app are used.

Local candidates use ad-hoc signing unless built unsigned. Developer ID signing, notarization, authenticated runtime metadata and artifact verification have explicit tooling; credential-dependent operations default to a plan. Public release still requires a complete license/source closure for each distributed provider, an application license decision, supported-Mac acceptance and separate release authority. No Valve game assets or Steam account data are bundled. GameBridge is a working name.

## macOS 28 requirement

The UI is arm64, but the current Wine engine is x86_64 and depends on Rosetta. Apple ends general-purpose Rosetta support after macOS27, keeping a limited exception for certain older games. GameBridge has not been shown to qualify for that exception. macOS28 support is not established; see [the compatibility requirement](MACOS-COMPATIBILITY.md). The Engine screen displays this limitation.

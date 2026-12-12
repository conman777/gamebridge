# Windows compatibility work in progress

The [experimental launcher](https://github.com/conman777/gamebridge/releases/tag/v0.3.1-experimental.1) compiled and passed packaging checks. The test suite, first-run engine setup and gameplay checks are still pending. The earlier alpha’s gameplay reports predate this work. A matching engine, a successful launch and playable frame times are three separate findings.

See the [competitor research and proposed measurement protocol](COMPETITOR-RESEARCH.md) for the rationale and supporting sources.

## Inspect before launch

In a Steam profile, choose **Preview launch settings**. For a standalone Windows program, choose **File → Open Windows program…** (⌘O). The preview reads executable headers and import tables. It can recognize some Unity, Unreal Engine and Source 2 layouts. Launchers, dynamically loaded libraries and games with multiple renderers can give incomplete results.

The app and diagnostic share the same planner. Recognized explicit graphics arguments take priority over the profile setting. Automatic mode considers game rules, executable imports, catalogue hints and available engines. Match the selected API to the in-game setting. A graphics preference controls GameBridge’s libraries. For recognized Unity and Unreal builds, the preview may offer to add a matching launch argument. It only adds the flag when you click it. Check that the game includes that renderer.

After building, these commands inspect without creating a Wine environment or starting a game. Supply the paths for the installation being inspected. The engine is optional for `inspect-exe`.

```sh
gamebridge-check inspect-exe "$EXE" "$DATA" --provider-root "$PROVIDER"
gamebridge-check plan "$STEAM_ID" "$DATA" --game-dir "$GAME_DIR" --provider-root "$PROVIDER"
gamebridge-check inspect-exe "$GOG_INFO" "$DATA" --report
gamebridge-check inspect-exe "$EPIC_ITEM" "$DATA" --game-dir "$GAME_DIR"
gamebridge-check inspect-exe "$GAME_EXE" "$DATA" --share-with "$SETUP_EXE"
gamebridge-check telemetry "$FRAME_CSV"
```

## Installers, games and store shortcuts

- **Save only** stores an editable shortcut in `programs.json` without launching anything. The shortcut remembers the working directory, literal arguments, environment and renderer. Removing it leaves installed programs and saves on disk.
- For a trusted Windows installer, choose **Save & Run**. Once setup has finished, use its library menu and choose **Add program to this environment…**. Pick the installed game or launcher. It will use the same registry, installed components and Windows drive. Keep unrelated games separate. **Run once** still uses the selected environment.
- Each environment lives under `prefixes/standalone` and is keyed by provider and the original executable path. Deleting a saved installer shortcut after linking the game leaves the game’s environment intact. An environment isolates configuration. Wine can access Mac files, so run only software you trust.
- Open the base game’s `goggame-<id>.info` file for a GOG install, or an Epic `.item` file and the corresponding game directory. The importer reads local metadata, rejects redirected or escaping file references and ignores store command strings. A manifest that declares Epic online services mandatory is declined. Account sign-in, store downloads and cloud save synchronization remain with the original clients.
- The CLI accepts store manifests for inspection only. Active `run-exe` requires the actual executable, an engine and explicit execution permission. Use `--share-with` to reuse the environment for an original installer path. Saved app shortcuts are independent of direct CLI invocations.
- **Copy compatibility report** and `--report` on `plan` or `inspect-exe` generate a limited preflight summary. Review the store identifier and engine information before sharing it. The report excludes local paths, launch arguments, the full list of imports and logs. No upload occurs.

## Graphics and performance

The [offline engine recipe](EnginePrototype/wine-fex/build-native-provider.md) can optionally build 32-bit DXMT and include a prebuilt VKD3D stage. The [Mesa driver](https://docs.mesa3d.org/drivers/kosmickrisp.html) requires macOS 26 or later. The packaged engine’s actual minimum may be higher. Keep a DXMT-only build available for earlier systems.

- On a native provider with both DXGI implementations, DX10 and DX11 use builtin DXMT. DX12 uses native DXVK DXGI with VKD3D-Proton. Steam launches set a Wine AppDefaults override by executable name. Two Steam games using the same filename share that setting. Standalone DX12 uses a process override.
- Older packages containing both libraries can require an environment update on the next active launch. GameBridge backs up replaced DLLs inside the Wine environment. Close Steam and all games in that environment before updating.
- Optional DX8 and DX9 packaging reads matching DXVK DLLs from the VKD3D stage under `aarch64-windows` or `i386-windows`. DX8 requires DX9. The 32-bit path also requires the WoW64 translator and i386 Wine files. No new binaries ship with these changes. The MetalFX lab case requires the provider's XeSS bridge.
- Shader caches are separated by title, provider version and renderer. Stricter FEX CPU emulation and DXMT frame recording are opt-in. Recording requires a DXMT build with telemetry support. Frame files sit next to launch logs. A running Steam client can retain the previous launch environment, so exit Steam before comparing settings or collecting a new frame report.

## Local rules and prerequisites

An optional `compatibility.json` in the GameBridge data directory replaces the rule for a matching store edition. Use numeric Steam IDs, `gog-<id>` or `epic-<AppName>` keys. The diagnostic report shows Steam IDs prefixed with `steam-`, which should be omitted in this file. Use executable basenames only. The following examples are illustrative.

```json
{
  "version": 1,
  "games": {
    "123": { "renderer": "dx12", "executables": ["Example.exe"] },
    "gog-456": { "renderer": "dx11", "executables": ["ExampleGOG.exe"] },
    "epic-SampleGame": { "renderer": "vulkan" }
  }
}
```

Renderer values are `automatic`, `dx8`, `dx9`, `dx10`, `dx11`, `dx12` and `vulkan`. Other optional fields are `workerThreads`, `keepAFP`, `pipelineCache`, `maskGeometryShader` and `defaultFPSLimit`. Use game-specific flags only where supported. A store rule with executable names applies only if the selected filename matches. Invalid rules can prevent launch. Disable **Use game-specific launch rules** to compare with the default route or recover from an invalid file. Arguments saved in the profile remain in effect.

GameBridge reports recognized missing runtime DLLs and summarizes Steam's first-run setup. It leaves publisher scripts in place and no longer pre-marks redistributables as installed. It does not undo changes made by earlier versions. Check first-run Steam setup, particularly CS2, in a fresh environment before relying on this change.

Optional local installation requires an explicit inventory in `prerequisites/trusted.json` under the data directory. The placeholder below must be replaced with a trusted 64-character lowercase SHA-256 digest. Keep the inventory and payloads under your control. A hash checks the bytes against your inventory and cannot establish the publisher's identity.

```json
{
  "version": 1,
  "packages": {
    "vcX64": { "VC_redist.x64.exe": "<sha256>" }
  }
}
```

Put each payload in `prerequisites/<package-name>/`. Supported packages are `vcX64` with `VC_redist.x64.exe`, `vcX86` with `VC_redist.x86.exe`, and `directXJune2010` with `DXSETUP.exe` and its extracted CAB and DLL files. Pin each file separately. On an active launch, only packages matching missing imports are eligible. GameBridge checks the staged copies, uses fixed installer arguments and checks for the required files afterward. No inventory means no GameBridge-managed installer. Steam may still perform its own setup.

## Deferred validation

1. When the Mac is free, run `python3 Tools/verify-offline.py --run` from this directory for the Swift and Python suites. These checks include compilation. They do not require game files.
2. The synthetic Windows lab defaults to a read-only plan. Its twelve cases run serially when explicitly enabled. Start small, using a fresh output directory for each invocation. Use a trusted engine and LLVM-MinGW toolchain. Add `--allow-experimental` only for an experimental provider you intend to exercise.

```sh
python3 Tools/compatibility-lab.py
python3 Tools/compatibility-lab.py --build-only --toolchain "$MINGW_BIN" --output "$NEW_BUILD_DIR" --case platform
python3 Tools/compatibility-lab.py --execute --toolchain "$MINGW_BIN" --check "$CHECK" \
  --provider "$PROVIDER" --output "$NEW_RUN_DIR" --case platform
```

3. Repeat `--case` to select `wow64`, `dx8`, `dx9`, `dx9-x64`, `dx10-x86`, `dx11-x86`, `dx10`, `dx11`, `dx12`, `metalfx` or `vulkan`. Use `--passes 2` to compare first and repeat launches. Execution without a case selection requests every case. GPU workloads can be demanding. The lab records phase, result, logs and available measurements in `report.json`. It never requests Steam or updates gameplay status.
4. After those checks, validate real Steam first-run setup, switching DX11 and DX12 in the same environment, and repeat gameplay on the target Mac. The lab cannot establish compatibility with a publisher's launcher, DRM, anti-cheat or online services.

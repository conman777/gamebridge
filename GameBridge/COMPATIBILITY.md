# GameBridge Experimental on Apple silicon

The [experimental download](https://github.com/conman777/gamebridge/releases/tag/v0.3.1-experimental.2) runs alongside the [original alpha](https://github.com/conman777/gamebridge/releases/tag/v0.3.0-alpha.1). Each app has its own settings, Windows environment and Steam library by default. GameBridge Experimental is ad-hoc signed and has no Apple notarization. Review [Apple’s guidance](https://support.apple.com/en-us/102445) if macOS blocks it.

## First run without a game

1. Unzip the release. Move **GameBridge Experimental.app** to Applications. The adjacent **Wine-source** folder contains source, licenses and rebuild instructions. Users can keep that folder separately.
2. Choose **Install engine**. To choose a different engine, open **Settings → Windows engine**, select it, and click **Save changes** first. Downloads are explicit. The app checks each download against a pinned SHA-256 and stages it in a separate directory.
3. Choose **Check Windows support without installing Steam**, or **Settings → Run engine check**. A small test window may appear. The checks use a temporary Wine environment. Close games and Windows Steam first.
4. Review **Windows support**. A pixel check tests an offscreen texture. The DirectX 11 window test compiles shaders and verifies that both geometry and colors change over four frames. The DirectX 12 window test compares all 61,440 pixels across four frames before presentation. A skipped check lists the reason where known. **Copy report** puts the results, engine and macOS versions on the clipboard. It excludes paths, raw logs, accounts and game names. Nothing uploads automatically.
5. For a supported Windows title, install Windows Steam or press **⌘O** to inspect an installer or executable. Match the graphics API in the game and in GameBridge. A passed check does not establish gameplay, speed, multiplayer support or compatibility with a publisher’s launcher.

GameBridge verifies engine files again after each check and keeps the reports in memory until you quit. If a check fails or is skipped, a launch preview can suggest another engine that passed the matching checks on this Mac. DirectX 11 and 12 suggestions require a successful window test for the same Windows architecture. Switching engines is always your choice. Each engine has its own Windows environment, so switching can require another installation.

If you used Experimental 1, your previous engine selection may still be saved. To try the new checks, choose a FEX or Rosetta engine in **Settings → Windows engine** and save before installing it. The **Original alpha** entry uses the earlier engine.

### Reading the CPU and graphics checks

For 64-bit games, the AVX and AVX2 check first verifies what the translated CPU and operating system expose. When available it runs an eight-lane floating-point addition and a separate integer operation that exchanges the upper and lower 128-bit halves. It compares every result with scalar arithmetic. It also checks [the Windows feature flag](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-isprocessorfeaturepresent). Some games ask Windows about AVX2 before using it. An unavailable feature is skipped, and a wrong result fails the check. This does not test all CPU instructions or measure speed.

On [hosted macOS 15 with Rosetta](https://github.com/conman777/gamebridge/actions/runs/49000359002), Windows and the translated CPU both advertised AVX2. The computation succeeded even though Rosetta hid XSAVE, a separate feature that some programs check. Only the packaged Rosetta diagnostic on macOS 15 tests this combination. It never calls XGETBV when the required state flags are missing. Games set their own requirements. Try a FEX engine if a 64-bit game rejects this CPU. On the hosted macOS 26 system, Rosetta also exposed XSAVE.

The DirectX 11 pixel check [requests feature level 11_1 explicitly](https://learn.microsoft.com/en-us/windows/win32/api/d3d11/nf-d3d11-d3d11createdevice) and also accepts 11_0. The window test exercises shaders at 11_0. Feature levels describe particular graphics capabilities. A game can require more than a working DirectX device.

### Choosing an engine

| Engine | Intended use | Host requirement |
| --- | --- | --- |
| FEX + DXMT | 64-bit Windows, DirectX 10 and 11. Recommended on older or limited GPUs. | Apple silicon, macOS 14 or later |
| FEX + Mullion | 64-bit Windows, DirectX 10 through 12. Recommended on newer Apple GPUs. | Apple silicon, macOS 15 or later |
| Rosetta + Mullion | DirectX 8 on 32-bit Windows, DirectX 9–11 on both architectures and DirectX 12 for 64-bit games. | Rosetta installed, macOS 15 through 27 |
| Original alpha | Reproduce earlier DXMT or VKD3D-Proton / KosmicKrisp reports | The published binaries target macOS 27.2 or later |

These are targets. A Mac meeting the minimum version can still lack a required feature. [Mullion 0.5](https://github.com/dttdrv/mullion/releases/tag/v0.5) needs Metal residency sets for DirectX 12. Feature level 12_0 and above also require macOS 26.4 or later. On GPUs without Apple family 7, **FEX + Mullion** skips an unused copy of the viewport data to the mesh stage. It preserves the vertex data. Games that actually need mesh shaders still require GPU support. On this GPU class, **Rosetta + Mullion** uses the original Intel driver and skips DirectX 11 presentation. Use FEX + DXMT for a 64-bit DirectX 11 title. The original alpha engine does not include the new check.

For a classic **DirectDraw 2D** game, choose that renderer explicitly in the game's profile or the Windows program preview. Exit Windows Steam before changing it. The setting uses Wine's software GDI renderer and disables 3D in that launch. **Automatic** can flag a DirectDraw import, but a 3D game may use the same library. Choose a FEX engine for 64-bit programs or Rosetta + Mullion for 32-bit programs. The command-line equivalent is `--renderer ddraw`.

The Rosetta engine uses [Wine Staging 11.18](https://github.com/Gcenx/macOS_Wine_builds/releases/tag/11.18). For DirectX 8 and 9, WineD3D sends Vulkan commands through [MetalVulkan 12.0](https://github.com/metalsharp/MetalVulkan/releases/tag/v12.0) to Metal. The app installs only the verified MoltenVK library and license from that archive. On the hosted virtual GPUs, [the texture tests passed but drawing to a window stalled](https://github.com/conman777/gamebridge/actions/runs/48991712696). The diagnostic skips those DirectX 8 and 9 window checks on that GPU class. Test on a physical Mac before relying on this option. Video playback in Wine can also depend on GStreamer.

On Apple silicon the native Wine host uses FEX for x86-64 Windows code. It cannot allocate the low addresses needed by the tested 32-bit programs. The optional Rosetta engine uses a separate Intel build of Wine with WoW64. [Apple limits general Rosetta availability](https://support.apple.com/en-us/102527) after macOS 27. GameBridge never installs Rosetta automatically. Future macOS compatibility is unverified.

For FEX, **Install Steam** gets Valve’s 64-bit Windows packages directly and checks them against Valve’s manifest. The 32-bit Steam installer cannot run on this path. Verified packages can be reused if a transfer is interrupted. With Rosetta, GameBridge uses Valve’s normal Windows installer.

### Path of Exile 2 and an existing Mac Steam download

[Path of Exile 2 has a Mac build](https://store.steampowered.com/app/2694490/Path_of_Exile_2/). For normal Mac play, use Mac Steam. To test the Windows build, sign in to Windows Steam, exit both clients and the game, and choose **Reuse Mac files…** when offered. Then choose **Finish install in Steam** and select the default C: library.

GameBridge discovers the Mac installation through Steam libraries, then tries to clone selected data bundles, indices and videos on the same APFS volume. Clones keep changes independent. It leaves Mac receipts, binaries, settings, shaders and saves in place and refuses to overwrite an existing Windows download. If a download is already underway, resume or verify it in Windows Steam.

Steam publishes [shared game content](https://steamdb.info/depot/2694491/) alongside separate [Windows](https://steamdb.info/depot/2694492/) and [Mac](https://steamdb.info/depot/2694493/) files. Mac Metal shaders can have the same file extension as shared bundles, so GameBridge excludes them by folder and filename. The file count and size shown after preparation describe the clones. Windows Steam determines how much it can reuse and still downloads missing files and updates.

For the bundled Steam profile, **Automatic** can read the Windows game's saved `renderer_type` from the `[DISPLAY]` section of `poe2_production_Config.ini` in the current Wine user's `Documents/My Games/Path of Exile 2` folder. A recognized launch argument or your explicit profile preference takes priority. GameBridge ignores missing, ambiguous or redirected files, including a Documents link to the Mac account. It leaves the settings file untouched. If the preview warns of a mismatch, select the same renderer in the game and in GameBridge.

## What has been checked

The [Windows reference](https://github.com/conman777/gamebridge/actions/runs/48990462761) used Microsoft's WARP software renderer. The 32-bit and 64-bit DirectX 11 scenes matched over four frames. The 64-bit DirectX 12 scene matched all 61,440 pixels. WARP is used only to check the test programs on Windows.

The [first hosted tests](https://github.com/conman777/gamebridge/actions/runs/48978210834) covered 64-bit Windows code with FEX on macOS 26 and 32-bit and 64-bit code through Rosetta on macOS 15. They also exercised DirectX 10 device creation and DirectX 11 texture readback. [Window testing](https://github.com/conman777/gamebridge/actions/runs/48979031940) exposed missing mesh commands on the hosted GPUs. Neither GPU allowed DirectX 12 residency sets. DirectX 12 presentation through Mullion still needs a physical Mac.

On macOS 15, [an isolated comparison](https://github.com/conman777/gamebridge/actions/runs/48989834324/job/150681589701) found that a DXMT shader could keep using the previous frame’s values. Rebinding the same buffer corrected the scene. [The packaged DXMT test](https://github.com/conman777/gamebridge/actions/runs/48990462834/job/150687625883) confirmed the correction. [Mullion on macOS 15](https://github.com/conman777/gamebridge/actions/runs/48994430468/job/150696180051) needed the same change. The two FEX engines apply the correction only on macOS 15 when Metal reports no Apple GPU family 7 support. [On macOS 26](https://github.com/conman777/gamebridge/actions/runs/48993727821/job/150693938525), skipping only the unsupported mesh update let Mullion draw all four DirectX 11 frames.

[An Intel driver trial](https://github.com/conman777/gamebridge/actions/runs/48997340455) failed the file checks after rendering on hosted macOS 15 and 26. Different libraries failed on different machines. The cause remains unresolved. The release excludes that modified Intel driver and verifies each engine again after the tests.

[DirectDraw 2D tests](https://github.com/conman777/gamebridge/actions/runs/48993035668) compared 24,576 pixels over four frames with a moving color-keyed sprite and submitted the results to a window. They used 64-bit FEX and 32-bit and 64-bit Rosetta. These checks do not capture the screen or cover palettes or full-screen modes.

[Windows graphics tests on macOS 15](https://github.com/conman777/gamebridge/actions/runs/48983200983/job/150660613069) verified 4,096 pixels for 32-bit DirectX 8 and for 32-bit and 64-bit DirectX 9. The same tests found a Vulkan device on both architectures. [Valve client verification](https://github.com/conman777/gamebridge/actions/runs/48983200983/job/150660612826) checked 18 packages for Windows Steam build 1794536281, extracted them in a temporary directory and verified the 64-bit executable. This did not launch Steam or verify login.

The [hosted workflow](../.github/workflows/compatibility.yml) also checks the source archive, packaging, signatures, downloads and a public Valve graphics resource ZIP. It uses no games or Steam account. The earlier M5 gameplay reports remain specific to the original engine. Test Steam sign-in, intro video, controls, audio, saves, time to a playable scene and repeated frame times on physical Macs before rating any title. Publisher requirements, anti-cheat and DRM still apply.

See [competitor research and the measurement protocol](COMPETITOR-RESEARCH.md) for the rationale.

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

## Graphics and performance on the original and custom engines

The following notes cover the original native provider tooling. The [offline engine recipe](EnginePrototype/wine-fex/build-native-provider.md) can optionally build 32-bit DXMT and include a prebuilt VKD3D stage. The [Mesa driver](https://docs.mesa3d.org/drivers/kosmickrisp.html) requires macOS 26 or later. The packaged engine’s actual minimum may be higher. Keep a DXMT-only build available for earlier systems.

- On a native provider with both DXGI implementations, DX10 and DX11 use builtin DXMT. DX12 uses native DXVK DXGI with VKD3D-Proton. Steam launches set a Wine AppDefaults override by executable name. Two Steam games using the same filename share that setting. Standalone DX12 uses a process override.
- Older packages containing both libraries can require an environment update on the next active launch. GameBridge backs up replaced DLLs inside the Wine environment. Close Steam and all games in that environment before updating.
- Optional DX8 and DX9 packaging reads matching DXVK DLLs from the VKD3D stage under `aarch64-windows` or `i386-windows`. DX8 requires DX9. The 32-bit path also requires the WoW64 translator and i386 Wine files. The MetalFX lab case requires the provider's XeSS bridge.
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

Renderer values are `automatic`, `ddraw`, `dx8`, `dx9`, `dx10`, `dx11`, `dx12` and `vulkan`. Other optional fields are `workerThreads`, `keepAFP`, `pipelineCache`, `maskGeometryShader` and `defaultFPSLimit`. Use game-specific flags only where supported. A store rule with executable names applies only if the selected filename matches. Invalid rules can prevent launch. Disable **Use game-specific launch rules** to compare with the default route or recover from an invalid file. Arguments saved in the profile remain in effect.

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

## Reproducing the checks

1. Run `python3 Tools/verify-offline.py --run` from this directory for the Swift and Python suites. These checks include compilation. They do not require game files.
2. The synthetic Windows lab defaults to a read-only plan. Its cases run serially when explicitly enabled. Start small, using a fresh output directory for each invocation. Use a trusted engine and LLVM-MinGW toolchain. Add `--allow-experimental` only for an experimental provider you intend to exercise.

```sh
python3 Tools/compatibility-lab.py
python3 Tools/compatibility-lab.py --build-only --toolchain "$MINGW_BIN" --output "$NEW_BUILD_DIR" --case platform
python3 Tools/compatibility-lab.py --execute --toolchain "$MINGW_BIN" --check "$CHECK" \
  --provider "$PROVIDER" --output "$NEW_RUN_DIR" --case platform
```

3. View the passive list and repeat `--case` to request only supported programs. Use `vectors` for 64-bit AVX and AVX2, and `ddraw` or `ddraw-x86` for the 2D renderer. For legacy 3D, `present8-x86`, `present9-x86` and `present9` exercise drawing and presentation. Use `readback11` to test a texture and `present11` to test shader compilation, geometry, colors and presentation. Add `-x86` for their 32-bit counterparts. The 64-bit `present12` case checks a moving quadrant across four frames. The packaged app runs this check only after a successful DirectX 12 texture test. `--share-prefix` reuses one private lab environment across tests. Use `--passes 2` to compare first and repeat launches. Execution without a case selection requests every case. GPU workloads can be demanding. The lab records phase, result, logs and available measurements in `report.json`. It never requests Steam or updates gameplay status.
4. After those checks, validate real Steam first-run setup, switching DX11 and DX12 in the same environment, and repeat gameplay on the target Mac. The lab cannot establish compatibility with a publisher's launcher, DRM, anti-cheat or online services.

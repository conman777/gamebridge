import Foundation
import XCTest
@testable import GameBridgeCore

final class CompatibilityPlanTests: XCTestCase {
    private func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("GameBridge plan \(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    // A synthetic file with one raw section and one normal or delayed import.
    private func pe(_ library: String, x86: Bool = false, delay: Bool = false) -> Data {
        var b = [UInt8](repeating: 0, count: 1024)
        func write(_ offset: Int, _ value: Int, _ width: Int = 4) {
            for index in 0..<width { b[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
        }
        write(0, 0x5a4d, 2); write(60, 64); write(64, 0x4550)
        write(68, x86 ? 0x14c : 0x8664, 2); write(70, 1, 2)
        let size = x86 ? 224 : 240
        write(84, size, 2); write(86, 2, 2); write(88, x86 ? 0x10b : 0x20b, 2)
        let directories = 88 + (x86 ? 96 : 112)
        let descriptor = directories + (delay ? 13 : 1) * 8
        write(directories - 4, 16); write(descriptor, 0x1000); write(descriptor + 4, delay ? 64 : 40)
        let section = 88 + size
        write(section + 12, 0x1000); write(section + 16, 512); write(section + 20, 512)
        if delay { write(512, 1) }
        write(512 + (delay ? 4 : 12), 0x1080)
        b.replaceSubrange(640..<(640 + library.utf8.count), with: library.utf8)
        return Data(b)
    }

    private func fixture(_ root: URL) throws -> BridgePaths {
        let provider = root.appendingPathComponent("provider")
        try FileManager.default.createDirectory(at: provider, withIntermediateDirectories: true)
        let files = ["wine", "wineserver", "dxmt/aarch64-windows/dxgi.dll", "vkd3d/aarch64-windows/dxgi.dll",
                     "vkd3d/aarch64-windows/libxess.dll"]
        let manifest = EngineProviderManifest(id: "native-wine-fex-dxmt", name: "Test", version: "1",
            architecture: "arm64", minOS: "14.0", rosettaRequired: false,
            wineRelativePath: "wine", wineserverRelativePath: "wineserver",
            components: files.map { EngineComponent(path: $0, sha256: String(repeating: "1", count: 64), executable: !$0.hasSuffix(".dll")) },
            environment: ["WINEDLLOVERRIDES": "mscoree,mshtml=;d3d11=b,n;dxgi=n,b"],
            relativeEnvironment: ["WINEDLLPATH": ["dxmt"]],
            graphicsCapabilities: ["dxmt-d3d11-metal", "vkd3d-d3d12-metal", "vulkan-metal"],
            prefixComponents: [EnginePrefixComponent(sourcePath: files[2], targetPath: "drive_c/windows/system32/dxgi.dll")])
        try JSONEncoder().encode(manifest).write(to: provider.appendingPathComponent("provider.json"))
        return BridgePaths(root: root, providerRoot: provider)
    }

    func testWindowsSteamIgnoresNativePoE2UntilA64BitWindowsBuildIsPresent() throws {
        let root = try workspace()
        let native = root.appendingPathComponent("Mac/steamapps")
        let windows = root.appendingPathComponent("Windows/steamapps")
        let mac = native.appendingPathComponent("common/Path of Exile 2")
        let win = windows.appendingPathComponent("common/Path of Exile 2")
        let fm = FileManager.default
        for folder in [mac.appendingPathComponent("PathOfExileClient.app"), mac.appendingPathComponent("Bundles2"), win] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let receipt = Data(#""AppState" { "appid" "2694490" "installdir" "Path of Exile 2" "StateFlags" "4" }"#.utf8)
        try receipt.write(to: native.appendingPathComponent(PoE2Setup.manifest))
        XCTAssertEqual(PoE2Setup.macGame(in: native)?.lastPathComponent, "Path of Exile 2")
        XCTAssertEqual(PoE2Setup.windowsInstallation(roots: [native, windows]).state, .notInstalled)
        let paths = BridgePaths(root: root)
        let nativePlan = try GameCompatibilityPlan.steam(PoE2Setup.profile, paths: paths, directory: mac)
        XCTAssertTrue(nativePlan.blockers.contains { $0.contains("Mac app") })
        try receipt.write(to: windows.appendingPathComponent(PoE2Setup.manifest))
        let executable = win.appendingPathComponent("PathOfExile_x64Steam.exe")
        try pe("d3d11.dll", x86: true).write(to: executable)
        XCTAssertEqual(PoE2Setup.windowsInstallation(roots: [windows]).state, .unavailable)
        try pe("d3d12.dll").write(to: executable)
        let detected = GameInstallationDiscovery.inspectWindows(profile: PoE2Setup.profile, libraryRoots: [native, windows])
        XCTAssertEqual(detected.state, .installed)
        let plan = try GameCompatibilityPlan.steam(PoE2Setup.profile, paths: paths, directory: win)
        XCTAssertEqual(plan.executable?.name, executable.lastPathComponent)
        XCTAssertEqual(plan.targets, [executable.lastPathComponent])
    }

    func testMacOnlyAppDoesNotHideASeparateWindowsLibrary() throws {
        let root = try workspace()
        let profile = try GameProfile(steamID: "11111", title: "Toy")
        let native = root.appendingPathComponent("Native/steamapps")
        let windows = root.appendingPathComponent("Windows/steamapps")
        for apps in [native, windows] {
            try FileManager.default.createDirectory(at: apps.appendingPathComponent("common/Toy/Toy.app"),
                                                    withIntermediateDirectories: true)
            try Data(#""AppState" { "appid" "11111" "installdir" "Toy" "StateFlags" "4" }"#.utf8)
                .write(to: apps.appendingPathComponent("appmanifest_11111.acf"))
        }
        XCTAssertFalse(GameInstallationDiscovery.inspectWindows(profile: profile, libraryRoots: [native]).isInstalled)
        try pe("d3d11.dll").write(to: windows.appendingPathComponent("common/Toy/Toy.exe"))
        let result = GameInstallationDiscovery.inspectWindows(profile: profile, libraryRoots: [native, windows])
        XCTAssertTrue(result.isInstalled)
        XCTAssertTrue(result.directory?.contains("/Windows/") == true)
    }

    func testBoundedPEInspectionHandlesOrdinaryAndDelayedImportsWithoutExecuting() throws {
        let root = try workspace()
        let file = root.appendingPathComponent("Example.exe")
        try pe("D3D12.DLL").write(to: file)
        let game = try WindowsExecutable.inspect(file)
        XCTAssertEqual(game.architecture, .x64)
        XCTAssertEqual(game.imports, ["d3d12.dll"])
        try pe("D3D9.dll", x86: true, delay: true).write(to: file)
        let old = try WindowsExecutable.inspect(file)
        XCTAssertEqual(old.architecture, .x86)
        XCTAssertEqual(old.imports, ["d3d9.dll"])
        var malformed = pe("d3d11.dll")
        malformed.replaceSubrange(524..<528, with: [255, 255, 255, 255])
        try malformed.write(to: file)
        XCTAssertThrowsError(try WindowsExecutable.inspect(file))
        try malformed.prefix(104).write(to: file)
        XCTAssertThrowsError(try WindowsExecutable.inspect(file))
        let link = root.appendingPathComponent("Link.exe")
        try pe("D3D11.dll").write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try WindowsExecutable.inspect(link))
    }

    func testAutoRouteAndOverridesUseDifferentDXGIsWithoutTouchingGameDirectory() throws {
        let root = try workspace(), paths = try fixture(root)
        let game = root.appendingPathComponent("Example-Win64-Shipping.exe")
        try pe("d3d12.dll").write(to: game)
        let script = root.appendingPathComponent("installscript.vdf")
        try Data("untouched".utf8).write(to: script)
        let profile = try GameProfile(steamID: "987654", title: "Independent fixture")
        let automatic = try GameCompatibilityPlan.steam(profile, paths: paths, directory: root)
        XCTAssertEqual(automatic.renderer, .dx12)
        XCTAssertEqual(automatic.executable?.engine, "Unreal Engine")
        XCTAssertTrue(automatic.steamInstallScript)
        let provider = try XCTUnwrap(paths.providerManifest)
        XCTAssertEqual(provider.installedComponents.first?.sourcePath, "vkd3d/aarch64-windows/dxgi.dll")
        XCTAssertTrue(automatic.overrides(for: provider).first?.contains("native") == true)
        let dx11 = try GameProfile(steamID: profile.id, title: profile.title, renderer: .dx11)
        let other = try GameCompatibilityPlan.steam(dx11, paths: paths, directory: root)
        XCTAssertTrue(other.overrides(for: provider).first?.contains("builtin") == true)
        XCTAssertNotEqual(automatic.cacheKey, other.cacheKey)
        let plan = CommandPlan.plannedGame(paths, profile: profile, plan: automatic)
        let overrides = try XCTUnwrap(plan.environment["WINEDLLOVERRIDES"])
        XCTAssertTrue(overrides.contains("*dxgi=b,n"))
        XCTAssertFalse(overrides.contains(";dxgi="))
        XCTAssertTrue(plan.arguments.contains("-applaunch"))
        XCTAssertEqual(try Data(contentsOf: script), Data("untouched".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("shader-cache").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.prefix.path))
    }

    func testStandaloneDX12UsesProcessOverrideEvenWithoutARegistrySafeFilename() throws {
        let root = try workspace()
        let file = root.appendingPathComponent("試験.exe")
        try pe("d3d12.dll").write(to: file)
        let preview = try GameCompatibilityPlan.standalone(file, paths: BridgePaths(root: root))
        XCTAssertEqual(preview.renderer, .dx12)
        XCTAssertTrue(preview.backend.isEmpty)
        let paths = try fixture(root).standalone(file)
        let plan = try GameCompatibilityPlan.standalone(file, paths: paths)
        let provider = try XCTUnwrap(paths.providerManifest)
        XCTAssertTrue(plan.blockers.isEmpty)
        XCTAssertTrue(plan.overrides(for: provider).isEmpty)
        XCTAssertTrue(provider.installedComponents.contains { $0.targetPath == "drive_c/windows/system32/libxess.dll" })
        let command = CommandPlan.configured(paths, arguments: [file.path], plan: plan, directory: root)
        XCTAssertEqual(command.workingDirectory, root)
        XCTAssertTrue(command.environment["WINEDLLOVERRIDES"]?.split(separator: ";").contains("dxgi=n") == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.prefix.path))
    }

    func testNativeX86PreviewDoesNotPromise64BitRendering() throws {
        let root = try workspace(), paths = try fixture(root)
        let file = root.appendingPathComponent("Old.exe")
        try pe("d3d11.dll", x86: true).write(to: file)
        let preview = try GameCompatibilityPlan.standalone(file, paths: paths)
        XCTAssertTrue(preview.backend.isEmpty)
        XCTAssertTrue(preview.blockers.contains { $0.contains("x86 translator") })
    }

    func testDirectDrawImportDoesNotAutomaticallyDisable3D() throws {
        let root = try workspace(), paths = try fixture(root)
        let file = root.appendingPathComponent("Classic.exe")
        try pe("ddraw.dll").write(to: file)
        let automatic = try GameCompatibilityPlan.standalone(file, paths: paths)
        XCTAssertEqual(automatic.renderer, .automatic)
        XCTAssertTrue(automatic.warnings.contains { $0.contains("DirectDraw") })
        let unsupported = try GameCompatibilityPlan.standalone(file, paths: paths, renderer: .ddraw)
        XCTAssertTrue(unsupported.blockers.contains { $0.contains("DirectDraw 2D") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.prefix.path))
    }

    func testVersionedRulesRejectPathsAndRespectExplicitArguments() throws {
        let root = try workspace(), paths = try fixture(root)
        let json = root.appendingPathComponent("compatibility.json")
        let game = try GameProfile(steamID: "147", title: "Custom", launchArguments: ["-threads", "7", "-dx11"])
        try Data(#"{"version":1,"games":{"147":{"renderer":"dx12","workerThreads":3,"executables":["Demo.exe"]}}}"#.utf8).write(to: json)
        let plan = try GameCompatibilityPlan.steam(game, paths: paths)
        XCTAssertEqual(plan.renderer, .dx11)
        XCTAssertEqual(plan.arguments, game.launchArguments)
        for invalid in ["../Demo.exe", "steam.exe", "folder\\name.exe", "bad;file.exe"] {
            let entry = GameRule(executables: [invalid])
            let object = ["147": entry]
            let data = try JSONEncoder().encode(object)
            try Data("{\"version\":1,\"games\":\(String(decoding: data, as: UTF8.self))}".utf8).write(to: json)
            XCTAssertThrowsError(try GameCompatibilityPlan.steam(game, paths: paths))
        }
    }

    func testPrerequisitesAndStandaloneIsolationArePassiveEvenInSafeMode() async throws {
        let root = try workspace(), base = try fixture(root)
        let file = root.appendingPathComponent("First.exe")
        try pe("VCRUNTIME140.dll").write(to: file)
        let paths = base.standalone(file)
        XCTAssertNotEqual(paths.prefix, base.prefix)
        XCTAssertNotEqual(paths.prefix, base.standalone(root.appendingPathComponent("Second.exe")).prefix)
        let plan = try GameCompatibilityPlan.standalone(file, paths: paths)
        XCTAssertEqual(plan.missingLibraries, ["vcruntime140.dll"])
        XCTAssertEqual(GamePrerequisites.package(for: "vcruntime140.dll", arch: .x64), .vcX64)
        XCTAssertEqual(GamePrerequisites.package(for: "d3dx9_43.dll", arch: .x86), .directXJune2010)
        XCTAssertNil(GamePrerequisites.package(for: "../d3dx9_43.dll", arch: .x86))
        try Data([1]).write(to: root.appendingPathComponent("vcruntime140.dll"))
        XCTAssertTrue(try GameCompatibilityPlan.standalone(file, paths: paths).missingLibraries.isEmpty)
        do {
            _ = try await BridgeService(paths: paths).launchExecutable(file)
            XCTFail("Safe mode must precede any setup")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Safe mode")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.prefix.path))
    }

    func testSteamScriptHintsAreReadOnlyAndDoNotExposeCommands() throws {
        let root = try workspace()
        let script = root.appendingPathComponent("installscript.vdf")
        let contents = Data(#" "InstallScript" { "Registry" {} "Run Process" { "Setup" { "Process 1" "%INSTALLDIR%\\DXSETUP.exe" "Command 1" "ignored" } } } "#.utf8)
        try contents.write(to: script)
        let message = try XCTUnwrap(GameInstallationDiscovery.firstRunSummary(in: root))
        XCTAssertTrue(message.contains("DirectX"))
        XCTAssertTrue(message.contains("registry settings"))
        XCTAssertFalse(message.contains("ignored"))
        XCTAssertEqual(try Data(contentsOf: script), contents)
    }

    func testFrameCaptureAndConservativeCPUAreOptInAndInstallPlansAreNeutral() throws {
        let root = try workspace(), paths = try fixture(root)
        let game = try GameProfile(steamID: "4455", title: "Measured", renderer: .dx11,
                                   conservativeCPU: true, recordFrames: true)
        let plan = try GameCompatibilityPlan.steam(game, paths: paths)
        let log = root.appendingPathComponent("test.log")
        let play = CommandPlan.plannedGame(paths, profile: game, plan: plan, log: log)
        XCTAssertEqual(play.environment["DXMT_FRAME_TELEMETRY_PATH"], log.path + ".csv")
        XCTAssertEqual(play.environment["FEX_X87REDUCEDPRECISION"], "0")
        let install = CommandPlan.plannedGame(paths, profile: game, plan: plan, install: true, log: log)
        XCTAssertNotEqual(install.environment["DXMT_FRAME_TELEMETRY_PATH"], log.path + ".csv")
        XCTAssertEqual(install.environment["FEX_X87REDUCEDPRECISION"], "1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))
    }

    func testInstallerAndGameShareOnlyTheSelectedEnvironment() throws {
        let root = try workspace(), base = try fixture(root)
        let setup = WindowsProgram(file: root.appendingPathComponent("Setup.exe"))
        var game = WindowsProgram(file: root.appendingPathComponent("Game-Win64-Shipping.exe"), renderer: .dx11)
        try pe("d3d11.dll").write(to: game.executable)
        XCTAssertNotEqual(game.environmentKey, setup.environmentKey)
        game.environmentAnchor = setup.environmentAnchor
        let paths = base.standalone(game.environmentAnchor)
        XCTAssertEqual(paths.prefix, base.standalone(setup.executable).prefix)
        let plan = try game.preview(paths: paths)
        XCTAssertEqual(plan.suggestedRendererArgument, "-dx11")
        XCTAssertTrue(plan.arguments.isEmpty)
        game.arguments = ["-dx12", "spaces $(literal)"]
        let explicit = try game.preview(paths: paths)
        XCTAssertNil(explicit.suggestedRendererArgument)
        XCTAssertEqual(explicit.arguments, game.arguments)
        XCTAssertEqual(explicit.renderer, .dx12)
        let store = WindowsProgramStore(root: root)
        try store.replace([], with: [setup, game])
        XCTAssertEqual(try store.load(), [setup, game])
        XCTAssertThrowsError(try store.replace([], with: []))
        try store.replace([setup, game], with: [game])
        XCTAssertEqual(try store.load().first?.environmentKey, setup.environmentKey)
        XCTAssertTrue(FileManager.default.fileExists(atPath: game.executable.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.prefix.path))
    }

    func testLocalStoreManifestsNeverExecuteCommandsOrGuessAnOutsideRoot() throws {
        let root = try workspace()
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        let file = bin.appendingPathComponent("Game.exe")
        try pe("d3d11.dll").write(to: file)
        let gog = root.appendingPathComponent("goggame-123.info")
        let metadata = #"{"name":"Example","playTasks":[{"isPrimary":true,"type":"FileTask","path":"bin\\Game.exe","arguments":"--ignored","workingDir":""}]}"#
        try Data(metadata.utf8).write(to: gog)
        let game = try LocalGameImport.read(gog)
        XCTAssertEqual(game.executable.path, file.resolvingSymlinksInPath().path)
        XCTAssertEqual(game.directory.path, root.resolvingSymlinksInPath().path)
        XCTAssertEqual(game.source, "GOG")
        XCTAssertTrue(game.arguments.isEmpty)
        XCTAssertNotNil(game.importNote)
        let epic = root.appendingPathComponent("example.item")
        try Data(#"{"LaunchExecutable":"bin/Game.exe","DisplayName":"Epic fixture","InstallLocation":"/outside","LaunchCommand":"ignored"}"#.utf8).write(to: epic)
        XCTAssertThrowsError(try LocalGameImport.read(epic))
        let imported = try LocalGameImport.read(epic, epicGameDirectory: root)
        XCTAssertEqual(imported.executable, game.executable)
        XCTAssertEqual(imported.directory.path, bin.resolvingSymlinksInPath().path)
        XCTAssertTrue(imported.arguments.isEmpty)
        try Data(#"{"LaunchExecutable":"bin/Game.exe","bCanRunOffline":false}"#.utf8).write(to: epic)
        XCTAssertThrowsError(try LocalGameImport.read(epic, epicGameDirectory: root))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: bin)
        for bad in ["../Game.exe", "/bin/Game.exe", "C:\\Game.exe", "linked/Game.exe", "bin/Game.exe:zone"] {
            try JSONSerialization.data(withJSONObject: ["playTasks": [["isPrimary": true, "path": bad]]]).write(to: gog)
            XCTAssertThrowsError(try LocalGameImport.read(gog))
        }
    }

    func testUnitySuggestionAndInvalidShortcutLibraryArePassive() throws {
        let root = try workspace()
        let file = root.appendingPathComponent("Fixture.exe")
        try pe("unityplayer.dll").write(to: file)
        let program = WindowsProgram(file: file, renderer: .vulkan)
        XCTAssertEqual(try program.preview(paths: BridgePaths(root: root)).suggestedRendererArgument, "-force-vulkan")
        let store = WindowsProgramStore(root: root)
        let invalid = Data(#"{"version":99,"programs":[]}"#.utf8)
        let fileOnDisk = root.appendingPathComponent("programs.json")
        try invalid.write(to: fileOnDisk)
        XCTAssertThrowsError(try store.replace([], with: [program]))
        XCTAssertEqual(try Data(contentsOf: fileOnDisk), invalid)
    }

    func testX86DXMTRequiresTheCompleteTranslatorAndPrefixLayout() throws {
        let root = try workspace(), paths = try fixture(root)
        let file = root.appendingPathComponent("Legacy.exe")
        try pe("d3d11.dll", x86: true).write(to: file)
        let base = try XCTUnwrap(paths.providerManifest)
        let dlls = ["d3d10core.dll", "d3d11.dll", "dxgi.dll", "winemetal.dll"]
        let copies = dlls.map { EnginePrefixComponent(sourcePath: "dxmt/i386-windows/" + $0,
                                                      targetPath: "drive_c/windows/syswow64/" + $0) }
            + [EnginePrefixComponent(sourcePath: "fex/libwow64fex.dll", targetPath: "drive_c/windows/system32/libwow64fex.dll")]
        func manifest(_ prefix: [EnginePrefixComponent]) -> EngineProviderManifest {
            EngineProviderManifest(id: base.id, name: base.name, version: "2", architecture: "arm64", minOS: "14.0",
                rosettaRequired: false, wineRelativePath: "wine", wineserverRelativePath: "wineserver",
                components: base.components + copies.map { EngineComponent(path: $0.sourcePath, sha256: String(repeating: "f", count: 64)) },
                graphicsCapabilities: base.graphicsCapabilities + ["dxmt-d3d11-metal-x86"], prefixComponents: prefix,
                registryEntries: [EngineRegistryEntry(key: #"HKLM\Software\Microsoft\Wow64\x86"#, valueName: nil,
                                                      value: "libwow64fex.dll", type: "REG_SZ")])
        }
        XCTAssertThrowsError(try manifest(Array(copies.dropFirst())).validated())
        try JSONEncoder().encode(manifest(copies)).write(to: paths.runtime.appendingPathComponent("provider.json"))
        let result = try GameCompatibilityPlan.standalone(file, paths: paths)
        XCTAssertEqual(result.backend, "dxmt-d3d11-metal-x86")
        XCTAssertTrue(result.blockers.isEmpty)
    }

    func testStoreRulesAreOptOutAndTheReportOmitsPrivateLaunchData() throws {
        let root = try workspace(), paths = try fixture(root)
        let game = root.appendingPathComponent("PrivateName.exe")
        try pe("d3d11.dll").write(to: game)
        let local = root.appendingPathComponent("compatibility.json")
        let rules = #"{"version":1,"games":{"gog-135":{"renderer":"dx12","executables":["PrivateName.exe"]},"epic-Sample":{"renderer":"dx11"}}}"#
        try Data(rules.utf8).write(to: local)
        var program = WindowsProgram(file: game)
        program.storeKey = "gog-135"
        program.arguments = ["-private", "private-value"]
        let plan = try program.preview(paths: paths)
        XCTAssertEqual(plan.renderer, .dx12)
        let report = try plan.communityReport()
        XCTAssertTrue(report.contains("gog-135"))
        XCTAssertFalse(report.contains("PrivateName"))
        XCTAssertFalse(report.contains("private-value"))
        XCTAssertFalse(report.contains(root.path))
        XCTAssertFalse(report.contains(plan.cacheKey))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(report.utf8)) as? [String: Any])
        XCTAssertEqual(parsed["gameplayVerified"] as? Bool, false)
        program.useGameRules = false
        XCTAssertEqual(try program.preview(paths: paths).renderer, .dx11)
        program.useGameRules = true
        program.storeKey = "epic-Sample"
        XCTAssertEqual(try program.preview(paths: paths).renderer, .dx11)
        program.storeKey = "epic-../not-an-id"
        XCTAssertThrowsError(try program.preview(paths: paths))
        try Data("malformed".utf8).write(to: local)
        let steam = try GameProfile(steamID: "730", title: "Game", useGameRules: false)
        let plain = try GameCompatibilityPlan.steam(steam, paths: paths)
        XCTAssertFalse(plain.arguments.contains("-threads"))
        XCTAssertFalse(plain.arguments.contains("+fps_max"))
        XCTAssertThrowsError(try GameCompatibilityPlan.steam(.cs2, paths: paths))
    }

    func testOldProfilesAndD3D12AliasesStillWork() throws {
        let data = Data(#"{"steamID":"123","title":"Legacy","requiredGraphicsCapabilities":["dxmt-d3d12-metal"]}"#.utf8)
        let old = try JSONDecoder().decode(GameProfile.self, from: data)
        XCTAssertEqual(old.renderer, .automatic)
        XCTAssertNil(GameCompatibilityPlan.requirementIssue(old, capabilities: ["vkd3d-d3d12-metal"]))
        XCTAssertNotNil(GameCompatibilityPlan.requirementIssue(old, capabilities: ["dxmt-d3d11-metal"]))
        let game = try GameProfile(steamID: "123", title: "Test", renderer: .vulkan)
        XCTAssertEqual(try JSONDecoder().decode(GameProfile.self, from: JSONEncoder().encode(game)), game)
    }
}

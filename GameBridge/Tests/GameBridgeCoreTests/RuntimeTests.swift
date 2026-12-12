import XCTest
@testable import GameBridgeCore

final class RuntimeTests: XCTestCase {
    func testDiagnosisPrefersSpecificCpuAndGpuFailuresOverSetupNoise() {
        for symptom in ["Unhandled exception: illegal instruction", "STATUS_ILLEGAL_INSTRUCTION", "code 0xC000001D"] {
            XCTAssertTrue(LaunchDiagnosis.hint(for: "steamservice.exe\n" + symptom)?.contains("AVX2") == true)
        }
        XCTAssertTrue(LaunchDiagnosis.hint(for: "Failed to create MTLResidencySet")?.contains("DirectX 11") == true)
        XCTAssertTrue(LaunchDiagnosis.hint(for: "VK_ERROR_DEVICE_LOST")?.contains("GPU") == true)
        XCTAssertNil(LaunchDiagnosis.hint(for: "AVX2 supported. Loaded Vulkan."))
    }

    func temporaryPaths() throws -> BridgePaths {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("GameBridge tests ' $() \(UUID().uuidString)")
        let paths = BridgePaths(root: root)
        try paths.prepareDirectories()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return paths
    }
    func testRequiresPreparedSteam() throws {
        let paths = try temporaryPaths()
        XCTAssertThrowsError(try CommandPlan.steam(paths, action: .playCS2))
        XCTAssertThrowsError(try CommandPlan.game(paths, profile: .cs2))
        XCTAssertThrowsError(try CommandPlan.game(paths, profile: .cs2, install: true))
    }
    func testInterruptedDownloadRetriesOnlyOnceAndPublishesOnlyVerifiedBytes() async throws {
        let root = try temporaryPaths().root
        let cached = root.appendingPathComponent("steam cache")
        try Data("old".utf8).write(to: cached)
        var attempts = [URL]()
        try await Download.stageDownload(to: cached, expectedHash: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad") { file in
            XCTAssertEqual(try Data(contentsOf: cached), Data("old".utf8))
            if let abandoned = attempts.first {
                XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned.path))
                XCTAssertNotEqual(abandoned, file)
            }
            attempts.append(file)
            if attempts.count == 1 {
                try Data("partial".utf8).write(to: file)
                throw URLError(.networkConnectionLost)
            }
            try Data("abc".utf8).write(to: file)
        }
        XCTAssertEqual(attempts.count, 2)
        XCTAssertEqual(try Data(contentsOf: cached), Data("abc".utf8))
        XCTAssertTrue(attempts.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        try await Download.fetch(URL(string: "https://example.invalid/never-requested")!, to: cached,
                                 expectedHash: Download.sha256(cached))
    }
    func testDownloadKeepsOldFileAndOriginalErrorWhenStagingFails() async throws {
        let root = try temporaryPaths().root
        let cached = root.appendingPathComponent("steam cache")
        try Data("old".utf8).write(to: cached)
        for failure in ["checksum", "cancelled", "missing", "offline"] {
            var attempts = 0
            do {
                try await Download.stageDownload(to: cached, expectedHash: String(repeating: "a", count: 64)) { file in
                    attempts += 1
                    if failure == "missing" { throw CocoaError(.fileReadNoSuchFile) }
                    if failure == "offline" { throw URLError(.timedOut) }
                    try Data("incomplete".utf8).write(to: file)
                    if failure == "cancelled" { throw CancellationError() }
                }
                XCTFail("Expected the transfer to fail")
            } catch let error as BridgeError {
                XCTAssertEqual(failure, "checksum")
                XCTAssertTrue(error.message.contains("checksum"))
            } catch is CancellationError { XCTAssertEqual(failure, "cancelled") }
            catch let error as CocoaError {
                XCTAssertEqual(failure, "missing")
                XCTAssertEqual(error.code, .fileReadNoSuchFile)
            } catch let error as URLError {
                XCTAssertEqual(failure, "offline")
                XCTAssertEqual(error.code, .timedOut)
            }
            XCTAssertEqual(attempts, failure == "offline" ? 2 : 1)
            XCTAssertEqual(try Data(contentsOf: cached), Data("old".utf8))
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".download-") })
        }
    }
    func testChecksumsUseBoundedRegularFilesAndRejectRedirectedInputs() throws {
        let paths = try temporaryPaths()
        let file = paths.root.appendingPathComponent("checksum fixture")
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(try Download.sha256(file, maxBytes: 3),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertThrowsError(try Download.sha256(file, maxBytes: 2))
        XCTAssertThrowsError(try Download.sha256(file, maxBytes: 0))
        XCTAssertThrowsError(try Download.sha256(paths.root))
        let alias = paths.root.appendingPathComponent("redirected fixture")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        XCTAssertThrowsError(try Download.sha256(alias))
        XCTAssertEqual(try Data(contentsOf: file), Data("abc".utf8))
        try Data().write(to: file)
        XCTAssertEqual(try Download.sha256(file),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }
    private func writeExecutableHeader(to url: URL) throws {
        var bytes = Data(repeating: 0, count: 512)
        bytes.replaceSubrange(0..<2, with: [0x4d, 0x5a])
        bytes[60] = 64
        bytes.replaceSubrange(64..<68, with: [0x50, 0x45, 0, 0])
        try bytes.write(to: url)
    }

    private func markSteamPrepared(_ paths: BridgePaths) throws {
        try FileManager.default.createDirectory(at: paths.steam.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeExecutableHeader(to: paths.steam)
        try Data("synthetic registry".utf8).write(to: paths.prefix.appendingPathComponent("system.reg"))
        let receipt = PrefixReceipt(schemaVersion: 1, providerID: "wine-staging-11.17", providerVersion: "11.17", createdAt: Date())
        try JSONEncoder().encode(receipt).write(to: paths.prefix.appendingPathComponent(".gamebridge-ready"))
    }
    func testPartialSteamDirectoryCanBeRepairedWithoutReplacingTheDirectory() throws {
        let paths = try temporaryPaths()
        let steam = paths.steam.deletingLastPathComponent()
        let steamApps = steam.appendingPathComponent("steamapps")
        try FileManager.default.createDirectory(at: steamApps, withIntermediateDirectories: true)
        let installedGame = steamApps.appendingPathComponent("existing-game")
        try Data("fixture".utf8).write(to: installedGame)
        XCTAssertFalse(paths.steamInstalled)
        try Data().write(to: paths.steam)
        XCTAssertFalse(paths.steamInstalled)

        let staged = paths.root.appendingPathComponent("staged-steam")
        let executable = staged.appendingPathComponent("steam.exe")
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        try writeExecutableHeader(to: executable)
        let component = staged.appendingPathComponent("component.dll")
        try Data("verified component".utf8).write(to: component)

        try BridgeService.publishSteamClient(from: staged, into: steam)
        XCTAssertTrue(paths.steamInstalled)
        XCTAssertEqual(try Data(contentsOf: installedGame), Data("fixture".utf8))
        XCTAssertEqual(try Data(contentsOf: steam.appendingPathComponent("component.dll")), Data("verified component".utf8))
        XCTAssertThrowsError(try BridgeService.publishSteamClient(from: staged, into: steam))
    }

    func testProviderDLLOverridesMergeByDLLName() throws {
        let paths = try temporaryPaths()
        try FileManager.default.createDirectory(at: paths.runtime, withIntermediateDirectories: true)
        let provider = EngineProviderManifest(id: "test-provider", name: "Fixture", version: "1",
            architecture: "arm64", minOS: "14.0", rosettaRequired: false,
            wineRelativePath: "bin/wine", wineserverRelativePath: "bin/wineserver", components: [
                EngineComponent(path: "bin/wine", sha256: String(repeating: "0", count: 64), executable: true),
                EngineComponent(path: "bin/wineserver", sha256: String(repeating: "0", count: 64), executable: true),
            ], environment: ["WINEDLLOVERRIDES": "d3d11,dxgi=n,b;NVAPI.dll=d;d3d11=b"])
        try JSONEncoder().encode(provider).write(to: paths.runtime.appendingPathComponent("provider.json"))
        let plan = CommandPlan.wine(paths, arguments: [])
        XCTAssertEqual(plan.environment["WINEDLLOVERRIDES"],
                       "sl.interposer=;gameoverlayrenderer,gameoverlayrenderer64=;nvapi64,nvngx=;dxgi=n,b;NVAPI.dll=d;d3d11=b")
        XCTAssertEqual(plan.environment["FEX_HOSTFEATURES"], "disableafp")
        XCTAssertEqual(plan.environment["FEX_VECTORTSOENABLED"], "0")
        XCTAssertEqual(plan.environment["FEX_HALFBARRIERTSOENABLED"], "1")
    }

    func testPreparedPrefixRepairsDLLAndUsesOneRuntimeInspectionAcrossRegistryWrites() async throws {
        let base = try temporaryPaths()
        let provider = base.root.appendingPathComponent("provider")
        let paths = BridgePaths(root: base.root, providerRoot: provider)
        let bin = provider.appendingPathComponent("bin")
        let system32 = paths.prefix.appendingPathComponent("drive_c/windows/system32")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: system32, withIntermediateDirectories: true)

        let fixtures = [
            ("libarm64ecfex.dll", #"HKLM\Software\Microsoft\Wow64\amd64"#),
            ("libwow64fex.dll", #"HKLM\Software\Microsoft\Wow64\x86"#),
        ]
        // No real Wine or Steam is invoked. On the first registry command, mutate
        // an unrelated inventory entry so any second full inspection would fail.
        let wine = #"""
        #!/bin/sh
        if [ "$1" = wineboot ]; then printf 'WINE REGISTRY Version 2\n' > "$WINEPREFIX/system.reg"; exit 0; fi
        case "$3" in
          *amd64) arch=amd64 ;;
          *x86) arch=x86 ;;
          *) exit 11 ;;
        esac
        printf '[Software\\\\Microsoft\\\\Wow64\\\\%s] 0\n@="%s"\n\n' "$arch" "$8" >> "$WINEPREFIX/system.reg"
        printf changed > "$WINEPREFIX/../../provider/inventory.dat"
        """#
        var components: [EngineComponent] = []
        for (path, content) in [("bin/wine", wine), ("bin/wineserver", "#!/bin/sh\nexit 0\n"),
                                ("inventory.dat", "original")] + fixtures.map({ ($0.0, $0.0) }) {
            let file = provider.appendingPathComponent(path)
            try Data(content.utf8).write(to: file)
            let executable = path.hasPrefix("bin/")
            if executable { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path) }
            components.append(EngineComponent(path: path, sha256: try Download.sha256(file), executable: executable))
        }
        let manifest = EngineProviderManifest(id: "wine-staging-11.17", name: "Fixture", version: "1",
            architecture: "arm64", minOS: "14.0", rosettaRequired: false,
            wineRelativePath: "bin/wine", wineserverRelativePath: "bin/wineserver", components: components,
            prefixComponents: fixtures.map { EnginePrefixComponent(sourcePath: $0.0, targetPath: "drive_c/windows/system32/" + $0.0) },
            registryEntries: fixtures.map { EngineRegistryEntry(key: $0.1, valueName: nil, value: $0.0, type: "REG_SZ") })
        try JSONEncoder().encode(manifest).write(to: provider.appendingPathComponent("provider.json"))
        let receipt = PrefixReceipt(schemaVersion: 1, providerID: manifest.id, providerVersion: manifest.version, createdAt: Date())
        try JSONEncoder().encode(receipt).write(to: paths.prefix.appendingPathComponent(".gamebridge-ready"))
        try Data("original registry".utf8).write(to: paths.prefix.appendingPathComponent("system.reg"))
        try Data("old DLL".utf8).write(to: system32.appendingPathComponent(fixtures[0].0))
        let service = BridgeService(paths: paths, policy: RuntimePolicy(safeMode: false))
        XCTAssertTrue(paths.prefixReady)
        XCTAssertThrowsError(try service.verifyPreparedPrefix())

        try await service.preparePrefix()

        XCTAssertNoThrow(try service.verifyPreparedPrefix())
        for (file, _) in fixtures {
            XCTAssertEqual(try Data(contentsOf: system32.appendingPathComponent(file)), Data(file.utf8))
        }
        XCTAssertEqual(service.runtimeInspection().state, .invalid)
    }

    func testStopServerPropagatesRealExitOneAndDoesNotWait() async throws {
        let paths = try temporaryPaths()
        let server = paths.wineserver
        try FileManager.default.createDirectory(at: server.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        case "$1" in
            -k) printf 'cannot open prefix lock'; exit 1 ;;
            -w) touch "$WINEPREFIX/wait-ran"; exit 0 ;;
        esac
        """
        try Data(script.utf8).write(to: server)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: server.path)
        try FileManager.default.createDirectory(at: paths.prefix, withIntermediateDirectories: true)
        do {
            try await BridgeService(paths: paths).stopPrefixServer(environment: ["WINEPREFIX": paths.prefix.path])
            XCTFail("Expected a real stop failure to abort the update.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("cannot open prefix lock"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.prefix.appendingPathComponent("wait-ran").path))
    }

    func testSelectedGameUsesSteamIDAsLiteralArgument() throws {
        let paths = try temporaryPaths()
        try markSteamPrepared(paths)
        let profile = try GameProfile(steamID: "570", title: "Name $(literal)", installDirectory: "/Games/-insecure; literal")
        let play = try CommandPlan.game(paths, profile: profile)
        XCTAssertEqual(play.arguments, [paths.steam.path] + CommandPlan.steamGameFlags + ["-applaunch", "570"])
        let install = try CommandPlan.game(paths, profile: profile, install: true)
        XCTAssertEqual(install.arguments, [paths.steam.path] + CommandPlan.steamBaseFlags + ["steam://install/570"])
        XCTAssertEqual(try CommandPlan.game(paths, profile: .cs2).arguments,
                       [paths.steam.path] + CommandPlan.steamGameFlags + ["-applaunch", "730", "+fps_max", "120"])
        XCTAssertEqual(try CommandPlan.game(paths, profile: .cs2, install: true).arguments,
                       [paths.steam.path] + CommandPlan.steamBaseFlags + ["steam://install/730"])
    }
    func testPathOfExileVulkanDefaultsApplyOnlyToGameplay() throws {
        let paths = try temporaryPaths()
        try markSteamPrepared(paths)
        let profile = try XCTUnwrap(GameCatalog.entry(steamID: "2694490")?.profile)
        let processEnvironment = ProcessInfo.processInfo.environment
        let geometry = "WINE_VULKAN_MASK_UNSUPPORTED_GEOMETRY_SHADER"
        let fifo = "WINE_VULKAN_FORCE_FIFO"
        let mode = "WINE_VULKAN_FORCE_PRESENT_MODE"

        let play = try CommandPlan.game(paths, profile: profile).environment
        XCTAssertEqual(play[geometry], processEnvironment[geometry] ?? "1")
        XCTAssertEqual(play[fifo], processEnvironment[fifo])
        XCTAssertEqual(play[mode], processEnvironment[mode])

        let cs2 = try CommandPlan.game(paths, profile: .cs2).environment
        let install = try CommandPlan.game(paths, profile: profile, install: true).environment
        for key in [geometry, fifo, mode] {
            XCTAssertEqual(cs2[key], processEnvironment[key])
            XCTAssertEqual(install[key], processEnvironment[key])
        }
    }

    func testRuntimeAndCacheSelectionUseLiteralPathsWithoutDisplayOverrides() throws {
        let original = try temporaryPaths()
        let override = original.root.appendingPathComponent("Selected runtime ' $(literal)/bin/wine")
        let cache = original.root.appendingPathComponent("Shader cache ' $(literal)")
        let paths = BridgePaths(root: original.root, wineOverride: override, shaderCache: cache)
        let plan = CommandPlan.wine(paths, arguments: ["--version"])
        XCTAssertEqual(plan.executable, override)
        XCTAssertEqual(plan.arguments, ["--version"])
        XCTAssertEqual(plan.environment["WINEPREFIX"], original.prefix.path)
        XCTAssertEqual(plan.environment["PATH"], override.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin")
        XCTAssertEqual(plan.environment["DXMT_SHADER_CACHE_PATH"], cache.path)
        let mesaCache = cache.appendingPathComponent("mesa", isDirectory: true)
        XCTAssertEqual(plan.environment["MESA_SHADER_CACHE_DIR"], mesaCache.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path), "Planning must not create shader caches.")
        XCTAssertEqual(plan.environment["DXMT_LOG_LEVEL"], "error")
        XCTAssertNil(plan.environment["DYLD_INSERT_LIBRARIES"])
        XCTAssertEqual(plan.environment["ROSETTA_ADVERTISE_AVX"], "1")
        XCTAssertEqual(plan.environment["WINEDLLOVERRIDES"], "sl.interposer=;gameoverlayrenderer,gameoverlayrenderer64=;nvapi,nvapi64,nvngx=")
        let defaultPlan = CommandPlan.wine(original, arguments: [])
        XCTAssertEqual(defaultPlan.executable, original.runtime.appendingPathComponent("\(RuntimeSpec.bundleName)/Contents/Resources/wine/bin/wine"))
        XCTAssertNil(defaultPlan.environment["DXMT_SHADER_CACHE_PATH"])
        XCTAssertNil(defaultPlan.environment["MESA_SHADER_CACHE_DIR"])
        XCTAssertNil(defaultPlan.environment["VKD3D_SHADER_CACHE_PATH"])
        XCTAssertEqual(defaultPlan.environment["DXMT_LOG_LEVEL"], "error")
        let changedKeys = Set(plan.environment.keys).filter { plan.environment[$0] != defaultPlan.environment[$0] }
        XCTAssertEqual(Set(changedKeys), ["PATH", "DXMT_SHADER_CACHE_PATH", "MESA_SHADER_CACHE_DIR", "VKD3D_SHADER_CACHE_PATH"])
    }
    func testSteamLaunchKeepsPathsAsSingleArgumentsAndPreservesAuthentication() throws {
        let paths = try temporaryPaths()
        try markSteamPrepared(paths)
        let plan = try CommandPlan.steam(paths, action: .playCS2)
        XCTAssertEqual(plan.arguments, [paths.steam.path] + CommandPlan.steamGameFlags + ["-applaunch", "730", "+fps_max", "120"])
        XCTAssertEqual(plan.environment["WINEPREFIX"], paths.prefix.path)
        XCTAssertEqual(plan.environment["WINEDEBUG"], "-all")
        XCTAssertNil(plan.environment["DYLD_INSERT_LIBRARIES"])
        XCTAssertFalse(plan.arguments.contains("-insecure"))
        XCTAssertFalse(plan.arguments.contains("-nosteam"))
        let openPlan = try CommandPlan.steam(paths, action: .open)
        XCTAssertEqual(openPlan.arguments, [paths.steam.path] + CommandPlan.steamBaseFlags)
        XCTAssertFalse(openPlan.arguments.contains("-silent"))
    }
    func testNativeProviderCS2LaunchEnablesAFPAndCapsThreads() throws {
        let base = try temporaryPaths()
        let providerRoot = base.root.appendingPathComponent("provider-native-fex")
        try FileManager.default.createDirectory(at: providerRoot, withIntermediateDirectories: true)
        let provider = EngineProviderManifest(id: "native-fex", name: "Native FEX", version: "1",
            architecture: "arm64", minOS: "14.0", rosettaRequired: false,
            wineRelativePath: "bin/wine", wineserverRelativePath: "bin/wineserver", components: [
                EngineComponent(path: "bin/wine", sha256: String(repeating: "0", count: 64), executable: true),
                EngineComponent(path: "bin/wineserver", sha256: String(repeating: "0", count: 64), executable: true),
            ])
        try JSONEncoder().encode(provider).write(to: providerRoot.appendingPathComponent("provider.json"))
        let paths = BridgePaths(root: base.root, providerRoot: providerRoot)
        try markSteamPrepared(paths)
        let receipt = PrefixReceipt(schemaVersion: 1, providerID: "native-fex", providerVersion: "1", createdAt: Date())
        try JSONEncoder().encode(receipt).write(to: paths.prefix.appendingPathComponent(".gamebridge-ready"))
        let plan = try CommandPlan.game(paths, profile: .cs2)
        XCTAssertNil(plan.environment["FEX_HOSTFEATURES"])
        XCTAssertTrue(plan.arguments.suffix(2) == ["-threads", "3"])

        let custom = try GameProfile(steamID: "730", title: "Counter-Strike 2", launchArguments: ["-threads", "2"])
        let customPlan = try CommandPlan.game(paths, profile: custom)
        XCTAssertEqual(customPlan.arguments.filter { $0 == "-threads" }.count, 1)
        XCTAssertTrue(customPlan.arguments.contains("2"))
    }
    func testHashChecksContents() throws {
        let paths = try temporaryPaths()
        let file = paths.downloads.appendingPathComponent("sample")
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(try Download.sha256(file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
    func testSafeModeRejectsEveryActiveServiceActionBeforeRuntimeAccess() async throws {
        let paths = try temporaryPaths()
        let service = BridgeService(paths: paths)
        do { _ = try await service.launch(.open); XCTFail("Steam should be blocked") }
        catch { XCTAssertTrue(error.localizedDescription.contains("Safe mode")) }
        do { _ = try await service.launchGame(.cs2); XCTFail("Games should be blocked") }
        catch { XCTAssertTrue(error.localizedDescription.contains("Safe mode")) }
        do { try await service.preparePrefix(); XCTFail("Safe mode must reject prefix execution") }
        catch { XCTAssertTrue(error.localizedDescription.contains("Safe mode")) }
        do { _ = try await service.installSteam(); XCTFail("Safe mode must reject Steam installation") }
        catch { XCTAssertTrue(error.localizedDescription.contains("Safe mode")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.prefix.path))
        XCTAssertTrue((try FileManager.default.contentsOfDirectory(atPath: paths.logs.path)).isEmpty)
    }
    func testProfileArgumentsAreSharedByAllGamesAsLiteralArguments() throws {
        let paths = try temporaryPaths()
        try markSteamPrepared(paths)
        let game = try GameProfile(steamID: "1234", title: "Example", launchArguments: ["-option", "spaces ' $(literal)"])
        XCTAssertEqual(try CommandPlan.game(paths, profile: game).arguments,
                       [paths.steam.path] + CommandPlan.steamGameFlags + ["-applaunch", "1234", "-option", "spaces ' $(literal)"])
        XCTAssertEqual(try CommandPlan.game(paths, profile: game, install: true).arguments,
                       [paths.steam.path] + CommandPlan.steamBaseFlags + ["steam://install/1234"])
    }
    func testCorruptLegacyAndWrongVersionPrefixReceiptsCannotAuthorizePlans() throws {
        let paths = try temporaryPaths()
        try markSteamPrepared(paths)
        XCTAssertTrue(paths.prefixReady)
        let marker = paths.prefix.appendingPathComponent(".gamebridge-ready")
        for content in [Data(), Data("Wine Staging 11.17\n".utf8), Data("broken JSON".utf8),
                        try JSONEncoder().encode(PrefixReceipt(schemaVersion: 1, providerID: "other-provider", providerVersion: "11.17", createdAt: Date())),
                        try JSONEncoder().encode(PrefixReceipt(schemaVersion: 1, providerID: "wine-staging-11.17", providerVersion: "older", createdAt: Date()))] {
            try content.write(to: marker)
            XCTAssertFalse(paths.prefixReady)
            XCTAssertThrowsError(try CommandPlan.game(paths, profile: .cs2))
        }
    }
    func testUnsupportedProfileIsRejectedBeforeAnyExecutionOrRuntimeAccess() async throws {
        let paths = try temporaryPaths()
        let game = try GameProfile(steamID: "1234", title: "Unsupported fixture",
                                   compatibility: GameCompatibility(status: .unsupported, evidence: "Publisher requirement unavailable."))
        let service = BridgeService(paths: paths)
        for install in [true, false] {
            do { _ = try await service.launchGame(game, install: install); XCTFail("Expected an unsupported profile error") }
            catch { XCTAssertTrue(error.localizedDescription.contains("marked unsupported")) }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: paths.logs.path).isEmpty)
    }
    func testPrefixUpdateRequiresSuccessfulServerWait() async throws {
        let paths = try temporaryPaths()
        let server = paths.wineserver
        try FileManager.default.createDirectory(at: server.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        case "$1" in
            -k) exit 1 ;;
            -w) printf 'server wait failed'; exit 7 ;;
        esac
        """
        try Data(script.utf8).write(to: server)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: server.path)
        do {
            try await BridgeService(paths: paths).stopPrefixServer(environment: ["WINEPREFIX": paths.prefix.path])
            XCTFail("Expected server wait failure to abort the update")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("server wait failed"))
        }
    }
    func testProcessFailureSurfacesExitAndLog() async throws {
        let paths = try temporaryPaths()
        do {
            _ = try await ProcessRunner.run(CommandPlan(executable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [], environment: [:]), log: paths.logs.appendingPathComponent("failed.log"))
            XCTFail("Expected failure")
        } catch { XCTAssertTrue(error.localizedDescription.contains("code 1")) }
    }
    func testProcessUsesLiteralArguments() async throws {
        let paths = try temporaryPaths()
        let argument = "path with spaces ' $(do-not-execute)"
        let result = try await ProcessRunner.run(CommandPlan(executable: URL(fileURLWithPath: "/bin/echo"), arguments: [argument], environment: [:]), log: paths.logs.appendingPathComponent("echo.log"))
        XCTAssertEqual(result, argument)
    }
    func testLargeLogsReadOnlyTheirTailAndPreserveLatestErrors() throws {
        let paths = try temporaryPaths()
        let log = paths.logs.appendingPathComponent("large.log")
        try Data("old log header".utf8).write(to: log)
        let handle = try FileHandle(forWritingTo: log)
        try handle.seek(toOffset: 64 * 1024 * 1024)
        try handle.write(contentsOf: Data("latest failure: fixture".utf8))
        try handle.close()
        let tail = ProcessRunner.logTail(log, maxBytes: 8192)
        XCTAssertTrue(tail.hasPrefix("[Earlier log output omitted]\n"))
        XCTAssertTrue(tail.hasSuffix("latest failure: fixture"))
        XCTAssertLessThanOrEqual(tail.utf8.count, 8192 + 64)
        XCTAssertFalse(tail.contains("old log header"))
        XCTAssertEqual(ProcessRunner.logTail(log, maxBytes: 0), "")
        XCTAssertEqual(ProcessRunner.logTail(paths.logs, maxBytes: 8192), "")
        let alias = paths.logs.appendingPathComponent("alias.log")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: log)
        XCTAssertEqual(ProcessRunner.logTail(alias, maxBytes: 8192), "")
    }
    func testShortCommandOutputIsBoundedAndKeepsTheLatestText() async throws {
        let paths = try temporaryPaths()
        let result = try await ProcessRunner.run(CommandPlan(executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "/usr/bin/head -c 2097152 /dev/zero; printf 'final output'"], environment: [:]),
            log: paths.logs.appendingPathComponent("output.log"))
        XCTAssertTrue(result.hasSuffix("final output"))
        XCTAssertTrue(result.hasPrefix("[Earlier log output omitted]\n"))
        XCTAssertLessThanOrEqual(result.utf8.count, 1_048_576 + 64)
    }
    func testCancellationReapsTheExactChildProcess() async throws {
        let paths = try temporaryPaths()
        let log = paths.logs.appendingPathComponent("cancel.log")
        // Fixed fixture script: report its PID, then replace itself with sleep.
        let command = CommandPlan(executable: URL(fileURLWithPath: "/bin/sh"),
                                  arguments: ["-c", "echo $$; exec /bin/sleep 20"], environment: [:])
        let task = Task { try await ProcessRunner.run(command, log: log) }
        var pid: Int32?
        for _ in 0..<100 where pid == nil {
            pid = Int32((try? String(contentsOf: log))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancellation must throw") }
        catch is CancellationError { }
        catch { XCTFail("Unexpected cancellation error: \(error)") }
        let child = try XCTUnwrap(pid)
        XCTAssertEqual(kill(child, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }
    func testLateLaunchFailureIsAvailableToTheInterface() async throws {
        let paths = try temporaryPaths()
        let log = paths.logs.appendingPathComponent("launch.log")
        let process = try ProcessRunner.start(CommandPlan(executable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [], environment: [:]), log: log)
        let launch = ManagedLaunch(process: process, log: log)
        for _ in 0..<100 where process.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(try XCTUnwrap(launch.failure).contains("code 1"))
        XCTAssertTrue(try XCTUnwrap(launch.failure).contains("launch.log"))
    }

    func testSteamWin64ManifestParsingExcludesChinaAndRejectsUnsafeEntries() throws {
        let validHash = String(repeating: "a", count: 64)
        let sample = """
        "win64"
        {
            "version"    "1794536281"
            "ostype"     "win10"
            "bins_win64"
            {
                "file"    "bins_win64.zip.1234"
                "size"    "1048576"
                "sha2"    "\(validHash)"
            }
            "steamchina"
            {
                "file"    "steam_win64_steamchina.zip.5678"
                "size"    "512"
                "sha2"    "\(validHash)"
            }
        }
        """
        let parsed = try SteamWin64Manifest.parse(sample)
        XCTAssertEqual(parsed.version, "1794536281")
        XCTAssertEqual(parsed.packages.map(\.name), ["bins_win64"])
        XCTAssertEqual(parsed.packages[0].url.absoluteString, "https://client-update.fastly.steamstatic.com/bins_win64.zip.1234")

        let unsafeFile = sample.replacingOccurrences(of: "bins_win64.zip.1234", with: "../evil.zip")
        XCTAssertThrowsError(try SteamWin64Manifest.parse(unsafeFile))

        let badHash = sample.replacingOccurrences(of: validHash, with: "not-a-hash")
        XCTAssertThrowsError(try SteamWin64Manifest.parse(badHash))
    }
}

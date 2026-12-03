import Foundation
import XCTest
@testable import GameBridge
import GameBridgeCore

final class BridgeModelTests: XCTestCase {
    private func temporaryRoot() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BridgeModel-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() {
            guard Date() < deadline else { throw BridgeError("The model did not finish its local work in time.") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    @MainActor func testRejectedOperationAndLibraryPreferencesDoNotReinspectRuntime() async throws {
        let model = BridgeModel(arguments: ["GameBridge", "--data-dir", temporaryRoot().path])
        try await waitUntil { !model.runtimeInspecting && !model.libraryRefreshing }
        let initialInspection = try XCTUnwrap(model.runtimeInspectionDate)

        model.perform("Fixture rejected") { throw BridgeError("Rejected before launch") }
        try await waitUntil { !model.busy && !model.libraryRefreshing }
        XCTAssertEqual(model.problem, "Rejected before launch")
        XCTAssertFalse(model.runtimeInspecting)
        XCTAssertEqual(model.runtimeInspectionDate, initialInspection)

        var draft = model.settings
        draft.libraryRoots = [model.dataRoot.appendingPathComponent("custom-library").path]
        try model.saveSettings(draft)
        try await waitUntil { !model.libraryRefreshing }
        XCTAssertEqual(model.runtimeInspectionDate, initialInspection)

        await model.checkRuntime()
        XCTAssertNotEqual(model.runtimeInspectionDate, initialInspection)
    }

    @MainActor func testCatalogNavigationClearsLibraryFilters() throws {
        let model = BridgeModel(arguments: ["GameBridge", "--demo"])
        defer { try? FileManager.default.removeItem(at: model.dataRoot) }
        let game = try XCTUnwrap(model.games.first)
        model.selection = "Catalog"
        model.search = "Nothing matches this search"
        model.installedOnly = true

        model.showInLibrary(game.id)

        XCTAssertEqual(model.selection, "Library")
        XCTAssertEqual(model.selectedID, game.id)
        XCTAssertTrue(model.visibleGames.contains(game))
    }

    @MainActor private func nativeFixture() throws -> (BridgePaths, EngineProviderManifest) {
        let root = temporaryRoot()
        let provider = root.appendingPathComponent("provider")
        let paths = BridgePaths(root: root, providerRoot: provider)
        try FileManager.default.createDirectory(at: provider.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        case "$1" in
          wineboot) printf 'repaired prefix' > "$WINEPREFIX/system.reg" ;;
          */Steam/steam.exe) printf 'synthetic request only' ;;
          *) exit 19 ;;
        esac
        """
        var components: [EngineComponent] = []
        for (relative, contents) in [("bin/wine", script), ("bin/wineserver", "#!/bin/sh\nexit 0\n")] {
            let file = provider.appendingPathComponent(relative)
            try Data(contents.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            components.append(EngineComponent(path: relative, sha256: try Download.sha256(file), executable: true))
        }
        let manifest = EngineProviderManifest(id: "fixture", name: "Fixture", version: "1",
            architecture: "arm64", minOS: "14.0", rosettaRequired: false,
            wineRelativePath: "bin/wine", wineserverRelativePath: "bin/wineserver", components: components,
            graphicsCapabilities: ["dxmt-d3d11-metal"])
        try JSONEncoder().encode(manifest).write(to: provider.appendingPathComponent("provider.json"))
        try BridgeSettingsStore(url: root.appendingPathComponent("settings.json")).save(
            BridgeSettings(providerID: manifest.id, runtimeRootPath: provider.path))
        try FileManager.default.createDirectory(at: paths.steam.deletingLastPathComponent(), withIntermediateDirectories: true)
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(0..<2, with: [0x4d, 0x5a]); header[60] = 64
        header.replaceSubrange(64..<68, with: [0x50, 0x45, 0, 0])
        try header.write(to: paths.steam)

        return (paths, manifest)
    }

    @MainActor func testOpenSteamChecksPrefixOnDiskEvenWhenTheUIStillSaysReady() async throws {
        let (paths, _) = try nativeFixture()
        let model = BridgeModel(arguments: ["GameBridge", "--allow-launches", "--data-dir", paths.root.path])
        try await waitUntil { !model.runtimeInspecting && !model.libraryRefreshing }
        XCTAssertTrue(model.canPrepareSteam)
        XCTAssertFalse(paths.prefixReady)
        model.prefixReady = true
        model.openSteam()
        try await waitUntil { !model.busy && !model.libraryRefreshing }
        XCTAssertNil(model.problem)
        XCTAssertTrue(paths.prefixReady)
        XCTAssertEqual(model.sessions.first?.title, "Open Steam")
        XCTAssertTrue(model.sessions.first?.logBasename?.hasSuffix(".log") == true)
    }
    @MainActor func testControlsApplySameProviderAndCompatibilityRulesForPlayAndManage() async throws {
        let (paths, manifest) = try nativeFixture()
        let model = BridgeModel(arguments: ["GameBridge", "--allow-launches", "--data-dir", paths.root.path])
        try await waitUntil { !model.runtimeInspecting && !model.libraryRefreshing }
        model.prefixReady = true
        XCTAssertTrue(model.canLaunch)

        let supported = try GameProfile(steamID: "1", title: "Matching provider", engineID: manifest.id)
        let wrongProvider = try GameProfile(steamID: "2", title: "Wrong provider", engineID: "other-provider")
        let unsupported = try GameProfile(steamID: "3", title: "Unsupported",
            compatibility: GameCompatibility(status: .unsupported, evidence: "Synthetic profile"))
        for profile in [supported, wrongProvider, unsupported] {
            model.installations[profile.id] = GameInstallation(state: .installed, directory: nil, reason: "Fixture")
            for install in [false, true] {
                let issue = BridgeService.gameLaunchIssue(profile, install: install, providerID: manifest.id,
                                                          graphicsCapabilities: manifest.graphicsCapabilities)
                XCTAssertEqual(model.canLaunchGame(profile, install: install), profile == supported)
                XCTAssertEqual(issue == nil, profile == supported)
            }
        }
    }

}

import XCTest
@testable import GameBridgeCore

final class SettingsTests: XCTestCase {
    private func temporaryStore() -> BridgeSettingsStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GameBridge settings \(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return BridgeSettingsStore(url: directory.appendingPathComponent("settings.json"))
    }

    private func seed(_ data: Data, store: BridgeSettingsStore) throws {
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: store.url)
    }

    func testExperimentalProvidersRequireOptInAndRoundTrip() throws {
        let decoder = JSONDecoder()
        XCTAssertFalse(try decoder.decode(BridgeSettings.self, from: Data("{}".utf8)).allowExperimentalProviders)
        let settings = BridgeSettings(allowExperimentalProviders: true)
        XCTAssertEqual(try decoder.decode(BridgeSettings.self, from: JSONEncoder().encode(settings)), settings)
    }
    func testMissingSettingsUseSafeDefaultsWithoutCreatingDirectories() throws {
        let store = temporaryStore()
        let settings = try store.load()
        XCTAssertEqual(settings.schemaVersion, 1)
        XCTAssertEqual(settings.providerID, "wine-staging-11.17")
        XCTAssertTrue(settings.safeMode)
        XCTAssertFalse(settings.automaticNetworkCheck)
        XCTAssertNil(settings.prefixPath)
        XCTAssertEqual(settings.libraryRoots, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.deletingLastPathComponent().path))
    }

    func testSettingsRoundTripPreservesLiteralPathsAndExplicitBooleans() throws {
        let store = temporaryStore()
        let directory = store.url.deletingLastPathComponent()
        let cache = directory.appendingPathComponent("cache ' $(literal); value")
        let settings = BridgeSettings(providerID: "native-arm64_1.0", prefixPath: directory.appendingPathComponent("Steam Prefix").path,
            runtimeRootPath: directory.appendingPathComponent("Runtime").path, shaderCachePath: cache.path,
            safeMode: false, libraryRoots: [directory.appendingPathComponent("SteamLibrary").path], selectedGameID: "730",
            automaticNetworkCheck: true)
        try store.save(settings)
        XCTAssertEqual(try store.load(), settings)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any])
        XCTAssertEqual(json["schemaVersion"] as? Int, 1)
        XCTAssertEqual(json["safeMode"] as? Bool, false)
        // Preference paths are metadata; saving never creates runtime/game directories.
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
    }

    func testLegacyLoadIsReadOnlyAndMigrationSavePreservesOriginalBytes() throws {
        let store = temporaryStore()
        let legacy = Data(#"{"providerID":"native-arm64","prefixPath":"/Metadata/Steam"}"#.utf8)
        try seed(legacy, store: store)
        let settings = try store.load()
        XCTAssertTrue(settings.safeMode)
        XCTAssertFalse(settings.automaticNetworkCheck)
        XCTAssertEqual(settings.schemaVersion, 1)
        XCTAssertEqual(try Data(contentsOf: store.url), legacy)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.url.deletingLastPathComponent().path), ["settings.json"])

        try store.save(settings)
        XCTAssertEqual(try Data(contentsOf: store.backupURL), legacy)
        let files = try FileManager.default.contentsOfDirectory(at: store.url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        let migration = try XCTUnwrap(files.first { $0.lastPathComponent.contains(".migration-") })
        XCTAssertEqual(try Data(contentsOf: migration), legacy)
        XCTAssertEqual(try store.load(), settings)
    }

    func testMissingSafeModeDoesNotDisableLaunchProtection() throws {
        for json in [#"{}"#, #"{"schemaVersion":0}"#, #"{"schemaVersion":1,"providerID":"native-arm64"}"#] {
            let settings = try JSONDecoder().decode(BridgeSettings.self, from: Data(json.utf8))
            XCTAssertTrue(settings.safeMode)
            XCTAssertFalse(settings.automaticNetworkCheck)
        }
    }

    func testCorruptFutureAndInvalidFilesCannotBeOverwritten() throws {
        let store = temporaryStore()
        for json in ["{ incomplete", #"{"schemaVersion":99,"safeMode":false}"#,
                     #"{"schemaVersion":-1}"#, #"{"providerID":"../engine"}"#,
                     #"{"prefixPath":"relative/prefix"}"#, #"{"safeMode":"false"}"#] {
            let original = Data(json.utf8)
            try seed(original, store: store)
            XCTAssertThrowsError(try store.load(), json)
            XCTAssertThrowsError(try store.save(BridgeSettings()), json)
            XCTAssertEqual(try Data(contentsOf: store.url), original)
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.backupURL.path))
        }
    }

    func testResetPreservesCorruptSettingsBeforeWritingSafeDefaults() throws {
        let store = temporaryStore()
        let original = Data("invalid settings".utf8)
        try seed(original, store: store)
        let preserved = try XCTUnwrap(store.reset())
        XCTAssertEqual(try Data(contentsOf: preserved), original)
        XCTAssertEqual(try store.load(), BridgeSettings())
        XCTAssertTrue(preserved.lastPathComponent.contains(".reset-"))
    }

    func testRecoveryRestoresValidBackupAndArchivesCorruptCurrentFile() throws {
        let store = temporaryStore()
        let first = BridgeSettings(providerID: "native-arm64", selectedGameID: "730")
        try store.save(first)
        try store.save(BridgeSettings(selectedGameID: "570"))
        let corrupt = Data("broken current settings".utf8)
        try seed(corrupt, store: store)
        XCTAssertTrue(store.backupAvailable)
        XCTAssertEqual(try store.recoverFromBackup(), first)
        XCTAssertEqual(try store.load(), first)
        let files = try FileManager.default.contentsOfDirectory(at: store.url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        let archive = try XCTUnwrap(files.first { $0.lastPathComponent.contains(".recovery-") })
        XCTAssertEqual(try Data(contentsOf: archive), corrupt)
    }

    func testInvalidBackupCannotChangeCurrentSettings() throws {
        let store = temporaryStore()
        try store.save(BridgeSettings())
        let current = try Data(contentsOf: store.url)
        let badBackup = Data(#"{"schemaVersion":20}"#.utf8)
        try badBackup.write(to: store.backupURL)
        XCTAssertFalse(store.backupAvailable)
        XCTAssertThrowsError(try store.recoverFromBackup())
        XCTAssertEqual(try Data(contentsOf: store.url), current)
        XCTAssertEqual(try Data(contentsOf: store.backupURL), badBackup)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.url.deletingLastPathComponent().path).count, 2)
    }

    func testInvalidChangesDoNotReplaceValidSettingsOrBackups() throws {
        let store = temporaryStore()
        try store.save(BridgeSettings())
        let current = try Data(contentsOf: store.url)
        for path in ["relative/path", "~/Steam", "", "/path\0suffix", "/path\nline"] {
            XCTAssertThrowsError(try store.save(BridgeSettings(prefixPath: path)))
            XCTAssertThrowsError(try store.save(BridgeSettings(libraryRoots: [path])))
        }
        for provider in ["", ".", "..", "../wine", "wine name", "wine;run", "é", String(repeating: "a", count: 81)] {
            XCTAssertThrowsError(try store.save(BridgeSettings(providerID: provider)))
        }
        XCTAssertEqual(try Data(contentsOf: store.url), current)
        XCTAssertFalse(store.backupAvailable)
    }

    func testSelectedGameIDIsCanonicalAndRejectsInvalidIDs() throws {
        XCTAssertEqual(try BridgeSettings(selectedGameID: "00730").validated().selectedGameID, "730")
        for id in ["", "0", "000", "-730", "730 ", "steam://730", "７３０"] {
            XCTAssertThrowsError(try BridgeSettings(selectedGameID: id).validated(), id)
        }
    }

    func testSymbolicLinkIsRejectedWithoutReadingOrReplacingItsTarget() throws {
        let store = temporaryStore()
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let target = store.url.deletingLastPathComponent().appendingPathComponent("other.json")
        let original = Data("unrelated metadata".utf8)
        try original.write(to: target)
        try FileManager.default.createSymbolicLink(at: store.url, withDestinationURL: target)
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.save(BridgeSettings()))
        XCTAssertThrowsError(try store.reset())
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: store.url.path), target.path)
    }

    func testIdenticalSaveDoesNotCreateAnotherBackup() throws {
        let store = temporaryStore()
        try store.save(BridgeSettings())
        let before = try Data(contentsOf: store.url)
        try store.save(BridgeSettings())
        XCTAssertEqual(try Data(contentsOf: store.url), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backupURL.path))
    }
    func testOversizedEncodedSettingsCannotReplaceCurrentSettings() throws {
        let store = temporaryStore()
        try store.save(BridgeSettings())
        let original = try Data(contentsOf: store.url)
        let longPath = "/" + String(repeating: "a", count: 16_383)
        let oversized = BridgeSettings(libraryRoots: Array(repeating: longPath, count: 64))
        XCTAssertNoThrow(try oversized.validated())
        XCTAssertThrowsError(try store.save(oversized))
        XCTAssertEqual(try Data(contentsOf: store.url), original)
        XCTAssertFalse(store.backupAvailable)
    }
}

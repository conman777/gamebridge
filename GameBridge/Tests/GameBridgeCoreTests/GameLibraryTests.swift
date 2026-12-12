import XCTest
@testable import GameBridgeCore

final class GameLibraryTests: XCTestCase {
    private func temporaryStore() -> GameLibraryStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GameBridge library \(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return GameLibraryStore(url: directory.appendingPathComponent("library.json"))
    }

    func testRemovedGameStaysHiddenAcrossDiscoveryAndCanBeExplicitlyReadded() throws {
        let store = temporaryStore()
        let other = try GameProfile(steamID: "570", title: "Other discovered game")
        XCTAssertEqual(try store.mergeDiscovered([.cs2]), [.cs2])
        XCTAssertEqual(try store.remove(steamID: "730"), [])

        let reopened = GameLibraryStore(url: store.url)
        XCTAssertEqual(try reopened.mergeDiscovered([.cs2, other]), [other])
        XCTAssertEqual(try reopened.add(.cs2), [other, .cs2])
        try reopened.save([other])
        XCTAssertEqual(try reopened.mergeDiscovered([.cs2]), [other, .cs2])
    }

    func testMissingLibraryDefaultsToEmptyWithoutWriting() throws {
        let store = temporaryStore()
        XCTAssertEqual(try store.load(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
    }

    func testLibraryRoundTripPreservesProfilesAndDirectoryAsMetadata() throws {
        let store = temporaryStore()
        let added = try GameProfile(steamID: "570", title: "Dota 2", installDirectory: "/Games/space ' $(literal)")
        XCTAssertEqual(try store.add(added), [added])
        XCTAssertEqual(try GameLibraryStore(url: store.url).load(), [added])
        try store.save([added])
        XCTAssertEqual(try store.load(), [added])
    }

    func testDuplicateAdditionDoesNotChangePersistedLibrary() throws {
        let store = temporaryStore()
        try store.save([.cs2])
        let before = try Data(contentsOf: store.url)
        let duplicate = try GameProfile(steamID: "00730", title: "Another title")
        XCTAssertEqual(duplicate.id, "730")
        XCTAssertThrowsError(try store.add(duplicate))
        XCTAssertEqual(try Data(contentsOf: store.url), before)
        XCTAssertThrowsError(try store.save([.cs2, duplicate]))
        XCTAssertEqual(try Data(contentsOf: store.url), before)
    }

    func testCorruptLibraryThrowsAndCannotBeOverwrittenByAddOrSave() throws {
        let store = temporaryStore()
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let corrupt = Data("{ incomplete library".utf8)
        try corrupt.write(to: store.url)
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.add(GameProfile(steamID: "570", title: "Dota 2")))
        XCTAssertThrowsError(try store.save([.cs2]))
        XCTAssertEqual(try Data(contentsOf: store.url), corrupt)
    }

    func testInvalidPersistedIDsAndDuplicateIDsAreRejected() throws {
        let store = temporaryStore()
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        for json in [
            #"[{"steamID":"steam://install/730","title":"Invalid"}]"#,
            #"[{"steamID":"730","title":"First"},{"steamID":"00730","title":"Second"}]"#
        ] {
            let bytes = Data(json.utf8)
            try bytes.write(to: store.url)
            XCTAssertThrowsError(try store.load())
            XCTAssertThrowsError(try store.save([.cs2]))
            XCTAssertEqual(try Data(contentsOf: store.url), bytes)
        }
    }

    func testProfileAcceptsOnlyPositiveDecimalSteamIDs() throws {
        for id in ["", "0", "000", "-730", "+730", " 730", "730 ", "730\n", "７３０", "steam://install/730", "730 -insecure", "730;echo"] {
            XCTAssertThrowsError(try GameProfile(steamID: id, title: "Game"), "Unexpected valid ID: \(id)")
        }
        let valid = try GameProfile(steamID: "0001", title: " Game ")
        XCTAssertEqual(valid.id, "1")
        XCTAssertEqual(valid.title, "Game")
        XCTAssertThrowsError(try GameProfile(steamID: "730", title: " \n"))
    }

    func testLegacyLibraryLoadsWithoutRewritingAndPreservesCS2FrameCap() throws {
        let store = temporaryStore()
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let legacy = Data(#"[{"steamID":"730","title":"Counter-Strike 2"},{"steamID":"570","title":"Dota 2"}]"#.utf8)
        try legacy.write(to: store.url)

        let profiles = try store.load()
        XCTAssertEqual(profiles.map(\.id), ["730", "570"])
        XCTAssertEqual(profiles[0].launchArguments, ["+fps_max", "120"])
        XCTAssertEqual(profiles[1].launchArguments, [])
        XCTAssertEqual(profiles[0].compatibility, .untested)
        XCTAssertEqual(try Data(contentsOf: store.url), legacy)
    }

    func testExplicitEmptyLaunchArgumentsSurviveDecoding() throws {
        let bytes = Data(#"{"steamID":"730","title":"Counter-Strike 2","launchArguments":[]}"#.utf8)
        let profile = try JSONDecoder().decode(GameProfile.self, from: bytes)
        XCTAssertEqual(profile.launchArguments, [])
    }

    func testLegacyProfilesAcquireNoInventedGraphicsRequirement() throws {
        let bytes = Data(#"{"steamID":"570","title":"Dota 2"}"#.utf8)
        let profile = try JSONDecoder().decode(GameProfile.self, from: bytes)
        XCTAssertEqual(profile.requiredGraphicsCapabilities, [])
        XCTAssertEqual(profile.compatibility.status, .untested)
    }

    func testGraphicsBackendAlternativesRoundTripAndRejectUnsafeOrDuplicateMetadata() throws {
        let alternatives = ["dxmt-d3d12-metal", "vulkan-metal"]
        let profile = try GameProfile(steamID: "1174180", title: "Red Dead Redemption 2",
            requiredGraphicsCapabilities: alternatives)
        XCTAssertEqual(try JSONDecoder().decode(GameProfile.self, from: JSONEncoder().encode(profile)), profile)
        for invalid in [[""], ["."], [".."], ["/tmp/backend"], ["backend:value"], ["backend\nvalue"], ["é"],
                        [String(repeating: "a", count: 81)],
                        ["dxmt-d3d11-metal", "dxmt-d3d11-metal"], (0..<17).map { "backend-\($0)" }] {
            XCTAssertThrowsError(try GameProfile(steamID: "570", title: "Game", requiredGraphicsCapabilities: invalid))
        }
        let invalidPersisted = Data(#"{"steamID":"570","title":"Game","requiredGraphicsCapabilities":["../backend"]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(GameProfile.self, from: invalidPersisted))
    }

    func testMetadataIdentifiersAcceptExactlyTheAllowedASCIIBytes() throws {
        let allowed = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"
        let profile = try GameProfile(steamID: "570", title: "Game", engineID: allowed,
            requiredGraphicsCapabilities: [allowed, String(repeating: "x", count: 80)])
        XCTAssertEqual(profile.engineID, allowed)
        XCTAssertEqual(profile.requiredGraphicsCapabilities.count, 2)
        for byte in UInt8.min...UInt8.max where !allowed.utf8.contains(byte) {
            let identifier = String(decoding: [byte], as: UTF8.self)
            XCTAssertThrowsError(try GameProfile(steamID: "570", title: "Game", engineID: identifier), "Byte: \(byte)")
            XCTAssertThrowsError(try GameProfile(steamID: "570", title: "Game", requiredGraphicsCapabilities: [identifier]), "Byte: \(byte)")
        }
    }

    func testEveryStarterCatalogProfileInitializesAndRoundTripsWithItsBackends() throws {
        let entries = GameCatalog.starterGames
        XCTAssertEqual(entries.count, 25)
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
        XCTAssertEqual(entries.filter(\.nativeMacAvailable).count, 5)
        XCTAssertEqual(GameCatalog.entry(steamID: "2694490")?.nativeMacAvailable, true)
        XCTAssertEqual(Set(entries.flatMap { $0.profile.requiredGraphicsCapabilities }),
                       ["dxmt-d3d10-metal", "dxmt-d3d11-metal", "vkd3d-d3d12-metal", "vulkan-metal"])
        for entry in entries {
            let expectedStatus: GameCompatibilityStatus = ["730", "2694490"].contains(entry.id) ? .verified : .untested
            XCTAssertEqual(entry.profile.compatibility.status, expectedStatus, entry.id)
            XCTAssertEqual(try JSONDecoder().decode(GameProfile.self, from: JSONEncoder().encode(entry.profile)), entry.profile, entry.id)
            XCTAssertEqual(GameCatalog.entry(steamID: entry.id), entry)
        }
        XCTAssertEqual(GameCatalog.entry(steamID: "730")?.profile.requiredGraphicsCapabilities, ["dxmt-d3d11-metal"])
        XCTAssertEqual(GameCatalog.entry(steamID: "2694490")?.profile.requiredGraphicsCapabilities,
                       ["vkd3d-d3d12-metal", "dxmt-d3d11-metal", "vulkan-metal"])
        XCTAssertEqual(GameCatalog.entry(steamID: "3240220")?.profile.requiredGraphicsCapabilities, ["vkd3d-d3d12-metal"])
        XCTAssertEqual(GameCatalog.entry(steamID: "526870")?.profile.requiredGraphicsCapabilities,
                       ["dxmt-d3d11-metal", "vkd3d-d3d12-metal", "vulkan-metal"])
        XCTAssertEqual(GameCatalog.entry(steamID: "292030")?.profile.requiredGraphicsCapabilities, [])
    }

    func testSavedLibraryUsesVersionedEnvelopeAndPreservesPreviousBytes() throws {
        let store = temporaryStore()
        try store.save([.cs2])
        let first = try Data(contentsOf: store.url)
        let added = try GameProfile(steamID: "570", title: "Dota 2", launchArguments: ["-windowed"], engineID: "native-arm64")
        try store.save([.cs2, added])

        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any])
        XCTAssertEqual(envelope["version"] as? Int, 1)
        XCTAssertEqual((envelope["games"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(try Data(contentsOf: store.backupURL), first)
        XCTAssertTrue(store.backupAvailable)
        XCTAssertEqual(try store.load(), [.cs2, added])
    }

    func testFutureLibraryVersionIsPreservedAndCannotBeOverwritten() throws {
        let store = temporaryStore()
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let future = Data(#"{"version":999,"games":[]}"#.utf8)
        try future.write(to: store.url)
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.save([.cs2]))
        XCTAssertEqual(try Data(contentsOf: store.url), future)
    }

    func testLaunchArgumentsRemainLiteralAndRejectInvalidBoundaries() throws {
        let arguments = ["-windowed", "a quoted ' value", "$(literal)", "a;b", "Unicode café"]
        let profile = try GameProfile(steamID: "570", title: "Dota 2", launchArguments: arguments)
        XCTAssertEqual(profile.launchArguments, arguments)
        XCTAssertEqual(try JSONDecoder().decode(GameProfile.self, from: JSONEncoder().encode(profile)), profile)

        for invalid in ["", "line\nbreak", "carriage\rreturn", "nul\0byte", "tab\targument", String(repeating: "x", count: 4097)] {
            XCTAssertThrowsError(try GameProfile(steamID: "570", title: "Game", launchArguments: [invalid]))
        }
        XCTAssertThrowsError(try GameProfile(steamID: "570", title: "Game", launchArguments: Array(repeating: "arg", count: 65)))
        XCTAssertNoThrow(try GameProfile(steamID: "570", title: "Game", launchArguments: Array(repeating: "arg", count: 64)))
        XCTAssertNoThrow(try GameProfile(steamID: "570", title: "Game", launchArguments: [String(repeating: "x", count: 4096)]))
        // Limits apply to encoded bytes, not Swift's character count.
        XCTAssertThrowsError(try GameProfile(steamID: "570", title: "Game", launchArguments: [String(repeating: "é", count: 2049)]))
    }

    func testEngineIDValidationCannotBecomeAPathOrCommand() throws {
        XCTAssertNoThrow(try GameProfile(steamID: "570", title: "Game", engineID: "native-arm64_1.0"))
        for invalid in ["", "../native", "/tmp/engine", "engine name", "engine;run", "é", String(repeating: "a", count: 81)] {
            XCTAssertThrowsError(try GameProfile(steamID: "570", title: "Game", engineID: invalid))
        }
    }

    func testRepeatedSavesRetainOnlyFiveArchivedSnapshots() throws {
        let store = temporaryStore()
        for index in 0..<10 {
            try store.save([GameProfile(steamID: "570", title: "Version \(index)")])
        }
        let archived = try FileManager.default.contentsOfDirectory(at: store.historyDirectory, includingPropertiesForKeys: nil)
        XCTAssertEqual(archived.count, 5)
        for url in archived {
            let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            XCTAssertEqual(envelope["version"] as? Int, 1)
        }
        XCTAssertEqual(try store.load().first?.title, "Version 9")
    }

    func testRecoveryRestoresValidBackupAndArchivesCorruptCurrentLibrary() throws {
        let store = temporaryStore()
        try store.save([.cs2])
        try store.save([GameProfile(steamID: "570", title: "Dota 2")])
        let corrupt = Data("broken current library".utf8)
        try corrupt.write(to: store.url)
        XCTAssertTrue(store.backupAvailable)

        XCTAssertEqual(try store.recoverFromBackup(), [.cs2])
        XCTAssertEqual(try store.load(), [.cs2])
        let files = try FileManager.default.contentsOfDirectory(at: store.historyDirectory, includingPropertiesForKeys: nil)
        XCTAssertTrue(try files.contains { try Data(contentsOf: $0) == corrupt })
    }

    func testCorruptBackupCannotReplaceCurrentLibrary() throws {
        let store = temporaryStore()
        try store.save([.cs2])
        try store.save([GameProfile(steamID: "570", title: "Dota 2")])
        let current = try Data(contentsOf: store.url)
        let badBackup = Data("broken backup".utf8)
        try badBackup.write(to: store.backupURL)

        XCTAssertFalse(store.backupAvailable)
        XCTAssertThrowsError(try store.recoverFromBackup())
        XCTAssertEqual(try Data(contentsOf: store.url), current)
        XCTAssertEqual(try Data(contentsOf: store.backupURL), badBackup)
    }

    func testProfileEditingAndRemovalRejectMissingIDsWithoutChangingFiles() throws {
        let store = temporaryStore()
        let dota = try GameProfile(steamID: "570", title: "Dota 2")
        try store.save([.cs2, dota])
        let edited = try GameProfile(steamID: "00570", title: "My Dota", installDirectory: "/Volumes/Games/Dota", launchArguments: ["-windowed"])
        XCTAssertEqual(try store.update(edited), [.cs2, edited])
        XCTAssertEqual(try store.load(), [.cs2, edited])
        let before = try Data(contentsOf: store.url)
        XCTAssertThrowsError(try store.update(GameProfile(steamID: "123", title: "Missing")))
        XCTAssertThrowsError(try store.remove(steamID: "123"))
        XCTAssertEqual(try Data(contentsOf: store.url), before)
        XCTAssertEqual(try store.remove(steamID: "00570"), [.cs2])
        XCTAssertEqual(try store.load(), [.cs2])
    }

    func testStartEmptyRecoveryPreservesBothCorruptLibraryAndExistingBackup() throws {
        let store = temporaryStore()
        try store.save([.cs2])
        try store.save([GameProfile(steamID: "570", title: "Dota 2")])
        let backup = try Data(contentsOf: store.backupURL)
        let corrupt = Data("library requiring manual recovery".utf8)
        try corrupt.write(to: store.url)

        let archive = try XCTUnwrap(store.recoverAsEmpty())
        XCTAssertEqual(try Data(contentsOf: archive), corrupt)
        XCTAssertEqual(try Data(contentsOf: store.backupURL), backup)
        XCTAssertEqual(try store.load(), [])
    }

    func testOversizedSaveCannotCreateAnUnreadableLibraryOrReplaceItsBackup() throws {
        let store = temporaryStore()
        try store.save([.cs2])
        try store.save([GameProfile(steamID: "570", title: "Dota 2")])
        let current = try Data(contentsOf: store.url)
        let backup = try Data(contentsOf: store.backupURL)
        let largeArguments = Array(repeating: String(repeating: "x", count: 4096), count: 64)
        let largeLibrary = try (1...20).map {
            try GameProfile(steamID: String($0), title: "Game \($0)", launchArguments: largeArguments)
        }

        XCTAssertThrowsError(try store.save(largeLibrary))
        XCTAssertEqual(try Data(contentsOf: store.url), current)
        XCTAssertEqual(try Data(contentsOf: store.backupURL), backup)
        XCTAssertEqual(try store.load().first?.title, "Dota 2")
    }
}

import XCTest
@testable import GameBridgeCore

final class GameLibraryTests: XCTestCase {
    private func temporaryStore() -> GameLibraryStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GameBridge library \(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return GameLibraryStore(url: directory.appendingPathComponent("library.json"))
    }

    func testMissingLibraryDefaultsToCS2WithoutWriting() throws {
        let store = temporaryStore()
        XCTAssertEqual(try store.load(), [.cs2])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
    }

    func testLibraryRoundTripPreservesProfilesAndDirectoryAsMetadata() throws {
        let store = temporaryStore()
        let added = try GameProfile(steamID: "570", title: "Dota 2", installDirectory: "/Games/space ' $(literal)")
        XCTAssertEqual(try store.add(added), [.cs2, added])
        XCTAssertEqual(try GameLibraryStore(url: store.url).load(), [.cs2, added])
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
}

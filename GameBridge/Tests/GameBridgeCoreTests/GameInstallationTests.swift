import Foundation
import Darwin
import XCTest
@testable import GameBridgeCore

/// Every fixture is passive metadata in a temporary directory. These tests never
/// open Steam, run an executable, or inspect a user's installed game library.
final class GameInstallationTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GameBridge metadata \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    @discardableResult
    private func createDirectory(_ path: String, in root: URL) throws -> URL {
        let directory = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func write(_ text: String, to path: String, in root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func physicalPath(_ directory: URL) throws -> String {
        let pointer = try XCTUnwrap(realpath(directory.path, nil))
        defer { free(pointer) }
        return String(cString: pointer)
    }

    private func manifest(id: String = "570", directory: String = "Dota 2", flags: String = "4") -> String {
        """
        "AppState"
        {
            "appid" "\(id)"
            "name" "Dota 2"
            "StateFlags" "\(flags)"
            "installdir" "\(directory)"
        }
        """
    }

    func testWithoutChosenRootsInstallationRemainsUnknown() throws {
        let profile = try GameProfile(steamID: "570", title: "Dota 2")
        let result = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [])
        XCTAssertEqual(result.state, .unknown)
        XCTAssertFalse(result.isInstalled)
        XCTAssertNil(result.directory)
    }

    func testExistingRootWithoutManifestMeansNotInstalled() throws {
        let root = try temporaryDirectory()
        try createDirectory("steamapps", in: root)
        let result = GameInstallationDiscovery.inspect(profile: try GameProfile(steamID: "570", title: "Dota 2"), libraryRoots: [root])
        XCTAssertEqual(result.state, .notInstalled)
        XCTAssertFalse(result.isInstalled)
    }

    func testOfflineLibraryIsUnavailableInsteadOfNotInstalled() throws {
        let parent = try temporaryDirectory()
        let root = parent.appendingPathComponent("disconnected volume")
        let result = GameInstallationDiscovery.inspect(profile: try GameProfile(steamID: "570", title: "Dota 2"), libraryRoots: [root])
        XCTAssertEqual(result.state, .unavailable)
        XCTAssertFalse(result.isInstalled)
        XCTAssertFalse(result.reason.isEmpty)
    }

    func testInstalledManifestWorksWithSteamParentAndSteamappsRoot() throws {
        let root = try temporaryDirectory()
        let installedDirectory = try createDirectory("steamapps/common/Dota 2", in: root)
        try write(manifest(), to: "steamapps/appmanifest_570.acf", in: root)
        let profile = try GameProfile(steamID: "570", title: "Dota 2")

        for library in [root, root.appendingPathComponent("steamapps")] {
            let result = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [library])
            XCTAssertEqual(result.state, .installed)
            XCTAssertTrue(result.isInstalled)
            XCTAssertEqual(result.directory, installedDirectory.path)
        }
    }

    func testFullyInstalledFlagCannotHideMissingDirectory() throws {
        let root = try temporaryDirectory()
        try write(manifest(), to: "steamapps/appmanifest_570.acf", in: root)
        let result = GameInstallationDiscovery.inspect(profile: try GameProfile(steamID: "570", title: "Dota 2"), libraryRoots: [root])
        XCTAssertEqual(result.state, .unavailable)
        XCTAssertFalse(result.isInstalled)
    }

    func testSelectedDirectoryTakesPrecedenceWithoutAnyManifest() throws {
        let root = try temporaryDirectory()
        let directory = try createDirectory("literal ' $(directory)", in: root)
        let profile = try GameProfile(steamID: "570", title: "Dota 2", installDirectory: directory.path)
        let result = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [])
        XCTAssertEqual(result.state, .installed)
        XCTAssertEqual(result.directory, directory.path)
        XCTAssertTrue(result.isInstalled)
    }

    func testMissingSelectedDirectoryRemainsUnavailable() throws {
        let root = try temporaryDirectory()
        let profile = try GameProfile(steamID: "570", title: "Dota 2", installDirectory: root.appendingPathComponent("missing game").path)
        let result = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [])
        XCTAssertEqual(result.state, .unavailable)
        XCTAssertFalse(result.isInstalled)
    }

    func testManifestStatesDistinguishInstallAndUpdateFromReady() throws {
        let root = try temporaryDirectory()
        let profile = try GameProfile(steamID: "570", title: "Dota 2")
        let cases: [(String, GameInstallationState)] = [("1", .notInstalled), ("2", .updating), ("1024", .installing), ("6", .updating)]
        for (flags, expected) in cases {
            try write(manifest(flags: flags), to: "steamapps/appmanifest_570.acf", in: root)
            let result = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [root])
            XCTAssertEqual(result.state, expected, "StateFlags \(flags)")
            XCTAssertFalse(result.isInstalled, "StateFlags \(flags)")
        }
    }

    func testMalformedOrMismatchedManifestIsUnavailable() throws {
        let root = try temporaryDirectory()
        let profile = try GameProfile(steamID: "570", title: "Dota 2")
        let malformed = [
            "\"AppState\" { \"appid\" \"570\"",
            manifest(id: "730"),
            manifest(flags: "not-a-number"),
            "\"AppState\" { \"appid\" \"570\" \"StateFlags\" \"4\" }"
        ]
        for text in malformed {
            try write(text, to: "steamapps/appmanifest_570.acf", in: root)
            let result = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [root])
            XCTAssertEqual(result.state, .unavailable)
            XCTAssertFalse(result.isInstalled)
        }
    }

    func testManifestCannotEscapeItsCommonDirectory() throws {
        let root = try temporaryDirectory()
        try createDirectory("outside", in: root)
        let profile = try GameProfile(steamID: "570", title: "Dota 2")
        for invalid in ["../outside", "../../outside", "/tmp/outside", "..", "folder/../../outside", "folder\\..\\outside"] {
            try write(manifest(directory: invalid), to: "steamapps/appmanifest_570.acf", in: root)
            let result = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [root])
            XCTAssertEqual(result.state, .unavailable, invalid)
            XCTAssertFalse(result.isInstalled, invalid)
        }
    }

    func testAnInstalledGameInAnotherChosenRootWinsOverMissingManifest() throws {
        let first = try temporaryDirectory()
        let second = try temporaryDirectory()
        try createDirectory("steamapps", in: first)
        let directory = try createDirectory("steamapps/common/Dota 2", in: second)
        try write(manifest(), to: "steamapps/appmanifest_570.acf", in: second)

        let result = GameInstallationDiscovery.inspect(profile: try GameProfile(steamID: "570", title: "Dota 2"), libraryRoots: [first, second])
        XCTAssertEqual(result.state, .installed)
        XCTAssertEqual(result.directory, directory.path)
    }

    func testDiscoverRootsReadsLibraryFoldersAndKeepsOfflineRoots() throws {
        let root = try temporaryDirectory()
        let external = root.appendingPathComponent("External Games")
        try createDirectory("steamapps", in: root)
        // The external library intentionally does not exist, representing an
        // unplugged drive that should still be available for status reporting.
        try write("""
        "libraryfolders"
        {
            "0" { "path" "\(root.path)" "label" "" "apps" { "570" "1" } }
            "1" { "path" "\(external.path)" "label" "External" }
        }
        """, to: "steamapps/libraryfolders.vdf", in: root)

        let roots = try GameInstallationDiscovery.discoverLibraryRoots(selectedRoot: root)
        let paths = Set(roots.map { $0.standardizedFileURL.path })
        XCTAssertEqual(roots.count, paths.count)
        XCTAssertTrue(paths.contains(root.path) || paths.contains(root.appendingPathComponent("steamapps").path))
        XCTAssertTrue(paths.contains(external.path) || paths.contains(external.appendingPathComponent("steamapps").path))
    }

    func testDiscoverRootsRejectsMalformedLibraryFoldersWithoutRewritingThem() throws {
        let root = try temporaryDirectory()
        let malformed = "\"libraryfolders\" { \"1\" { \"path\" \"unterminated"
        try write(malformed, to: "steamapps/libraryfolders.vdf", in: root)
        XCTAssertThrowsError(try GameInstallationDiscovery.discoverLibraryRoots(selectedRoot: root))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("steamapps/libraryfolders.vdf"), encoding: .utf8), malformed)
    }

    func testUnrelatedManifestDoesNotClaimRequestedGameIsInstalled() throws {
        let root = try temporaryDirectory()
        try createDirectory("steamapps/common/Counter-Strike 2", in: root)
        try write(manifest(id: "730", directory: "Counter-Strike 2"), to: "steamapps/appmanifest_730.acf", in: root)
        let result = GameInstallationDiscovery.inspect(profile: try GameProfile(steamID: "570", title: "Dota 2"), libraryRoots: [root])
        XCTAssertEqual(result.state, .notInstalled)
        XCTAssertFalse(result.isInstalled)
    }

    func testUnrecognizedManifestStateRemainsUnknownInsteadOfNotInstalled() throws {
        let root = try temporaryDirectory()
        try write(manifest(flags: "0"), to: "steamapps/appmanifest_570.acf", in: root)
        let result = GameInstallationDiscovery.inspect(profile: try GameProfile(steamID: "570", title: "Dota 2"), libraryRoots: [root])
        XCTAssertEqual(result.state, .unknown)
        XCTAssertFalse(result.isInstalled)
    }

    func testQuotedBracesAreMetadataStringsInsteadOfStructuralTokens() throws {
        let root = try temporaryDirectory()
        let directory = try createDirectory("steamapps/common/}", in: root)
        try write(manifest(directory: "}"), to: "steamapps/appmanifest_570.acf", in: root)
        try write("""
        "libraryfolders" { "0" { "path" "\(root.path)" "label" "{" } }
        """, to: "steamapps/libraryfolders.vdf", in: root)

        XCTAssertNoThrow(try GameInstallationDiscovery.discoverLibraryRoots(selectedRoot: root))
        let result = GameInstallationDiscovery.inspect(profile: try GameProfile(steamID: "570", title: "Dota 2"), libraryRoots: [root])
        XCTAssertEqual(result.state, .installed)
        XCTAssertEqual(result.directory, directory.path)
    }

    func testCaseInsensitiveDuplicateManifestFieldsAreRejected() throws {
        let root = try temporaryDirectory()
        try createDirectory("steamapps/common/Dota 2", in: root)
        try write("""
        "AppState" { "appid" "570" "APPID" "730" "StateFlags" "4" "installdir" "Dota 2" }
        """, to: "steamapps/appmanifest_570.acf", in: root)
        let result = GameInstallationDiscovery.inspect(profile: try GameProfile(steamID: "570", title: "Dota 2"), libraryRoots: [root])
        XCTAssertEqual(result.state, .unavailable)
        XCTAssertFalse(result.isInstalled)
    }

    func testManifestDirectorySymlinkCannotEscapeChosenLibrary() throws {
        let root = try temporaryDirectory()
        let outside = try createDirectory("outside", in: root)
        let common = try createDirectory("steamapps/common", in: root)
        try FileManager.default.createSymbolicLink(at: common.appendingPathComponent("Dota 2"), withDestinationURL: outside)
        try write(manifest(), to: "steamapps/appmanifest_570.acf", in: root)
        let result = GameInstallationDiscovery.inspect(profile: try GameProfile(steamID: "570", title: "Dota 2"), libraryRoots: [root])
        XCTAssertEqual(result.state, .unavailable)
        XCTAssertFalse(result.isInstalled)
    }

    func testManifestAllowsBOMCommentsAndCaseInsensitiveFieldNames() throws {
        let root = try temporaryDirectory()
        let directory = try createDirectory("steamapps/common/Dota 2", in: root)
        try write("""
        \u{feff}// synthetic metadata comment
        "appstate"
        {
            "APPID" "570" // a comment after a value
            "stateflags" "4"
            "INSTALLDIR" "Dota 2"
        }
        """, to: "steamapps/appmanifest_570.acf", in: root)
        let result = GameInstallationDiscovery.inspect(profile: try GameProfile(steamID: "570", title: "Dota 2"), libraryRoots: [root])
        XCTAssertEqual(result.state, .installed)
        XCTAssertEqual(result.directory, directory.path)
    }

    func testOldLibraryFoldersFormatReadsDirectPathsAndDeduplicatesSteamapps() throws {
        let root = try temporaryDirectory()
        let external = root.appendingPathComponent("offline old library")
        try write("""
        "libraryfolders"
        {
            "TimeNextStatsReport" "123"
            "0" "\(root.path)"
            "1" "\(root.appendingPathComponent("steamapps").path)"
            "2" "\(external.path)"
        }
        """, to: "steamapps/libraryfolders.vdf", in: root)
        let roots = try GameInstallationDiscovery.discoverLibraryRoots(selectedRoot: root)
        XCTAssertEqual(roots.count, 2)
        XCTAssertTrue(roots.contains { $0.standardizedFileURL.path == external.path })
    }

    func testSelectedDirectoryMustBeADirectoryAndAbsolute() throws {
        let root = try temporaryDirectory()
        let file = root.appendingPathComponent("ordinary-file")
        try Data("metadata".utf8).write(to: file)
        for path in [file.path, "relative/game"] {
            let profile = try GameProfile(steamID: "570", title: "Dota 2", installDirectory: path)
            let result = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [])
            XCTAssertEqual(result.state, .unavailable, path)
            XCTAssertFalse(result.isInstalled, path)
        }
    }

    func testWindowsLibraryPathsRequireAnExplicitDriveMapping() throws {
        let root = try temporaryDirectory()
        let drive = try createDirectory("drive_c", in: root)
        let mappedLibrary = URL(fileURLWithPath: try physicalPath(drive), isDirectory: true)
            .appendingPathComponent("Games/SteamLibrary", isDirectory: true)
        try write(#""libraryfolders" { "0" { "path" "C:\\Games\\SteamLibrary" } }"#,
                  to: "steamapps/libraryfolders.vdf", in: root)

        let unmapped = try GameInstallationDiscovery.discoverLibraryRoots(selectedRoot: root)
        XCTAssertEqual(unmapped.map(\.path), [root.path])
        XCTAssertTrue(unmapped.allSatisfy(\.hasDirectoryPath))
        let mapped = try GameInstallationDiscovery.discoverLibraryRoots(selectedRoot: root, driveMappings: ["c": drive])
        XCTAssertEqual(mapped.count, 2)
        XCTAssertTrue(mapped.contains { $0.standardizedFileURL.path == mappedLibrary.path })
        // Discovery retains this mapped, currently absent library for an honest
        // unavailable status without opening a process or changing an installation.
        let result = GameInstallationDiscovery.inspect(profile: try GameProfile(steamID: "570", title: "Dota 2"), libraryRoots: [mappedLibrary])
        XCTAssertEqual(result.state, .unavailable)
    }

    func testWindowsMappingsCannotTraverseOrFollowSymlinksOutsideTheirDrive() throws {
        let root = try temporaryDirectory()
        let drive = try createDirectory("drive_c", in: root)
        let outside = try createDirectory("outside", in: root)
        try FileManager.default.createSymbolicLink(at: drive.appendingPathComponent("escape"), withDestinationURL: outside)
        try write(#""libraryfolders" { "0" "C:\\..\\outside" "1" "C:\\escape\\SteamLibrary" }"#,
                  to: "steamapps/libraryfolders.vdf", in: root)

        let roots = try GameInstallationDiscovery.discoverLibraryRoots(selectedRoot: root, driveMappings: ["C": drive])
        XCTAssertEqual(roots.map(\.path), [root.path])
    }

    func testInDriveSymlinksRetainCanonicalOfflineLibraries() throws {
        let root = try temporaryDirectory()
        let drive = try createDirectory("drive_c", in: root)
        let target = try createDirectory("drive_c/actual", in: root)
        try FileManager.default.createSymbolicLink(atPath: drive.appendingPathComponent("relative").path,
                                                  withDestinationPath: "actual")
        try FileManager.default.createSymbolicLink(at: drive.appendingPathComponent("absolute"), withDestinationURL: target)
        try write(#""libraryfolders" { "0" "C:\\relative\\SteamLibrary" "1" "C:\\absolute\\AnotherLibrary" }"#,
                  to: "steamapps/libraryfolders.vdf", in: root)

        let roots = try GameInstallationDiscovery.discoverLibraryRoots(selectedRoot: root, driveMappings: ["c": drive])
        let physicalTarget = try physicalPath(target)
        XCTAssertEqual(Set(roots.map(\.path)), Set([root.path, physicalTarget + "/SteamLibrary", physicalTarget + "/AnotherLibrary"]))
        XCTAssertTrue(roots.allSatisfy(\.hasDirectoryPath))
    }

    func testBrokenCyclicOrNonDirectoryDriveAncestorsCannotBecomeLibraries() throws {
        let root = try temporaryDirectory()
        let drive = try createDirectory("drive_c", in: root)
        try FileManager.default.createSymbolicLink(atPath: drive.appendingPathComponent("broken").path,
                                                  withDestinationPath: "missing-target")
        try FileManager.default.createSymbolicLink(atPath: drive.appendingPathComponent("cycle").path,
                                                  withDestinationPath: "cycle")
        try Data("ordinary file".utf8).write(to: drive.appendingPathComponent("file"))
        try write(#""libraryfolders" { "0" "C:\\broken\\SteamLibrary" "1" "C:\\cycle\\SteamLibrary" "2" "C:\\file\\SteamLibrary" }"#,
                  to: "steamapps/libraryfolders.vdf", in: root)

        let roots = try GameInstallationDiscovery.discoverLibraryRoots(selectedRoot: root, driveMappings: ["c": drive])
        XCTAssertEqual(roots.map(\.path), [root.path])
    }

    func testMetadataSymlinkOutsideSelectedLibraryIsUnavailable() throws {
        let root = try temporaryDirectory()
        let apps = try createDirectory("steamapps", in: root)
        try createDirectory("steamapps/common/Dota 2", in: root)
        try write(manifest(), to: "outside/appmanifest.acf", in: root)
        try FileManager.default.createSymbolicLink(at: apps.appendingPathComponent("appmanifest_570.acf"),
                                                  withDestinationURL: root.appendingPathComponent("outside/appmanifest.acf"))

        let result = GameInstallationDiscovery.inspect(profile: try GameProfile(steamID: "570", title: "Dota 2"), libraryRoots: [root])
        XCTAssertEqual(result.state, .unavailable)
        XCTAssertFalse(result.isInstalled)
    }

    func testInstalledBitCannotHideMissingCorruptOrUninstallingFiles() throws {
        let root = try temporaryDirectory()
        try createDirectory("steamapps/common/Dota 2", in: root)
        let profile = try GameProfile(steamID: "570", title: "Dota 2")
        for flags in [4 | 32, 4 | 128, 4 | 2048] {
            try write(manifest(flags: String(flags)), to: "steamapps/appmanifest_570.acf", in: root)
            let result = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [root])
            XCTAssertEqual(result.state, .unavailable, "StateFlags \(flags)")
            XCTAssertFalse(result.isInstalled, "StateFlags \(flags)")
        }
    }

    func testConflictingOrNewStateFlagsDoNotClaimAnInstallationIsReady() throws {
        let root = try temporaryDirectory()
        try createDirectory("steamapps/common/Dota 2", in: root)
        let profile = try GameProfile(steamID: "570", title: "Dota 2")
        for flags in [4 | 1, 4 | 4_194_304] {
            try write(manifest(flags: String(flags)), to: "steamapps/appmanifest_570.acf", in: root)
            let result = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [root])
            XCTAssertEqual(result.state, .unknown, "StateFlags \(flags)")
            XCTAssertFalse(result.isInstalled, "StateFlags \(flags)")
        }
    }

    func testSelectedDirectoryDoesNotHideDamageOrUnknownStateForThatSameInstallation() throws {
        let root = try temporaryDirectory()
        let directory = try createDirectory("steamapps/common/Dota 2", in: root)
        let profile = try GameProfile(steamID: "570", title: "Dota 2", installDirectory: directory.path)
        let cases: [(Int, GameInstallationState)] = [(4 | 128, .unavailable), (4 | 4_194_304, .unknown)]
        for (flags, state) in cases {
            try write(manifest(flags: String(flags)), to: "steamapps/appmanifest_570.acf", in: root)
            let result = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [root])
            XCTAssertEqual(result.state, state, "StateFlags \(flags)")
            XCTAssertFalse(result.isInstalled, "StateFlags \(flags)")
        }
    }

    func testMovedSelectedDirectoryCanOverrideMissingOldInstallationDirectory() throws {
        let root = try temporaryDirectory()
        let moved = try createDirectory("moved/Dota 2", in: root)
        try write(manifest(), to: "steamapps/appmanifest_570.acf", in: root)
        let profile = try GameProfile(steamID: "570", title: "Dota 2", installDirectory: moved.path)
        let result = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [root])
        XCTAssertEqual(result.state, .installed)
        XCTAssertEqual(result.directory, moved.path)
    }
}

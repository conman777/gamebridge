import Foundation
import XCTest
@testable import GameBridgeCore

final class SteamClientArchiveTests: XCTestCase {
    private func workspace() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Valve archive \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Fixture generation is development-only. The shipping installer never invokes Python.
    private func fixture(_ name: String, under root: URL) throws -> URL {
        let file = root.appendingPathComponent("synthetic.zip")
        let script = #"""
        import stat, sys, zipfile
        with open(sys.argv[1], 'wb') as stream:
            stream.write(bytes(range(20)))
            with zipfile.ZipFile(stream, 'w', zipfile.ZIP_DEFLATED) as archive:
                archive.writestr(r'bin\folder\example.bin', b'data')
                case = sys.argv[2]
                if case == 'valid':
                    archive.writestr(r'public\folder/asset name.txt', b'shared')
                elif case == 'link':
                    entry = zipfile.ZipInfo('linked')
                    entry.create_system = 3
                    entry.external_attr = (stat.S_IFLNK | 0o777) << 16
                    archive.writestr(entry, 'bin')
                elif case == 'collision':
                    archive.writestr('bin/folder/example.bin', b'conflict')
                else:
                    archive.writestr(case, b'bad')
        """#
        _ = try ProcessRunner.capture("/usr/bin/python3", ["-c", script, file.path, name])
        return file
    }

    func testHeaderAndMixedWindowsPathsExtractInAStagingDirectoryWithSpaces() throws {
        let root = try workspace()
        let source = try fixture("valid", under: root)
        try SteamWin64Manifest.validateAndExtractZip(source, to: root)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("bin/folder/example.bin")), Data("data".utf8))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("public/folder/asset name.txt")), Data("shared".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("public\\folder").path))
    }

    func testPreflightRejectsInvalidPathsAndLinksBeforeWritingTheFirstFile() throws {
        for name in ["link", "collision", #"bin\..\other"#, #"C:\other"#, "../other"] {
            let root = try workspace()
            let source = try fixture(name, under: root)
            XCTAssertThrowsError(try SteamWin64Manifest.validateAndExtractZip(source, to: root), name)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("bin").path), name)
        }
    }

    func testRejectsRedirectedStagingFoldersAndNonZipInput() throws {
        let root = try workspace()
        let source = try fixture("valid", under: root)
        let other = try workspace()
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createSymbolicLink(at: bin, withDestinationURL: other)
        XCTAssertThrowsError(try SteamWin64Manifest.validateAndExtractZip(source, to: root))
        XCTAssertThrowsError(try SteamWin64Manifest.validateAndExtractZip(source, to: bin))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: other.path), [])
        try Data("not a zip".utf8).write(to: source)
        XCTAssertThrowsError(try SteamWin64Manifest.validateAndExtractZip(source, to: other))
    }

    func testStageClientRefusesExistingFilesBeforeDownloading() async throws {
        let root = try workspace()
        let cache = root.appendingPathComponent("downloads")
        let existing = root.appendingPathComponent("game.dat")
        try Data("existing game".utf8).write(to: existing)
        do {
            _ = try await SteamWin64Manifest.stageClient(in: root, cacheDir: cache, progress: { _ in })
            XCTFail("Expected staging to stop")
        } catch let error as BridgeError {
            XCTAssertTrue(error.message.contains("empty folder"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertEqual(try Data(contentsOf: existing), Data("existing game".utf8))
    }

    /// Explicit network integration check. Exercise staging and publication
    /// into disposable folders only. Never launch Wine or the client.
    func testOptionalWindowsClientStaging() async throws {
        guard ProcessInfo.processInfo.environment["GAMEBRIDGE_VERIFY_STEAM_ARCHIVES"] == "1" else {
            throw XCTSkip("Enable the full Valve package download explicitly.")
        }
        let stage = try workspace()
        let cache = try workspace()
        let manifest = try await SteamWin64Manifest.stageClient(in: stage, cacheDir: cache, progress: { _ in })
        XCTAssertTrue(FileManager.default.fileExists(atPath: stage.appendingPathComponent("package/steam_client_win64.manifest").path))
        XCTAssertEqual(try WindowsExecutable.inspect(stage.appendingPathComponent("steam.exe")).architecture, .x64)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: cache.path).contains { $0.hasPrefix(".download-") })
        let prefix = try workspace()
        let steam = prefix.appendingPathComponent("Program Files (x86)/Steam")
        let existing = steam.appendingPathComponent("steamapps/common/Existing game/data.bin")
        try FileManager.default.createDirectory(at: existing.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: existing)
        try BridgeService.publishSteamClient(from: stage, into: steam)
        XCTAssertEqual(try Data(contentsOf: existing), Data("keep".utf8))
        XCTAssertEqual(try WindowsExecutable.inspect(steam.appendingPathComponent("steam.exe")).architecture, .x64)
        XCTAssertEqual(try Data(contentsOf: cache.appendingPathComponent("steam_client_win64")),
                       try Data(contentsOf: steam.appendingPathComponent("package/steam_client_win64.manifest")))
        XCTAssertThrowsError(try BridgeService.publishSteamClient(from: stage, into: steam))
        print("Verified Valve client \(manifest.version), \(manifest.packages.count) packages, " +
              "\(manifest.packages.reduce(Int64(0)) { $0 + $1.size }) bytes. Preserved existing data. Client not started.")
    }

    func testOptionalPinnedValveResourceArchive() throws {
        guard let path = ProcessInfo.processInfo.environment["GAMEBRIDGE_VALVE_FIXTURE"] else {
            throw XCTSkip("No optional public Valve resource fixture supplied.")
        }
        let root = try workspace()
        let archive = URL(fileURLWithPath: path)
        let expected = "5bdb97ec734f035c1d06a59b62980028b1b05b920c544ae3673b1a515d3d507e"
        guard try Download.sha256(archive, maxBytes: 100_000) == expected else {
            return XCTFail("Unexpected Steam resource fixture")
        }
        try SteamWin64Manifest.validateAndExtractZip(archive, to: root)
        let first = root.appendingPathComponent("graphics/chkIndeterminate@2x.tga")
        XCTAssertEqual(try Data(contentsOf: first).count, 7074)
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        let actual = try XCTUnwrap(files?.allObjects as? [URL]).filter { url in
            try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        }
        XCTAssertEqual(actual.count, 109)
    }
}

import Foundation
import XCTest
@testable import GameBridgeCore

/// Synthetic APFS files only. Launching Steam or a game is never part of these checks.
final class PoE2SetupTests: XCTestCase {
    let receipt = Data(#""AppState" { "appid" "2694490" "installdir" "Path of Exile 2" "StateFlags" "4" }"#.utf8)
    let bundle = "Bundles2/Data/a.bundle.bin"
    let original = Data("unchanged".utf8)

    private func fixture() throws -> (URL, URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? fm.removeItem(at: root) }
        let mac = root.appendingPathComponent("Mac/steamapps")
        let game = mac.appendingPathComponent("common/Path of Exile 2")
        let windows = root.appendingPathComponent("Windows/steamapps")
        for sub in ["Bundles2/Data", "PathOfExileClient.app", "Art/Videos", "Bundles2/ShadersMetal/Folders/00"] {
            try fm.createDirectory(at: game.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try receipt.write(to: mac.appendingPathComponent(PoE2Setup.manifest))
        try original.write(to: game.appendingPathComponent(bundle))
        try original.write(to: game.appendingPathComponent("Art/Videos/intro.bk2"))
        try original.write(to: game.appendingPathComponent("Bundles2/Data/ignore.exe"))
        try original.write(to: game.appendingPathComponent("Bundles2/ShadersMetal/Folders/00/shadercachemetal.1.bundle.bin"))
        try original.write(to: game.appendingPathComponent("Bundles2/Data/ShaderCacheMetal.bundle.bin"))
        try fm.createSymbolicLink(at: game.appendingPathComponent("Bundles2/link.bundle.bin"),
                                  withDestinationURL: game.appendingPathComponent(bundle))
        return (game, windows)
    }

    func testIndependentClonesExcludeExecutablesReceiptsAndLinks() throws {
        let fm = FileManager.default
        let (source, windows) = try fixture()
        let target = windows.appendingPathComponent("common/Path of Exile 2")
        let staged = try PoE2Setup.stage(source: source, apps: windows) { _ in }
        XCTAssertEqual(staged.files, 2)
        XCTAssertEqual(staged.bytes, Int64(original.count * 2))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent(bundle)), original)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("Art/Videos/intro.bk2")), original)
        XCTAssertFalse(fm.fileExists(atPath: windows.appendingPathComponent(PoE2Setup.manifest).path))
        for excluded in ["PathOfExileClient.app", "Bundles2/link.bundle.bin", "Bundles2/Data/ignore.exe",
                         "Bundles2/ShadersMetal", "Bundles2/Data/ShaderCacheMetal.bundle.bin"] {
            XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent(excluded).path))
        }
        try Data("changed".utf8).write(to: target.appendingPathComponent(bundle))
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent(bundle)), original)
        XCTAssertThrowsError(try PoE2Setup.stage(source: source, apps: windows) { _ in })
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent(bundle)), Data("changed".utf8))
    }

    func testRefusesWindowsReceiptsActiveDownloadsAndEmptyBundles() throws {
        let fm = FileManager.default
        let (source, windows) = try fixture()
        let download = windows.appendingPathComponent("downloading/2694490")
        try fm.createDirectory(at: download, withIntermediateDirectories: true)
        XCTAssertThrowsError(try PoE2Setup.stage(source: source, apps: windows) { _ in })
        try fm.removeItem(at: download)
        let manifest = windows.appendingPathComponent(PoE2Setup.manifest)
        try receipt.write(to: manifest)
        XCTAssertThrowsError(try PoE2Setup.stage(source: source, apps: windows) { _ in })
        XCTAssertEqual(try Data(contentsOf: manifest), receipt)
        try fm.removeItem(at: manifest)
        try fm.removeItem(at: source.appendingPathComponent(bundle))
        try original.write(to: source.appendingPathComponent("Bundles2/_.index.bin"))
        XCTAssertThrowsError(try PoE2Setup.stage(source: source, apps: windows) { _ in })
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: windows.appendingPathComponent("common").path).isEmpty)
    }
}

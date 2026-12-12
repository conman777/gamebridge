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

    func testWindowsRendererIsOnlyAHintAndNeverChangesTheFile() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? fm.removeItem(at: root) }
        let paths = BridgePaths(root: root)
        let documents = paths.prefix.appendingPathComponent("drive_c/users/\(NSUserName())/Documents")
        let file = documents.appendingPathComponent("My Games/Path of Exile 2/poe2_production_Config.ini")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("\u{feff}[DISPLAY]\r\nrenderer_type = DirectX11\r\n[OTHER]\r\nrenderer_type=Vulkan\r\n".utf8)
        try original.write(to: file)
        let automatic = try GameCompatibilityPlan.steam(PoE2Setup.profile, paths: paths)
        XCTAssertEqual(automatic.selection, "Windows game settings")
        XCTAssertEqual(automatic.renderer, .dx11)
        XCTAssertFalse(automatic.arguments.contains("--enable-dx12-pso-cache"))
        let forced = try GameProfile(steamID: "2694490", title: "PoE 2", renderer: .dx12)
        let manual = try GameCompatibilityPlan.steam(forced, paths: paths)
        XCTAssertEqual(manual.renderer, .dx12)
        XCTAssertTrue(manual.warnings.contains { $0.contains("leaves the game settings unchanged") })
        let off = try GameProfile(steamID: "2694490", title: "PoE 2", useGameRules: false)
        XCTAssertNotEqual(try GameCompatibilityPlan.steam(off, paths: paths).selection, "Windows game settings")
        XCTAssertNotEqual(try GameCompatibilityPlan.steam(PoE2Setup.profile, paths: paths, inspectFiles: false).selection,
                          "Windows game settings")
        XCTAssertEqual(try Data(contentsOf: file), original)

        for text in ["[DISPLAY]\nrenderer_type=Vulkan\nrenderer_type=DirectX12", "[DISPLAY]\nrenderer_type=Metal",
                     "[Other]\nrenderer_type=Vulkan", "[DISPLAY]\nrenderer_type=Vulkan\n" + String(repeating: "x", count: 262144)] {
            try Data(text.utf8).write(to: file)
            XCTAssertNil(PoE2Setup.windowsRenderer(in: paths.prefix))
        }
        try Data("[DISPLAY]\nrenderer_type=Vulkan\n".utf8).write(to: file)
        XCTAssertEqual(PoE2Setup.windowsRenderer(in: paths.prefix), .vulkan)
        let outside = root.appendingPathComponent("Mac documents")
        try fm.moveItem(at: documents, to: outside)
        try fm.createSymbolicLink(at: documents, withDestinationURL: outside)
        XCTAssertNil(PoE2Setup.windowsRenderer(in: paths.prefix))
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

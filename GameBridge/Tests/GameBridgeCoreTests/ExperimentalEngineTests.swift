import Darwin
import Foundation
import XCTest
@testable import GameBridgeCore

final class ExperimentalEngineTests: XCTestCase {
    private func workspace() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Engine test \(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testCatalogEvidenceStaysWithOriginalEngineAndPreservesPersonalReports() throws {
        for id in ["730", "2694490"] {
            let game = try XCTUnwrap(GameCatalog.entry(steamID: id)?.profile)
            XCTAssertEqual(GameCatalog.compatibility(for: game, providerID: ExperimentalEngine.id).status, .verified)
            let plain = try GameProfile(steamID: id, title: game.title)
            for engine in [ExperimentalEngine.metalID, ExperimentalEngine.legacyID,
                           ExperimentalEngine.compatID, "other"] {
                XCTAssertEqual(GameCatalog.compatibility(for: game, providerID: engine).status, .untested)
                XCTAssertEqual(GameCatalog.compatibility(for: plain, providerID: engine).status, .untested)
            }
            for status in GameCompatibilityStatus.allCases {
                let report = GameCompatibility(status: status, evidence: "Local test")
                let personal = try GameProfile(steamID: id, title: game.title, compatibility: report)
                XCTAssertEqual(GameCatalog.compatibility(for: personal, providerID: ExperimentalEngine.metalID), report)
            }
        }
    }

    func testHostRecommendationsAndOriginalAlphaBinaryFloor() throws {
        let old = EngineHost(architecture: "arm64", osVersion: "14.7", rosettaInstalled: true)
        let current = EngineHost(architecture: "arm64", osVersion: "26.7.3", rosettaInstalled: false)
        let later = EngineHost(architecture: "arm64", osVersion: "28", rosettaInstalled: true)
        let vm = EngineHost(architecture: "arm64", osVersion: "26", rosettaInstalled: true, appleFamily7: false)
        XCTAssertEqual(ExperimentalEngine.recommended(on: vm), ExperimentalEngine.compatID)
        XCTAssertNotNil(ExperimentalEngine.graphicsWarning(ExperimentalEngine.metalID, on: vm))
        XCTAssertTrue(ExperimentalEngine.usesViewportDriver(ExperimentalEngine.metalID, on: vm))
        XCTAssertFalse(ExperimentalEngine.usesViewportDriver(ExperimentalEngine.legacyID, on: vm))
        XCTAssertTrue(ExperimentalEngine.graphicsWarning(ExperimentalEngine.legacyID, on: vm)?.contains("Rosetta") == true)
        for family: Bool? in [true, nil] {
            let mac = EngineHost(architecture: "arm64", osVersion: "26", rosettaInstalled: true, appleFamily7: family)
            XCTAssertFalse(ExperimentalEngine.usesViewportDriver(ExperimentalEngine.metalID, on: mac))
            XCTAssertFalse(ExperimentalEngine.usesViewportDriver(ExperimentalEngine.legacyID, on: mac))
        }
        XCTAssertNil(ExperimentalEngine.graphicsWarning(ExperimentalEngine.compatID, on: vm))
        XCTAssertEqual(ExperimentalEngine.recommended(on: old), ExperimentalEngine.compatID)
        XCTAssertEqual(ExperimentalEngine.recommended(on: current), ExperimentalEngine.metalID)
        XCTAssertNotNil(ExperimentalEngine.installationIssue(ExperimentalEngine.metalID, on: old))
        XCTAssertNil(ExperimentalEngine.installationIssue(ExperimentalEngine.metalID, on: current))
        XCTAssertNotNil(ExperimentalEngine.installationIssue(ExperimentalEngine.legacyID, on: later))
        XCTAssertNotNil(ExperimentalEngine.installationIssue(ExperimentalEngine.legacyID, on: current))
        XCTAssertNotNil(ExperimentalEngine.installationIssue(ExperimentalEngine.id, on: current))
        XCTAssertNil(ExperimentalEngine.installationIssue(ExperimentalEngine.id, on: later))
        func fixture(_ hash: String) -> EngineProviderManifest {
            EngineProviderManifest(id: ExperimentalEngine.id, name: "Fixture", version: "0.3",
                architecture: "arm64", minOS: "14", rosettaRequired: false, wineRelativePath: "wine",
                wineserverRelativePath: "wineserver",
                components: [.init(path: "wine/lib/wine/aarch64-unix/ntdll.so", sha256: hash)])
        }
        let alpha = fixture("6bd8be11add358b9521701693762ef8f9ef5620970237c8e8b1d45e02f0572c2")
        XCTAssertEqual(alpha.effectiveMinimumOS, "27.2")
        XCTAssertTrue(alpha.compatibilityIssues(on: current).contains { $0.contains("pipe2") })
        XCTAssertTrue(alpha.compatibilityIssues(on: later).isEmpty)
        XCTAssertTrue(fixture(String(repeating: "1", count: 64)).compatibilityIssues(on: old).isEmpty)
    }

    func testRosettaSupportRequiresIntactToolsInsideTheAppAndAnUnredirectedStage() throws {
        let folder = try workspace()
        func resource(_ name: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(name.utf8).write(to: url)
            XCTAssertEqual(chmod(url.path, 0o755), 0)
            return url
        }
        let decoder = try resource("MacOS/gamebridge-unpack")
        let receipt = folder.appendingPathComponent("Resources/distribution-inventory.json")
        try FileManager.default.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hashes = ["decoderSHA256": try Download.sha256(decoder)]
        try JSONEncoder().encode(["rosettaTools": hashes]).write(to: receipt)
        XCTAssertNoThrow(try RosettaSupport(contents: folder))
        XCTAssertThrowsError(try RosettaSupport(contents: nil))
        let provider = folder.appendingPathComponent("provider")
        try FileManager.default.createDirectory(at: provider, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: provider.appendingPathComponent("wine"), withDestinationURL: folder)
        XCTAssertThrowsError(try DirectMetal.stageFile(decoder, at: RosettaSupport.driver, in: provider))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("lib/libMoltenVK.dylib").path))
        try Data([1]).write(to: decoder)
        XCTAssertThrowsError(try RosettaSupport(contents: folder))
        XCTAssertThrowsError(try DirectMetal.stageFile(decoder, at: "../winemac.so", in: provider))
    }

    func testMetalBindingChangeIsLimitedToTheObservedHost() {
        func selected(_ os: String, _ family: Bool?) -> Bool {
            ExperimentalEngine.rebindsMetalTables(on: .init(architecture: "arm64", osVersion: os,
                                                            rosettaInstalled: false, appleFamily7: family))
        }
        XCTAssertTrue(selected("15.7.3", false))
        XCTAssertFalse(selected("15.7.3", true))
        XCTAssertFalse(selected("15.7.3", nil))
        XCTAssertFalse(selected("14.8", false))
        XCTAssertFalse(selected("26.7.3", false))
    }

    func testHostRequiresVerifiedWineAndMetalFiles() throws {
        let folder = try workspace()
        let receipt = folder.appendingPathComponent("host.json")
        func write(_ entries: [String: [String: Any]]) throws {
            try JSONSerialization.data(withJSONObject: entries).write(to: receipt)
        }
        var entries: [String: [String: Any]] = [:]
        for path in ExperimentalEngine.replacements {
            let file = folder.appendingPathComponent((path as NSString).lastPathComponent)
            try Data(path.utf8).write(to: file)
            XCTAssertEqual(chmod(file.path, 0o755), 0)
            entries[path] = ["sha256": try Download.sha256(file), "executable": true]
        }
        try write(entries)
        XCTAssertEqual(try ExperimentalEngine.verifiedHost(at: folder).count, 7)
        var missing = entries
        missing[ExperimentalEngine.metalDriver] = nil
        try write(missing)
        XCTAssertThrowsError(try ExperimentalEngine.verifiedHost(at: folder))
        var extra = entries
        extra["../other"] = entries["wine/bin/wineserver"]
        try write(extra)
        XCTAssertThrowsError(try ExperimentalEngine.verifiedHost(at: folder))
        try write(entries)
        let file = folder.appendingPathComponent("ntdll.so")
        let outside = folder.appendingPathComponent("other")
        try FileManager.default.moveItem(at: file, to: outside)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        XCTAssertThrowsError(try ExperimentalEngine.verifiedHost(at: folder))
        try FileManager.default.removeItem(at: file)
        try Data("changed".utf8).write(to: file)
        XCTAssertEqual(chmod(file.path, 0o755), 0)
        XCTAssertThrowsError(try ExperimentalEngine.verifiedHost(at: folder))
    }

    func testDirectMetalUsesCorrectWineArchitectureAndNeverExtractsInstallScripts() throws {
        for legacy in [false, true] {
            let files = DirectMetal.files(rosetta: legacy)
            XCTAssertFalse(files.keys.contains(where: { $0.hasSuffix(".sh") || $0.contains("nvapi") }))
            XCTAssertEqual(files.keys.contains("i386-windows/d3d11.dll"), legacy)
            XCTAssertFalse(files.keys.contains("i386-windows/d3d12.dll"))
            XCTAssertTrue(files.keys.contains(legacy ? "x86_64-windows/d3d12.dll" : "aarch64-windows/d3d12.dll"))
            XCTAssertEqual(DirectMetal.capabilities(rosetta: legacy).contains("mullion-d3d11-metal-x86"), legacy)
            XCTAssertEqual(DirectMetal.libraries(rosetta: legacy).count, legacy ? 10 : 6)
        }
    }

    func testDirectMetalManifestRequiresTheBridgeAndEveryPrefixComponent() throws {
        for legacy in [false, true] {
            let root = try workspace()
            let id = legacy ? ExperimentalEngine.legacyID : ExperimentalEngine.metalID
            var files = Array(DirectMetal.files(rosetta: legacy).values) + ["wine/bin/wine", "wine/bin/wineserver"]
            for arch in legacy ? ["i386", "x86_64"] : ["aarch64"] {
                files += ["ddraw.dll", "gdi32.dll", "wined3d.dll"].map { "wine/lib/wine/\(arch)-windows/" + $0 }
            }
            if legacy { files += RosettaSupport.requiredFiles }
            if !legacy { files.append("fex/libarm64ecfex.dll") }
            for path in files {
                let url = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(path.utf8).write(to: url)
                XCTAssertEqual(chmod(url.path, 0o755), 0)
            }
            let manifest = try ExperimentalEngine.makeManifest(for: id, at: root)
            XCTAssertEqual(manifest.registryEntries.count, legacy ? 0 : 1)
            XCTAssertFalse(manifest.dualDXGI)
            XCTAssertNil(GameCompatibilityPlan.requirementIssue(PoE2Setup.profile, capabilities: manifest.graphicsCapabilities))
            let metadata = root.appendingPathComponent("provider.json")
            try JSONEncoder().encode(manifest).write(to: metadata)
            let paths = BridgePaths(root: root, providerRoot: root)
            let plan = try GameCompatibilityPlan.steam(PoE2Setup.profile, paths: paths)
            XCTAssertEqual(plan.backend, "mullion-d3d12-metal")
            XCTAssertEqual(paths.prefix.lastPathComponent, id)
            let classic = try GameProfile(steamID: "99", title: "2D fixture", renderer: .ddraw)
            let twoD = try GameCompatibilityPlan.steam(classic, paths: paths)
            XCTAssertEqual(twoD.backend, "wined3d-ddraw-gdi")
            let legacyCommand = CommandPlan.plannedGame(paths, profile: classic, plan: twoD)
            XCTAssertEqual(legacyCommand.environment["WINE_D3D_CONFIG"], "renderer=gdi")
            let base = CommandPlan.wine(paths, arguments: ["application.exe"])
            XCTAssertEqual(base.environment["WINE_D3D_CONFIG"], legacy ? "renderer=vulkan" : nil)
            if legacy {
                XCTAssertTrue(Set(manifest.graphicsCapabilities).isSuperset(of: RosettaSupport.capabilities))
                XCTAssertTrue(EngineCheckProbe.selected(for: id).contains(.present11x86))
                for path in [RosettaSupport.driver, "wine/lib/wine/i386-windows/d3d11.dll", "wine/lib/wine/i386-windows/ddraw.dll"] {
                    let item = root.appendingPathComponent(path)
                    try FileManager.default.removeItem(at: item)
                    XCTAssertThrowsError(try ExperimentalEngine.makeManifest(for: id, at: root))
                    try Data(path.utf8).write(to: item)
                }
            }
            XCTAssertTrue(plan.overrides(for: manifest).isEmpty)
            let command = CommandPlan.plannedGame(paths, profile: PoE2Setup.profile, plan: plan, install: false)
            for key in ["VK_DRIVER_FILES", "VKD3D_SHADER_CACHE_PATH", "DXMT_FRAME_TELEMETRY_PATH",
                        "DXMT_SHADER_CACHE_PATH", "WINE_VULKAN_MASK_UNSUPPORTED_GEOMETRY_SHADER"] {
                XCTAssertNil(command.environment[key])
            }
            XCTAssertFalse((command.environment["WINEDLLOVERRIDES"] ?? "").contains("dxgi="))
            let isolated = paths.standalone(root.appendingPathComponent("game.exe"))
            XCTAssertTrue(isolated.prefix.path.contains("/standalone/" + id + "/"))
            XCTAssertFalse(manifest.hasViewportDriver)
            if legacy {
                let foreign = DirectMetal.root + "x86_64-unix/airconv.so"
                let paths = Set(manifest.components.map(\.path)).union([foreign])
                XCTAssertThrowsError(try manifest.validateDirectMetal(paths: paths))
            } else {
                let alternate = try workspace().appendingPathComponent("viewport.so")
                let replacement = Data("alternate encoder".utf8)
                try replacement.write(to: alternate)
                try DirectMetal.installViewport(alternate, at: root)
                let compiler = DirectMetal.compiler
                let bridge = DirectMetal.bridge(rosetta: legacy)
                XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(compiler)), Data(bridge.utf8))
                XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(bridge)), replacement)
                let patched = try ExperimentalEngine.makeManifest(for: id, at: root)
                XCTAssertTrue(patched.hasViewportDriver)
                let inventory = Set(patched.components.map(\.path))
                XCTAssertThrowsError(try manifest.validateDirectMetal(paths: inventory))
                XCTAssertThrowsError(try patched.validateDirectMetal(paths: inventory.subtracting([compiler])))
                XCTAssertThrowsError(try DirectMetal.installViewport(alternate, at: root))
            }
            try FileManager.default.removeItem(at: root.appendingPathComponent(DirectMetal.bridge(rosetta: legacy)))
            XCTAssertThrowsError(try ExperimentalEngine.makeManifest(for: id, at: root))
        }
    }
}

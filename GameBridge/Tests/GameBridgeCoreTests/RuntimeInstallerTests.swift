import XCTest
@testable import GameBridgeCore

/// Offline archives contain inert text, never a runnable Wine/game executable.
/// Only the system archive tool is used when the final offline suite is run.
final class RuntimeInstallerTests: XCTestCase {
    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("installer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func installer(_ root: URL) -> RuntimeInstaller {
        RuntimeInstaller(destination: root.appendingPathComponent("providers/example"),
                         downloads: root.appendingPathComponent("downloads"), logs: root.appendingPathComponent("logs"))
    }
    private func cachedArchive(_ root: URL, version: String) throws -> RuntimeArchiveSpec {
        let source = root.appendingPathComponent("source-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("bin"), withIntermediateDirectories: true)
        var components: [EngineComponent] = []
        for name in ["wine", "wineserver"] {
            let file = source.appendingPathComponent("bin/" + name)
            try Data("INERT FILE \(name) \(version), no executable program".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            components.append(EngineComponent(path: "bin/" + name, sha256: try Download.sha256(file), executable: true))
        }
        let manifest = EngineProviderManifest(id: "example", name: "Metadata fixture", version: version,
                                              architecture: "universal", minOS: "14.0", rosettaRequired: false,
                                              wineRelativePath: "bin/wine", wineserverRelativePath: "bin/wineserver", components: components)
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("provider.json"))
        let archive = root.appendingPathComponent("archive-\(UUID().uuidString).tar")
        _ = try ProcessRunner.capture("/usr/bin/tar", ["-cf", archive.path, "-C", source.path, "."])
        let hash = try Download.sha256(archive)
        let downloads = root.appendingPathComponent("downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: archive, to: downloads.appendingPathComponent("runtime-\(hash).tar.xz"))
        return try RuntimeArchiveSpec(archiveURL: URL(string: "https://example.invalid/not-downloaded.tar.xz")!, sha256: hash, manifest: manifest)
    }
    func testInstallUpdateRepairAndRollbackRetainLastIntactProvider() async throws {
        let root = try temporaryRoot()
        let installer = installer(root)
        _ = try await installer.install(cachedArchive(root, version: "1"))
        XCTAssertEqual(EngineProvider(root: installer.destination).inspect().manifest?.version, "1")
        _ = try await installer.install(cachedArchive(root, version: "2"))
        XCTAssertEqual(EngineProvider(root: installer.previous).inspect().manifest?.version, "1")
        try Data("damaged current provider".utf8).write(to: installer.destination.appendingPathComponent("bin/wine"))
        _ = try await installer.install(cachedArchive(root, version: "3"), repair: true)
        XCTAssertEqual(EngineProvider(root: installer.previous).inspect().manifest?.version, "1")
        XCTAssertEqual(try installer.rollback().version, "1")
        XCTAssertEqual(EngineProvider(root: installer.destination).inspect().state, .ready)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: installer.destination.deletingLastPathComponent().path)
            .contains { $0.hasPrefix(".runtime-quarantine-") })
    }
    func testUnknownAndDataAncestorDestinationsAreRejectedWithoutReplacingFiles() async throws {
        let root = try temporaryRoot()
        let unknown = root.appendingPathComponent("personal")
        try FileManager.default.createDirectory(at: unknown, withIntermediateDirectories: true)
        let document = unknown.appendingPathComponent("keep.txt")
        try Data("preserve".utf8).write(to: document)
        let dangerous = RuntimeInstaller(destination: unknown, downloads: root.appendingPathComponent("downloads"), logs: root.appendingPathComponent("logs"))
        do { _ = try await dangerous.install(); XCTFail("Unknown nonempty directory must be rejected") }
        catch { XCTAssertTrue(error.localizedDescription.contains("unrecognized")) }
        XCTAssertEqual(try String(contentsOf: document), "preserve")
        let ancestor = RuntimeInstaller(destination: root, downloads: root.appendingPathComponent("downloads"), logs: root.appendingPathComponent("logs"))
        do { _ = try await ancestor.install(); XCTFail("An ancestor of application storage must be rejected") }
        catch { XCTAssertTrue(error.localizedDescription.contains("dedicated")) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: document.path))
    }
    func testProviderIdentityCannotBeReplacedByAnotherProviderPackage() async throws {
        let root = try temporaryRoot()
        let installer = installer(root)
        let original = try cachedArchive(root, version: "1")
        _ = try await installer.install(original)
        do { _ = try await installer.install(.standalone); XCTFail("Wrong provider ID must be rejected before download") }
        catch { XCTAssertTrue(error.localizedDescription.contains("selected provider")) }
        XCTAssertEqual(EngineProvider(root: installer.destination).inspect().manifest?.id, "example")
    }
    func testFilesystemAliasesCannotBypassProtectedStorageContainment() async throws {
        let root = try temporaryRoot()
        let physicalRoot = URL(fileURLWithPath: try EngineProvider.canonicalPath(root))
        let installer = RuntimeInstaller(destination: physicalRoot, downloads: root.appendingPathComponent("downloads"), logs: root.appendingPathComponent("logs"))
        do { _ = try await installer.install(); XCTFail("Physical aliases of storage ancestors must be rejected") }
        catch { XCTAssertTrue(error.localizedDescription.contains("dedicated")) }
        let service = BridgeService(paths: BridgePaths(root: root, providerRoot: physicalRoot))
        do { _ = try await service.installRuntime(); XCTFail("The application data root cannot become a provider") }
        catch { XCTAssertTrue(error.localizedDescription.contains("separate")) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }
}

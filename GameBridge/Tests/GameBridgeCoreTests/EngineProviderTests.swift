import XCTest
import CryptoKit
@testable import GameBridgeCore

final class EngineProviderTests: XCTestCase {
    private let host = EngineHost(architecture: "arm64", osVersion: "26.0", rosettaInstalled: true)
    private func fixture(experimental: Bool = false, architecture: String = "arm64") throws -> (URL, EngineProviderManifest) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("provider ' $(literal)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var components: [EngineComponent] = []
        for name in ["wine", "wineserver"] {
            let file = root.appendingPathComponent("bin/" + name)
            try Data("Metadata fixture only; never execute \(name)".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            components.append(EngineComponent(path: "bin/" + name, sha256: try Download.sha256(file), executable: true))
        }
        let manifest = EngineProviderManifest(id: "test-provider", name: "Fixture", version: "1.0",
                                              architecture: architecture, minOS: "14.0", rosettaRequired: architecture == "x86_64",
                                              wineRelativePath: "bin/wine", wineserverRelativePath: "bin/wineserver",
                                              components: components, experimental: experimental)
        try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent("provider.json"))
        return (root, manifest)
    }
    func testRepeatedPathLookupsObserveSameSizeEditsRemovalAndDamagedComponents() throws {
        let (root, provider) = try fixture()
        let paths = BridgePaths(root: root.deletingLastPathComponent(), providerRoot: root)
        let manifest = root.appendingPathComponent(EngineProviderManifest.filename)
        XCTAssertEqual(paths.providerManifest, provider)
        XCTAssertEqual(paths.providerManifest, provider)
        let previous = try Data(contentsOf: manifest)
        let changed = String(decoding: previous, as: UTF8.self)
            .replacingOccurrences(of: "test-provider", with: "next-provider")
        XCTAssertEqual(changed.utf8.count, previous.count)
        try Data(changed.utf8).write(to: manifest)
        XCTAssertEqual(paths.providerManifest?.id, "next-provider")
        XCTAssertTrue(paths.prefix.path.hasSuffix("/prefixes/next-provider"))
        try Data("invalid".utf8).write(to: manifest)
        XCTAssertNil(paths.providerManifest)
        try previous.write(to: manifest)
        XCTAssertEqual(paths.providerManifest, provider)
        try Data("corrupt".utf8).write(to: root.appendingPathComponent("bin/wine"))
        XCTAssertEqual(EngineProvider(root: root).inspect(host: host).state, .invalid)
        try FileManager.default.removeItem(at: manifest)
        XCTAssertNil(paths.providerManifest)
    }

    func testPassiveReadinessChecksContentsAndDetectsChangedOrUnlistedFiles() throws {
        let (root, _) = try fixture()
        let provider = EngineProvider(root: root)
        XCTAssertEqual(provider.inspect(host: host).state, .ready)
        XCTAssertTrue(provider.inspect(host: host).canLaunch)
        let extra = root.appendingPathComponent("unexpected.dll")
        try Data("extra".utf8).write(to: extra)
        XCTAssertEqual(provider.inspect(host: host).state, .invalid)
        try FileManager.default.removeItem(at: extra)
        try Data("changed".utf8).write(to: root.appendingPathComponent("bin/wine"))
        XCTAssertEqual(provider.inspect(host: host).state, .invalid)
    }
    func testExperimentalAndHostCompatibilityHaveSeparateGates() throws {
        let (root, _) = try fixture(experimental: true)
        XCTAssertEqual(EngineProvider(root: root).inspect(host: host).state, .ready)
        XCTAssertFalse(EngineProvider(root: root).inspect(host: host).canLaunch)
        XCTAssertTrue(EngineProvider(root: root).inspect(host: host).canLaunch(allowExperimentalProviders: true))
        let (rosettaRoot, _) = try fixture(architecture: "x86_64")
        XCTAssertEqual(EngineProvider(root: rosettaRoot).inspect(host: EngineHost(architecture: "arm64", osVersion: "28.0", rosettaInstalled: true)).state, .incompatible)
        XCTAssertEqual(EngineProvider(root: rosettaRoot).inspect(host: EngineHost(architecture: "arm64", osVersion: "26.0", rosettaInstalled: false)).state, .incompatible)
    }
    func testWow64RegistryRequiresMatchingInventoriedSystem32DLLs() throws {
        let (_, base) = try fixture()
        let amd64 = EngineRegistryEntry(key: #"HKLM\Software\Microsoft\Wow64\amd64"#,
                                        valueName: nil, value: "libarm64ecfex.dll", type: "REG_SZ")
        let x86 = EngineRegistryEntry(key: #"HKLM\Software\Microsoft\Wow64\x86"#,
                                      valueName: nil, value: "libwow64fex.dll", type: "REG_SZ")
        func manifest(_ entries: [EngineRegistryEntry], dlls: [String]) -> EngineProviderManifest {
            EngineProviderManifest(id: base.id, name: base.name, version: base.version, architecture: "arm64",
                minOS: "14.0", rosettaRequired: false, wineRelativePath: base.wineRelativePath,
                wineserverRelativePath: base.wineserverRelativePath, components: base.components + dlls.map {
                    EngineComponent(path: "fex/" + $0, sha256: String(repeating: "a", count: 64))
                }, prefixComponents: dlls.map {
                    EnginePrefixComponent(sourcePath: "fex/" + $0, targetPath: "drive_c/windows/system32/" + $0)
                }, registryEntries: entries)
        }
        let dlls = [amd64.value, x86.value]
        XCTAssertNoThrow(try manifest([amd64, x86], dlls: dlls).validated())
        XCTAssertThrowsError(try manifest([amd64, x86], dlls: [amd64.value]).validated())
        XCTAssertThrowsError(try manifest([amd64, x86, x86], dlls: dlls).validated())
    }
    func testManifestRejectsTraversalEnvironmentInjectionAndMissingExecutables() throws {
        let (_, original) = try fixture()
        for path in ["../wine", "/bin/wine", "bin//wine", "bin/./wine", "bin\\wine", "bin/wine\n"] {
            XCTAssertThrowsError(try EngineProviderManifest.validateRelativePath(path))
        }
        let injected = EngineProviderManifest(id: original.id, name: original.name, version: original.version,
                                              architecture: "arm64", minOS: "14.0", rosettaRequired: false,
                                              wineRelativePath: "bin/wine", wineserverRelativePath: "bin/wineserver",
                                              components: original.components, environment: ["DYLD_INSERT_LIBRARIES": "/outside"])
        XCTAssertThrowsError(try injected.validated())
        let missing = EngineProviderManifest(id: original.id, name: original.name, version: original.version,
                                             architecture: "arm64", minOS: "14.0", rosettaRequired: false,
                                             wineRelativePath: "bin/missing", wineserverRelativePath: "bin/wineserver", components: original.components)
        XCTAssertThrowsError(try missing.validated())
    }
    func testEscapingSymlinkCannotBecomeProviderComponent() throws {
        let (root, _) = try fixture()
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("outside"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        XCTAssertEqual(EngineProvider(root: root).inspect(host: host).state, .invalid)
    }
    func testRelocatedNativeEnvironmentAndPathsAreLiteralAndPortable() throws {
        let (root, base) = try fixture(experimental: true)
        let driverPath = "host/share/vulkan/icd.d/driver.json"
        let driver = root.appendingPathComponent(driverPath)
        try FileManager.default.createDirectory(at: driver.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: driver)
        let driverComponent = EngineComponent(path: driverPath, sha256: try Download.sha256(driver))
        let manifest = EngineProviderManifest(id: base.id, name: base.name, version: base.version,
                                              architecture: "arm64", minOS: "14.0", rosettaRequired: false,
                                              wineRelativePath: "bin/wine", wineserverRelativePath: "bin/wineserver",
                                              components: base.components + [driverComponent], experimental: true,
                                              environment: ["WINELOADERNOEXEC": "1", "WINE_GAMEBRIDGE_PORTABLE": "1",
                                                            "DXMT_GAMEBRIDGE_CROSS_PROCESS_TOPLEVEL": "1",
                                                            "WINE_VULKAN_MAX_TIMESTAMP_QUERIES": "4096"],
                                              relativeEnvironment: ["WINELOADER": ["bin/wine"], "WINESERVER": ["bin/wineserver"],
                                                                    "VK_DRIVER_FILES": [driverPath]],
                                              graphicsCapabilities: ["dxmt-d3d11-metal", "vulkan-metal"])
        try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent("provider.json"))
        let prefix = root.deletingLastPathComponent().appendingPathComponent("prefix ' $(literal)")
        let paths = BridgePaths(root: root, prefixOverride: prefix, providerRoot: root)
        let command = CommandPlan.wine(paths, arguments: ["literal $(do-not-execute)"])
        XCTAssertEqual(command.executable, root.appendingPathComponent("bin/wine"))
        XCTAssertEqual(command.environment["WINELOADER"], root.appendingPathComponent("bin/wine").path)
        XCTAssertEqual(command.environment["WINESERVER"], root.appendingPathComponent("bin/wineserver").path)
        XCTAssertEqual(command.environment["WINEPREFIX"], prefix.path)
        XCTAssertNil(command.environment["ROSETTA_ADVERTISE_AVX"])
        XCTAssertEqual(command.environment["DXMT_GAMEBRIDGE_CROSS_PROCESS_TOPLEVEL"], "1")
        XCTAssertEqual(command.environment["WINE_VULKAN_MAX_TIMESTAMP_QUERIES"], "4096")
        XCTAssertEqual(command.environment["VK_DRIVER_FILES"], driver.path)
        XCTAssertEqual(command.activity, .runtime)
        XCTAssertEqual(EngineProvider(root: root).inspect(host: host).state, .ready)
    }
    func testSignedUpdatesRejectWrongKeysAlterationAndExpiration() throws {
        let (_, manifest) = try fixture()
        let key = Curve25519.Signing.PrivateKey()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let formatter = ISO8601DateFormatter()
        let provider = try JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest))
        let payload: [String: Any] = ["schemaVersion": 1, "issuedAt": formatter.string(from: now.addingTimeInterval(-30)),
                                      "expiresAt": formatter.string(from: now.addingTimeInterval(300)), "provider": provider,
                                      "archiveURL": "https://example.com/runtime.tar.xz", "archiveSHA256": String(repeating: "a", count: 64)]
        let bytes = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
        let raw = key.publicKey.rawRepresentation
        let keyID = SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined()
        let envelope: [String: Any] = ["payload": bytes.base64EncodedString(), "signature": try key.signature(for: bytes).base64EncodedString(), "keyID": keyID]
        let data = try JSONSerialization.data(withJSONObject: envelope)
        XCTAssertEqual(try RuntimeUpdate.verify(data, trustedPublicKeys: [raw], now: now).manifest, manifest)
        XCTAssertThrowsError(try RuntimeUpdate.verify(data, trustedPublicKeys: [], now: now))
        XCTAssertThrowsError(try RuntimeUpdate.verify(data, trustedPublicKeys: [raw], now: now.addingTimeInterval(301)))
        var altered = envelope; altered["payload"] = Data("different".utf8).base64EncodedString()
        XCTAssertThrowsError(try RuntimeUpdate.verify(JSONSerialization.data(withJSONObject: altered), trustedPublicKeys: [raw], now: now))
    }
}

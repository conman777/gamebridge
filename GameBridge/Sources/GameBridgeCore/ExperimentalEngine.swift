import Foundation
import Darwin

/// Installation is explicit. The published alpha, user prefixes and installed
/// providers are read-only inputs. Only a complete new engine is promoted.
public enum ExperimentalEngine {
    public static let id = "native-wine-fex-dxmt"
    public static let compatID = "native-wine-fex-compat"
    public static let metalID = "native-wine-fex-mullion"
    public static let legacyID = "wine-rosetta-mullion"
    public static let choices = [metalID, compatID, legacyID, id]
    private static let archive = URL(string: "https://github.com/conman777/gamebridge/releases/download/v0.3.0-alpha.1/GameBridge-0.3.0-alpha.1-arm64.zip")!
    private static let digest = "9f32e5021e1cfe1e2b468fbd1b2c0d5ef6e7793bc9e8899b9644d0f73544ddf3"
    private static let original = "68a705a29f7b869b6023222bb988bdfb4cb69cb2bf09b2844c070b7892ae4bdc"
    static let metalDriver = "dxmt/aarch64-unix/winemetal.so"
    static let originalMetal = "dxmt/aarch64-unix/airconv.so"
    static let viewportDriver = "mullion/viewport.so"
    static let replacements = ["wine/bin/wineserver", metalDriver, viewportDriver] +
        ["ntdll.so", "win32u.so", "winemac.so", "winevulkan.so"].map { "wine/lib/wine/aarch64-unix/" + $0 }

    /// Only the limited macOS 15 virtual GPU reproduced the stale table.
    /// Keep the original fast path on Apple family 7 and newer hardware.
    static func rebindsMetalTables(on host: EngineHost) -> Bool {
        host.architecture == "arm64" && host.appleFamily7 == false &&
            EngineProviderManifest.osParts(host.osVersion)?.first == 15
    }

    /// Only the ARM64 encoder passed presentation and file integrity together.
    static func usesViewportDriver(_ providerID: String, on host: EngineHost) -> Bool {
        providerID == metalID && host.architecture == "arm64" && host.appleFamily7 == false
    }

    public static func recommended(on host: EngineHost) -> String {
        if host.appleFamily7 == false { return compatID }
        return (EngineProviderManifest.osParts(host.osVersion) ?? []).lexicographicallyPrecedes([15, 0, 0]) ? compatID : metalID
    }

    public static func name(_ providerID: String) -> String {
        switch providerID {
        case compatID: return "FEX + DXMT"
        case metalID: return "FEX + Mullion"
        case legacyID: return "Rosetta + Mullion"
        case id: return "Original alpha"
        default: return providerID
        }
    }

    public static func details(_ providerID: String) -> String {
        switch providerID {
        case compatID: return "64-bit · DirectX 10–11 · macOS 14+ · 516 MB"
        case metalID: return "64-bit · DirectX 10–12 · macOS 15+ · 558 MB"
        case legacyID: return "32-bit DirectX 8–11 and 64-bit DirectX 9–12 · macOS 15–27 · 255 MB"
        case id: return "Original DXMT and Vulkan engine · macOS 27.2+ · 516 MB"
        default: return ""
        }
    }

    public static func graphicsWarning(_ providerID: String, on host: EngineHost = .current) -> String? {
        guard [metalID, legacyID].contains(providerID), host.appleFamily7 == false else { return nil }
        if providerID == legacyID {
            return "This GPU lacks the Metal support needed for windowed DirectX 11 with Rosetta. Try FEX + DXMT for 64-bit games."
        }
        return "Games that require mesh shaders need a compatible GPU. For 64-bit DirectX 10 or 11, try FEX + DXMT."
    }

    public static func installationIssue(_ providerID: String, on host: EngineHost = .current) -> String? {
        guard choices.contains(providerID), let version = EngineProviderManifest.osParts(host.osVersion) else {
            return "Unknown engine or macOS version."
        }
        guard host.architecture == "arm64" else { return "GameBridge requires Apple silicon." }
        if providerID == id && version.lexicographicallyPrecedes([27, 2, 0]) {
            return "The original alpha targets macOS 27.2. Choose " + name(recommended(on: host)) + " in Settings."
        }
        if (providerID == legacyID || providerID == metalID) && version[0] < 15 {
            return "This engine requires macOS 15 or newer. Choose FEX + DXMT in Settings."
        }
        if providerID == legacyID {
            if version[0] >= 28 { return "GameBridge's Rosetta engine requires macOS 15 through 27." }
            if !host.rosettaInstalled { return "Rosetta is missing. Install it using Apple's macOS prompt for Intel apps." }
        }
        return nil
    }

    /// The GUI and its bundled diagnostic share the same sealed resources.
    static var contents: URL? {
        guard let binary = Bundle.main.executableURL else { return nil }
        let folder = binary.deletingLastPathComponent().deletingLastPathComponent()
        guard folder.lastPathComponent == "Contents" else { return nil }
        return folder
    }
    static var hostFiles: URL? { contents?.appendingPathComponent("Resources/WineHost") }

    public static func install(in root: URL, providerID: String = id,
                               progress: @escaping @Sendable (RuntimeInstallProgress) -> Void) async throws -> String {
        try RuntimePolicy(safeMode: false).requireExecutionPermission()
        if let reason = installationIssue(providerID) { throw BridgeError(reason) }
        let fm = FileManager.default
        let parent = root.appendingPathComponent("runtimes")
        let destination = parent.appendingPathComponent(providerID)
        let canonicalRoot = try EngineProvider.canonicalPath(root)
        var existing = stat()
        guard try EngineProvider.canonicalPlannedPath(parent) == canonicalRoot + "/runtimes",
              lstat(destination.path, &existing) != 0, errno == ENOENT else {
            throw BridgeError("The engine folder already exists or is redirected. Check the provider in Settings.")
        }
        let stage = parent.appendingPathComponent(".install-\(UUID().uuidString)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let provider = stage.appendingPathComponent("provider")
        let legacy = providerID == legacyID
        if legacy {
            let support = try RosettaSupport(contents: contents)
            let wine = stage.appendingPathComponent("staging")
            let installer = RuntimeInstaller(destination: wine, downloads: stage.appendingPathComponent("downloads"),
                                             logs: stage.appendingPathComponent("logs"))
            _ = try await installer.install(.rosetta, progress: progress)
            try fm.createDirectory(at: provider, withIntermediateDirectories: false)
            try fm.moveItem(at: wine.appendingPathComponent(RuntimeSpec.bundleName + "/Contents/Resources/wine"),
                            to: provider.appendingPathComponent("wine"))
            try await support.install(at: stage, provider: provider, progress: progress)
            try await DirectMetal.install(at: stage, provider: provider, rosetta: true, progress: progress)
        } else {
            let host = providerID == id ? nil : try verifiedHost(at: hostFiles)
            let original = try await alpha(in: stage, root: root, progress: progress)
            if var host {
                progress(.init(phase: "Preparing a compatible Wine host…"))
                if providerID != compatID || !rebindsMetalTables(on: .current) { host[metalDriver] = nil }
                try assembleNative(base: original, target: provider, host: host, dxmt: providerID == compatID)
            } else {
                try fm.copyItem(at: original, to: provider)
            }
            if providerID == metalID {
                try await DirectMetal.install(at: stage, provider: provider, rosetta: false, progress: progress)
                if usesViewportDriver(providerID, on: .current), let alternate = host?[viewportDriver] {
                    try DirectMetal.installViewport(alternate, at: provider)
                }
            }
        }
        progress(.init(phase: "Verifying engine files…"))
        if providerID != id {
            let manifest = try makeManifest(for: providerID, at: provider)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try encoder.encode(manifest).write(to: provider.appendingPathComponent("provider.json"), options: .atomic)
        }
        let inspection = EngineProvider(root: provider).inspect()
        try Task.checkCancellation()
        guard inspection.manifest?.id == providerID, let version = inspection.displayVersion else {
            throw BridgeError(inspection.issues.first ?? "Unexpected engine in the staged archive.")
        }
        guard try EngineProvider.canonicalPath(parent) == canonicalRoot + "/runtimes",
              renamex_np(provider.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw BridgeError("The installed engine changed during setup. Existing files were left untouched.")
        }
        return version
    }

    static func verifiedHost(at directory: URL?) throws -> [String: URL] {
        struct Item: Decodable { let sha256: String; let executable: Bool }
        guard let directory,
              let bytes = try? EngineProviderManifest.boundedData(at: directory.appendingPathComponent("host.json"), maxBytes: 16384),
              let items = try? JSONDecoder().decode([String: Item].self, from: bytes),
              Set(items.keys) == Set(replacements) else {
            throw BridgeError("The compatible Wine host is missing. Use the packaged experimental application.")
        }
        var verified = [String: URL]()
        for (path, item) in items {
            let file = directory.appendingPathComponent((path as NSString).lastPathComponent)
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isExecutableKey])
            guard item.executable, values.isRegularFile == true, values.isSymbolicLink != true, values.isExecutable == true,
                  try Download.sha256(file, maxBytes: 64 * 1024 * 1024) == item.sha256 else {
                throw BridgeError("The Wine host failed verification. Download a fresh copy of GameBridge Experimental.")
            }
            verified[path] = file
        }
        return verified
    }

    private static func alpha(in stage: URL, root: URL,
                              progress: @escaping @Sendable (RuntimeInstallProgress) -> Void) async throws -> URL {
        let relative = "GameBridge.app/Contents/Resources/Providers/" + id
        for candidate in [root.appendingPathComponent("runtimes/" + id),
                          URL(fileURLWithPath: "/Applications").appendingPathComponent(relative)] {
            try Task.checkCancellation()
            if (try? Download.sha256(candidate.appendingPathComponent("provider.json"), maxBytes: 32_000_000)) == original,
               let metadata = try? EngineProviderManifest.load(at: candidate.appendingPathComponent("provider.json")),
               (try? EngineProvider(root: candidate).verifyFiles(metadata)) != nil {
                progress(.init(phase: "Reusing verified alpha engine files…"))
                return candidate
            }
        }
        let zip = stage.appendingPathComponent("alpha.zip")
        try await Download.fetch(archive, to: zip, expectedHash: digest,
                                 allowedHostSuffixes: ["github.com", "githubusercontent.com"], progress: progress)
        try Task.checkCancellation()
        progress(.init(phase: "Extracting the verified alpha engine…"))
        let extracted = stage.appendingPathComponent("extracted")
        _ = try ProcessRunner.capture("/usr/bin/ditto", ["-x", "-k", zip.path, extracted.path], timeout: 300)
        return extracted.appendingPathComponent(relative)
    }

    private static func assembleNative(base: URL, target: URL, host: [String: URL], dxmt: Bool) throws {
        let fm = FileManager.default
        let url = base.appendingPathComponent("provider.json")
        guard try Download.sha256(url, maxBytes: 32_000_000) == original else {
            throw BridgeError("Unexpected alpha engine manifest.")
        }
        let source = EngineProvider(root: base)
        let manifest = try EngineProviderManifest.load(at: url).validated()
        for file in manifest.components {
            try Task.checkCancellation()
            let path = file.path
            if path.hasPrefix("vkd3d/") || (!dxmt && path.hasPrefix("dxmt/")) ||
                path == "host/lib/libvulkan_kosmickrisp.dylib" || path == "host/share/vulkan/icd.d/libkosmickrisp_icd.json" ||
                path == "fex/libwow64fex.dll" { continue }
            let destination = target.appendingPathComponent(path)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if path == metalDriver, host[path] != nil {
                // The alternate host reuses the exact compiler and cache from
                // the verified library. Only the encoder bindings change.
                let compiler = target.appendingPathComponent(originalMetal)
                try fm.copyItem(at: source.containedFile(path), to: compiler)
                guard try Download.sha256(compiler) == file.sha256 else {
                    throw BridgeError("The DXMT shader compiler failed verification.")
                }
            }
            let input = try host[path] ?? source.containedFile(path)
            try fm.copyItem(at: input, to: destination)
            guard try Download.sha256(destination) == (host[path] == nil ? file.sha256 : Download.sha256(input)) else {
                throw BridgeError("An engine file changed while copying. No installation was made.")
            }
        }
    }

    static func makeManifest(for providerID: String, at directory: URL) throws -> EngineProviderManifest {
        let engine = EngineProvider(root: directory)
        let legacy = providerID == legacyID
        let dxmt = providerID == compatID
        let components = try engine.inventoriedFiles().map { path -> EngineComponent in
            try Task.checkCancellation()
            let source = try engine.containedFile(path)
            return EngineComponent(path: path, sha256: try Download.sha256(source),
                                   executable: FileManager.default.isExecutableFile(atPath: source.path))
        }
        let licenses = components.map(\.path).filter {
            $0.hasPrefix("notices/") || ["copying", "license", "license.txt"].contains(($0 as NSString).lastPathComponent.lowercased())
        }
        var relatives = ["WINEDLLPATH": dxmt ? ["dxmt", "wine/lib/wine"] : ["wine/lib/wine"],
                         "WINESERVER": ["wine/bin/wineserver"], "WINELOADER": ["wine/bin/wine"]]
        var environment = [String: String]()
        var prefix = [EnginePrefixComponent]()
        var registry = [EngineRegistryEntry]()
        if !legacy {
            relatives["DYLD_FALLBACK_LIBRARY_PATH"] = ["host/lib"]
            environment = ["WINELOADERNOEXEC": "1", "WINE_GAMEBRIDGE_PORTABLE": "1", "WINE_MAC_RETINA_MODE": "0"]
            prefix.append(.init(sourcePath: "fex/libarm64ecfex.dll", targetPath: "drive_c/windows/system32/libarm64ecfex.dll"))
            registry.append(.init(key: "HKLM\\Software\\Microsoft\\Wow64\\amd64", value: "libarm64ecfex.dll"))
        }
        if dxmt {
            environment["WINEDLLOVERRIDES"] = "d3d11=b,n;d3d10core=b;dxgi=b,n"
            environment["DXMT_GAMEBRIDGE_CROSS_PROCESS_TOPLEVEL"] = "1"
            prefix += DirectMetal.common.map { .init(sourcePath: "dxmt/aarch64-windows/" + $0,
                                                       targetPath: "drive_c/windows/system32/" + $0) }
        } else {
            prefix += DirectMetal.libraries(rosetta: legacy)
        }
        let version: String
        switch providerID {
        case legacyID: version = "11.18-mullion.0.5"
        case compatID:
            version = components.contains { $0.path == originalMetal } ? "0.3.19-compat.dxmt.rebind" : "0.3.19-compat.dxmt"
        case metalID:
            version = components.contains { $0.path == DirectMetal.compiler } ? "0.3.19-mullion.0.5.viewport" : "0.3.19-mullion.0.5"
        default: throw BridgeError("Unsupported managed engine.")
        }
        return try EngineProviderManifest(id: providerID, name: name(providerID), version: version,
            architecture: legacy ? "x86_64" : "arm64", minOS: dxmt ? "14.0" : "15.0",
            rosettaRequired: legacy, wineRelativePath: "wine/bin/wine", wineserverRelativePath: "wine/bin/wineserver",
            components: components, sourceURL: "https://github.com/conman777/gamebridge/tree/development/windows-compatibility",
            licenseRelativePaths: licenses, experimental: true, environment: environment, relativeEnvironment: relatives,
            graphicsCapabilities: dxmt ? ["dxmt-d3d10-metal", "dxmt-d3d11-metal", GameRenderer.ddraw.capability]
                                       : DirectMetal.capabilities(rosetta: legacy),
            prefixComponents: prefix, registryEntries: registry).validated()
    }
}

import Foundation
import Darwin
import Metal

/// A relocatable inventory. Readiness means that these files match their declared
/// identities; it does not establish that a game is compatible or performant.
public struct EngineComponent: Codable, Equatable, Sendable {
    public let path: String
    public let sha256: String
    public let executable: Bool
    public init(path: String, sha256: String, executable: Bool = false) {
        self.path = path; self.sha256 = sha256.lowercased(); self.executable = executable
    }
    private enum CodingKeys: String, CodingKey { case path, sha256, executable }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(path: try values.decode(String.self, forKey: .path),
                  sha256: try values.decode(String.self, forKey: .sha256),
                  executable: try values.decodeIfPresent(Bool.self, forKey: .executable) ?? false)
    }
}

public struct EnginePrefixComponent: Codable, Equatable, Sendable {
    public let sourcePath: String
    public let targetPath: String
    public init(sourcePath: String, targetPath: String) { self.sourcePath = sourcePath; self.targetPath = targetPath }
}

public struct EngineRegistryEntry: Codable, Equatable, Sendable {
    public let key: String
    public let valueName: String?
    public let value: String
    public let type: String
    public init(key: String, valueName: String? = nil, value: String, type: String = "REG_SZ") {
        self.key = key; self.valueName = valueName; self.value = value; self.type = type
    }
}

public struct EngineProviderManifest: Codable, Equatable, Sendable, Identifiable {
    public static let filename = "provider.json"
    public static func load(at file: URL) throws -> EngineProviderManifest {
        try JSONDecoder().decode(Self.self, from: boundedData(at: file, maxBytes: 32_000_000))
    }
    static func boundedData(at file: URL, maxBytes: Int) throws -> Data {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw BridgeError("The engine manifest could not be opened as a regular file.") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, (attributes.st_mode & S_IFMT) == S_IFREG,
              attributes.st_size >= 0, attributes.st_size <= Int64(maxBytes) else {
            throw BridgeError("The engine manifest is not a bounded regular file.")
        }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(65_536, maxBytes + 1 - data.count)), !chunk.isEmpty {
            try Task.checkCancellation()
            data.append(chunk)
            guard data.count <= maxBytes else { throw BridgeError("The metadata file exceeds its size limit.") }
        }
        return data
    }
    public let schemaVersion: Int
    public let id: String
    public let name: String
    public let version: String
    public let architecture: String
    public let minOS: String
    public let rosettaRequired: Bool
    public let wineRelativePath: String
    public let wineserverRelativePath: String
    public let components: [EngineComponent]
    public let sourceURL: String?
    public let licenseRelativePaths: [String]
    public let experimental: Bool
    public let environment: [String: String]
    public let relativeEnvironment: [String: [String]]
    public let graphicsCapabilities: [String]
    public let prefixComponents: [EnginePrefixComponent]
    public let registryEntries: [EngineRegistryEntry]

    public init(schemaVersion: Int = 1, id: String, name: String, version: String,
                architecture: String, minOS: String, rosettaRequired: Bool,
                wineRelativePath: String, wineserverRelativePath: String,
                components: [EngineComponent], sourceURL: String? = nil,
                licenseRelativePaths: [String] = [], experimental: Bool = false,
                environment: [String: String] = [:], relativeEnvironment: [String: [String]] = [:],
                graphicsCapabilities: [String] = [], prefixComponents: [EnginePrefixComponent] = [],
                registryEntries: [EngineRegistryEntry] = []) {
        self.schemaVersion = schemaVersion; self.id = id; self.name = name; self.version = version
        self.architecture = architecture; self.minOS = minOS; self.rosettaRequired = rosettaRequired
        self.wineRelativePath = wineRelativePath; self.wineserverRelativePath = wineserverRelativePath
        self.components = components; self.sourceURL = sourceURL
        self.licenseRelativePaths = licenseRelativePaths; self.experimental = experimental
        self.environment = environment; self.relativeEnvironment = relativeEnvironment
        self.graphicsCapabilities = graphicsCapabilities; self.prefixComponents = prefixComponents
        self.registryEntries = registryEntries
    }
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, version, architecture, minOS, rosettaRequired
        case wineRelativePath, wineserverRelativePath, components, sourceURL, licenseRelativePaths, experimental
        case environment, relativeEnvironment, graphicsCapabilities, prefixComponents, registryEntries
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(schemaVersion: try values.decode(Int.self, forKey: .schemaVersion),
                  id: try values.decode(String.self, forKey: .id), name: try values.decode(String.self, forKey: .name),
                  version: try values.decode(String.self, forKey: .version),
                  architecture: try values.decode(String.self, forKey: .architecture),
                  minOS: try values.decode(String.self, forKey: .minOS),
                  rosettaRequired: try values.decode(Bool.self, forKey: .rosettaRequired),
                  wineRelativePath: try values.decode(String.self, forKey: .wineRelativePath),
                  wineserverRelativePath: try values.decode(String.self, forKey: .wineserverRelativePath),
                  components: try values.decode([EngineComponent].self, forKey: .components),
                  sourceURL: try values.decodeIfPresent(String.self, forKey: .sourceURL),
                  licenseRelativePaths: try values.decodeIfPresent([String].self, forKey: .licenseRelativePaths) ?? [],
                  experimental: try values.decodeIfPresent(Bool.self, forKey: .experimental) ?? false,
                  environment: try values.decodeIfPresent([String: String].self, forKey: .environment) ?? [:],
                  relativeEnvironment: try values.decodeIfPresent([String: [String]].self, forKey: .relativeEnvironment) ?? [:],
                  graphicsCapabilities: try values.decodeIfPresent([String].self, forKey: .graphicsCapabilities) ?? [],
                  prefixComponents: try values.decodeIfPresent([EnginePrefixComponent].self, forKey: .prefixComponents) ?? [],
                  registryEntries: try values.decodeIfPresent([EngineRegistryEntry].self, forKey: .registryEntries) ?? [])
    }

    public func validated() throws -> Self {
        guard schemaVersion == 1 else { throw BridgeError("Unsupported engine manifest version \(schemaVersion).") }
        guard Self.validIdentifier(id), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BridgeError("The engine manifest has an invalid identity.")
        }
        guard ["arm64", "x86_64", "universal"].contains(architecture), Self.osParts(minOS) != nil else {
            throw BridgeError("The engine manifest has an unsupported architecture or minimum macOS version.")
        }
        if let sourceURL {
            guard let url = URL(string: sourceURL), url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else {
                throw BridgeError("The engine source URL must use HTTPS.")
            }
        }
        guard !components.isEmpty, components.count <= 100_000 else { throw BridgeError("The engine manifest has an invalid file inventory.") }
        var paths = Set<String>()
        for component in components {
            try Self.validateRelativePath(component.path)
            guard component.path != Self.filename, Self.validSHA256(component.sha256),
                  paths.insert(component.path).inserted else {
                throw BridgeError("The engine manifest contains a duplicate, reserved, or invalid file identity.")
            }
        }
        for executable in [wineRelativePath, wineserverRelativePath] {
            try Self.validateRelativePath(executable)
            guard components.contains(where: { $0.path == executable && $0.executable }) else {
                throw BridgeError("The engine inventory must identify its Wine and wineserver executables.")
            }
        }
        for license in licenseRelativePaths {
            try Self.validateRelativePath(license)
            guard paths.contains(license) else { throw BridgeError("The engine license is missing from its file inventory.") }
        }
        let constants = Set(["WINELOADERNOEXEC", "WINE_GAMEBRIDGE_PORTABLE", "WINEDLLOVERRIDES", "FEX_TSOENABLED", "FEX_ENABLEAVX", "FEX_MAXINST", "DXMT_LOG_LEVEL", "DXMT_GAMEBRIDGE_CROSS_PROCESS_TOPLEVEL", "WINE_VULKAN_MAX_TIMESTAMP_QUERIES", "WINE_MAC_RETINA_MODE", "MESA_VK_WSI_METAL_OPAQUE", "VKD3D_FEATURE_LEVEL", "VKD3D_CONFIG", "VKD3D_DISABLE_EXTENSIONS"])
        let relatives = Set(["WINELOADER", "WINESERVER", "WINEDLLPATH", "DYLD_FALLBACK_LIBRARY_PATH", "FEX_ROOTFS", "FEX_LD_LIBRARY_PATH", "FEX_APP_CONFIG", "FEX_INSTALL_PREFIX", "VK_DRIVER_FILES"])
        for (key, value) in environment {
            guard constants.contains(key), value.utf8.count <= 4096,
                  !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw BridgeError("The provider environment contains an unsupported or unsafe setting: \(key).")
            }
        }
        if let bridge = environment["DXMT_GAMEBRIDGE_CROSS_PROCESS_TOPLEVEL"],
           !experimental || architecture != "arm64" || rosettaRequired || !["0", "1"].contains(bridge) {
            throw BridgeError("The DXMT window bridge setting requires an experimental native ARM64 provider and a value of 0 or 1.")
        }
        if let timestampQueries = environment["WINE_VULKAN_MAX_TIMESTAMP_QUERIES"] {
            guard let capacity = Int(timestampQueries), (0...4096).contains(capacity) else {
                throw BridgeError("The Vulkan timestamp pool capacity must be between 0 and 4096.")
            }
        }
        for (key, entries) in relativeEnvironment {
            guard relatives.contains(key), !entries.isEmpty, entries.count <= 32,
                  !["WINELOADER", "WINESERVER", "FEX_ROOTFS", "FEX_APP_CONFIG", "FEX_INSTALL_PREFIX"].contains(key) || entries.count == 1 else {
                throw BridgeError("The provider environment contains an invalid path setting: \(key).")
            }
            for entry in entries { try Self.validateRelativePath(entry) }
            if key == "VK_DRIVER_FILES", entries.contains(where: { !$0.hasSuffix(".json") || !paths.contains($0) }) {
                throw BridgeError("Vulkan driver manifests must be inventoried JSON files.")
            }
        }
        guard graphicsCapabilities.allSatisfy(Self.validIdentifier), Set(graphicsCapabilities).count == graphicsCapabilities.count else {
            throw BridgeError("The provider has invalid graphics capability identifiers.")
        }
        var prefixTargets = Set<String>()
        for component in prefixComponents {
            try Self.validateRelativePath(component.sourcePath); try Self.validateRelativePath(component.targetPath)
            let name = String(component.targetPath.split(separator: "/").last ?? "")
            let graphics32 = component.targetPath == "drive_c/windows/syswow64/" + name &&
                ((["d3d8.dll", "d3d9.dll"].contains(name) && component.sourcePath == "vkd3d/i386-windows/" + name) ||
                 (["d3d11.dll", "d3d10core.dll", "dxgi.dll", "winemetal.dll"].contains(name)
                    && (component.sourcePath == "dxmt/i386-windows/" + name ||
                        (id == ExperimentalEngine.legacyID && component.sourcePath == "wine/lib/wine/i386-windows/" + name))))
            guard paths.contains(component.sourcePath), graphics32 || component.targetPath.hasPrefix("drive_c/windows/system32/"),
                  component.targetPath.split(separator: "/").count == 4,
                  component.targetPath.lowercased().hasSuffix(".dll"), prefixTargets.insert(component.targetPath.lowercased()).inserted else {
                throw BridgeError("Provider prefix components must identify unique inventoried Windows DLLs.")
            }
        }
        let translators = [
            "HKLM\\Software\\Microsoft\\Wow64\\amd64": "libarm64ecfex.dll",
            "HKLM\\Software\\Microsoft\\Wow64\\x86": "libwow64fex.dll"
        ]
        var registryKeys = Set<String>()
        for entry in registryEntries {
            guard translators[entry.key] == entry.value, registryKeys.insert(entry.key).inserted,
                  entry.valueName == nil || entry.valueName == "", entry.type == "REG_SZ",
                  prefixTargets.contains("drive_c/windows/system32/\(entry.value)") else {
                throw BridgeError("The provider registry entry is outside the supported translator configuration.")
            }
        }
        if usesMullion || graphicsCapabilities.contains(where: { $0.hasPrefix("mullion-") }) {
            try validateDirectMetal(paths: paths)
        }
        for (suffix, cpu) in [("", rosettaRequired ? "x86_64" : "aarch64"), ("-x86", "i386")]
            where graphicsCapabilities.contains(GameRenderer.ddraw.capability + suffix) {
            let folder = "wine/lib/wine/\(cpu)-windows/"
            guard (cpu != "i386" || rosettaRequired),
                  ["ddraw.dll", "wined3d.dll", "gdi32.dll"].allSatisfy({ paths.contains(folder + $0) }) else {
                throw BridgeError("The engine lacks the required DirectDraw 2D libraries for \(cpu).")
            }
        }
        if id == "native-wine-fex-dxmt" {
            for (capability, names) in Self.graphics32Requirements where graphicsCapabilities.contains(capability) {
                guard registryEntries.contains(where: { $0.value == "libwow64fex.dll" }),
                      names.allSatisfy({ prefixTargets.contains("drive_c/windows/syswow64/" + $0) }) else {
                    throw BridgeError("The provider is missing 32-bit components for " + capability + ".")
                }
            }
        }
        return self
    }
    private static let dxmt32 = ["d3d11.dll", "dxgi.dll", "d3d10core.dll", "winemetal.dll"]
    private static let graphics32Requirements = [
        "dxmt-d3d10-metal-x86": dxmt32, "dxmt-d3d11-metal-x86": dxmt32,
        "dxvk-d3d8-metal-x86": ["d3d8.dll", "d3d9.dll"], "dxvk-d3d9-metal-x86": ["d3d9.dll"]
    ]
    public static func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 100 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
        } && value != "." && value != ".."
    }
    public static func validSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    public static func validateRelativePath(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, path.utf8.count <= 4096,
              !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              !path.contains("\\"), !path.contains(":"),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw BridgeError("An engine file path is unsafe: \(path).")
        }
    }
    static func osParts(_ value: String) -> [Int]? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              parts.allSatisfy({ Int($0) != nil }) else { return nil }
        return parts.map { Int($0)! } + Array(repeating: 0, count: 3 - parts.count)
    }
}

public struct EngineHost: Sendable {
    public let architecture: String
    public let osVersion: String
    public let rosettaInstalled: Bool
    /// A VM can expose a much older GPU family than its physical Mac.
    public let appleFamily7: Bool?
    public init(architecture: String, osVersion: String, rosettaInstalled: Bool, appleFamily7: Bool? = nil) {
        self.appleFamily7 = appleFamily7
        self.architecture = architecture; self.osVersion = osVersion; self.rosettaInstalled = rosettaInstalled
    }
    public static var current: Self {
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return Self(architecture: architecture, osVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                    rosettaInstalled: FileManager.default.fileExists(atPath: "/Library/Apple/usr/libexec/oah/libRosettaRuntime"),
                    appleFamily7: MTLCreateSystemDefaultDevice()?.supportsFamily(.apple7))
    }
}

public enum EngineReadiness: String, Codable, Sendable { case missing, unmanaged, invalid, incompatible, ready }

public struct EngineInspection: Sendable {
    public let root: URL
    public let manifest: EngineProviderManifest?
    public let state: EngineReadiness
    public let issues: [String]
    public var displayVersion: String? { state == .ready ? manifest.map { "\($0.name) \($0.version)" } : nil }
    public var canLaunch: Bool { canLaunch(allowExperimentalProviders: false) }
    public func canLaunch(allowExperimentalProviders: Bool) -> Bool {
        guard state == .ready, let manifest else { return false }
        return !manifest.experimental || allowExperimentalProviders
    }
    public var wine: URL? { manifest.map { root.appendingPathComponent($0.wineRelativePath) } }
    public var wineserver: URL? { manifest.map { root.appendingPathComponent($0.wineserverRelativePath) } }
}

public struct EngineProvider: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root.standardizedFileURL }
    public func inspect(host: EngineHost = .current) -> EngineInspection {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else {
            return EngineInspection(root: root, manifest: nil, state: .missing, issues: ["Install or select an engine provider."])
        }
        let manifestURL = root.appendingPathComponent(EngineProviderManifest.filename)
        guard fm.fileExists(atPath: manifestURL.path) else {
            return EngineInspection(root: root, manifest: nil, state: .unmanaged,
                                    issues: ["This runtime has no provider manifest. Import a verified provider package to establish its identity."])
        }
        var manifest: EngineProviderManifest?
        do {
            let decoded = try EngineProviderManifest.load(at: manifestURL)
            manifest = decoded
            try verifyFiles(decoded)
            var issues = decoded.compatibilityIssues(on: host)
            let state: EngineReadiness = issues.isEmpty ? .ready : .incompatible
            if decoded.experimental { issues.append("Experimental provider. Enable experimental provider launches in Settings → Advanced or pass --allow-experimental.") }
            if decoded.graphicsCapabilities.isEmpty { issues.append("This provider does not declare a provisioned Metal graphics translator. File readiness does not establish DirectX game support.") }
            issues.append("File integrity was checked without starting Wine, Steam, or a game. Game compatibility remains untested.")
            return EngineInspection(root: root, manifest: decoded, state: state, issues: issues)
        } catch {
            return EngineInspection(root: root, manifest: manifest, state: .invalid, issues: [error.localizedDescription])
        }
    }

    public func verifyFiles(_ manifest: EngineProviderManifest) throws {
        _ = try manifest.validated()
        let actual = Set(try inventoriedFiles())
        let expected = Set(manifest.components.map(\.path))
        guard actual == expected else {
            let missing = expected.subtracting(actual).sorted().prefix(4).joined(separator: ", ")
            let extra = actual.subtracting(expected).sorted().prefix(4).joined(separator: ", ")
            throw BridgeError("Engine inventory mismatch. Missing: \(missing.isEmpty ? "none" : missing). Unexpected: \(extra.isEmpty ? "none" : extra).")
        }
        for component in manifest.components {
            try Task.checkCancellation()
            let file = try containedFile(component.path)
            guard try Download.sha256(file) == component.sha256 else { throw BridgeError("Engine checksum mismatch: \(component.path). Repair or restore this provider.") }
            let executable = FileManager.default.isExecutableFile(atPath: file.path)
            guard executable == component.executable else { throw BridgeError("Engine file permissions changed: \(component.path).") }
        }
        let resolvedRoot = try Self.canonicalPath(root)
        for entries in manifest.relativeEnvironment.values {
            for relative in entries {
                let file = try Self.canonicalPath(root.appendingPathComponent(relative))
                guard file.hasPrefix(resolvedRoot + "/") else {
                    throw BridgeError("The provider environment refers to a missing or escaping path: \(relative).")
                }
            }
        }
    }

    public func inventoriedFiles() throws -> [String] {
        let fm = FileManager.default
        var failure: Error?
        let canonicalRoot = try Self.canonicalPath(root)
        guard let enumerator = fm.enumerator(at: URL(fileURLWithPath: canonicalRoot, isDirectory: true),
                                             includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
                                             options: [], errorHandler: { _, error in failure = error; return false }) else {
            throw BridgeError("The engine directory could not be inspected.")
        }
        var paths: [String] = []
        for case let file as URL in enumerator {
            try Task.checkCancellation()
            // macOS enumerators may return /private/var for a /var URL. Resolve
            // the parent rather than the leaf so inventoried file links keep
            // their own name while filesystem aliases share one root identity.
            let parent = try Self.canonicalPath(file.deletingLastPathComponent())
            let canonicalEntry = parent + "/" + file.lastPathComponent
            guard canonicalEntry.hasPrefix(canonicalRoot + "/") else {
                throw BridgeError("An enumerated engine file escapes its provider directory.")
            }
            let relative = String(canonicalEntry.dropFirst(canonicalRoot.count + 1))
            if relative == EngineProviderManifest.filename { continue }
            try EngineProviderManifest.validateRelativePath(relative)
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                // Directory links conceal files from a non-following enumerator.
                let target = file.resolvingSymlinksInPath()
                let targetValues = try target.resourceValues(forKeys: [.isRegularFileKey])
                guard targetValues.isRegularFile == true else { throw BridgeError("Engine directory or broken symlink is unsupported: \(relative).") }
                _ = try containedFile(relative)
                paths.append(relative)
            } else if values.isRegularFile == true {
                _ = try containedFile(relative)
                paths.append(relative)
            } else if values.isDirectory != true {
                throw BridgeError("The engine contains an unsupported special file: \(relative).")
            }
        }
        if let failure { throw failure }
        return paths.sorted()
    }

    public func containedFile(_ relativePath: String) throws -> URL {
        try EngineProviderManifest.validateRelativePath(relativePath)
        let resolvedRoot = try Self.canonicalPath(root)
        let file = URL(fileURLWithPath: try Self.canonicalPath(root.appendingPathComponent(relativePath)))
        guard file.path.hasPrefix(resolvedRoot + "/"),
              try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw BridgeError("Engine file is missing or escapes the provider: \(relativePath).")
        }
        return file
    }

    static func canonicalPath(_ file: URL) throws -> String {
        guard let pointer = realpath(file.path, nil) else {
            throw BridgeError("An engine path could not be resolved: \(file.path).")
        }
        defer { free(pointer) }
        return String(cString: pointer)
    }
    static func canonicalPlannedPath(_ file: URL) throws -> String {
        var ancestor = file.standardizedFileURL
        var suffix: [String] = []
        while true {
            var attributes = stat()
            if lstat(ancestor.path, &attributes) == 0 {
                let parent = try canonicalPath(ancestor)
                return suffix.isEmpty ? parent : parent + "/" + suffix.reversed().joined(separator: "/")
            }
            guard errno == ENOENT, ancestor.path != "/" else {
                throw BridgeError("The planned engine path cannot be resolved safely: \(file.path).")
            }
            suffix.append(ancestor.lastPathComponent)
            ancestor.deleteLastPathComponent()
        }
    }

}

extension EngineProviderManifest {
    /// The alpha's metadata said 14.0. Its Darwin ntdll targets 27.2 and imports
    /// pipe2, missing even on 26.7.2. Match that binary, never a provider name alone.
    var hasOriginalAlphaHost: Bool {
        components.contains { $0.path == "wine/lib/wine/aarch64-unix/ntdll.so" &&
            $0.sha256 == "6bd8be11add358b9521701693762ef8f9ef5620970237c8e8b1d45e02f0572c2" }
    }

    public var effectiveMinimumOS: String {
        if hasOriginalAlphaHost && (Self.osParts(minOS) ?? []).lexicographicallyPrecedes([27, 2, 0]) { return "27.2" }
        return minOS
    }

    func compatibilityIssues(on host: EngineHost) -> [String] {
        var issues: [String] = []
        let minimumOS = effectiveMinimumOS
        if let minimum = Self.osParts(minimumOS), let current = Self.osParts(host.osVersion),
           current.lexicographicallyPrecedes(minimum) {
            issues.append(hasOriginalAlphaHost
                ? "The original alpha’s Wine library targets macOS \(minimumOS) and uses pipe2. Select a compatible engine in Settings."
                : "This provider requires macOS \(minimumOS) or newer.")
        }
        if architecture == "arm64" && host.architecture != "arm64" { issues.append("This provider requires an Apple Silicon Mac.") }
        if host.architecture == "arm64" && architecture == "x86_64" && !rosettaRequired {
            issues.append("The x86-64 provider must declare its Rosetta requirement on Apple Silicon.")
        }
        if host.architecture == "arm64" && rosettaRequired {
            if !host.rosettaInstalled { issues.append("Rosetta is not detected. Install it through Apple's supported macOS flow before using this provider.") }
            if (EngineProviderManifest.osParts(host.osVersion)?.first ?? 0) >= 28 {
                issues.append("This Rosetta provider is not supported by GameBridge on macOS 28 or newer.")
            }
        }
        return issues
    }
}

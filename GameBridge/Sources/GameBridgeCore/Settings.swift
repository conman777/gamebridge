import Foundation

/// Preferences contain paths and metadata only; loading them never starts a runtime.
public struct BridgeSettings: Codable, Equatable {
    public static let currentSchemaVersion = 1
    public let schemaVersion: Int
    public var providerID: String
    public var prefixPath: String?
    public var runtimeRootPath: String?
    public var shaderCachePath: String?
    public var safeMode: Bool
    public var allowExperimentalProviders: Bool
    public var libraryRoots: [String]
    public var selectedGameID: String?
    public var automaticNetworkCheck: Bool
    public var metalFXUpscaling: MetalFXUpscalingConfig?

    public init(providerID: String = "wine-staging-11.17", prefixPath: String? = nil,
                runtimeRootPath: String? = nil, shaderCachePath: String? = nil,
                safeMode: Bool = true, libraryRoots: [String] = [],
                selectedGameID: String? = nil, automaticNetworkCheck: Bool = false,
                allowExperimentalProviders: Bool = false,
                metalFXUpscaling: MetalFXUpscalingConfig? = nil) {
        schemaVersion = Self.currentSchemaVersion
        self.providerID = providerID
        self.prefixPath = prefixPath
        self.runtimeRootPath = runtimeRootPath
        self.shaderCachePath = shaderCachePath
        self.safeMode = safeMode
        self.allowExperimentalProviders = allowExperimentalProviders
        self.libraryRoots = libraryRoots
        self.selectedGameID = selectedGameID
        self.automaticNetworkCheck = automaticNetworkCheck
        self.metalFXUpscaling = metalFXUpscaling
    }

    public func validated() throws -> BridgeSettings {
        guard !providerID.isEmpty, providerID.utf8.count <= 80,
              providerID != ".", providerID != "..",
              providerID.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                  || (48...57).contains($0) || [45, 46, 95].contains($0) }) else {
            throw BridgeSettingsError("Choose a runtime provider ID using letters, digits, dots, underscores, or hyphens.")
        }
        for (name, path) in [("Steam prefix", prefixPath), ("runtime package", runtimeRootPath),
                             ("shader cache", shaderCachePath)] {
            if let path { try Self.validatePath(path, name: name) }
        }
        guard libraryRoots.count <= 64 else { throw BridgeSettingsError("Choose at most 64 Steam library directories.") }
        for path in libraryRoots { try Self.validatePath(path, name: "Steam library") }
        var result = self
        if let selectedGameID {
            guard selectedGameID.utf8.count <= 80, !selectedGameID.isEmpty,
                  selectedGameID.utf8.allSatisfy({ (48...57).contains($0) }) else {
                throw BridgeSettingsError("The selected game's Steam app ID must contain digits only.")
            }
            let normalizedID = String(selectedGameID.drop(while: { $0 == "0" }))
            guard !normalizedID.isEmpty else { throw BridgeSettingsError("The selected game's Steam app ID must be greater than zero.") }
            result.selectedGameID = normalizedID
        }
        if let metalFXUpscaling {
            do { result.metalFXUpscaling = try metalFXUpscaling.validated() }
            catch { throw BridgeSettingsError(error.localizedDescription) }
        }
        return result
    }

    private static func validatePath(_ path: String, name: String) throws {
        guard path.hasPrefix("/"), path.utf8.count <= 16_384,
              !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw BridgeSettingsError("The \(name) path must be an absolute path without control characters.")
        }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, providerID, prefixPath, runtimeRootPath, shaderCachePath, safeMode
        case libraryRoots, selectedGameID, automaticNetworkCheck, allowExperimentalProviders, metalFXUpscaling
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let version = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        guard version == 0 || version == Self.currentSchemaVersion else {
            throw BridgeSettingsError("Settings schema \(version) is unsupported. The original settings have been preserved.")
        }
        self = try BridgeSettings(
            providerID: values.decodeIfPresent(String.self, forKey: .providerID) ?? "wine-staging-11.17",
            prefixPath: values.decodeIfPresent(String.self, forKey: .prefixPath),
            runtimeRootPath: values.decodeIfPresent(String.self, forKey: .runtimeRootPath),
            shaderCachePath: values.decodeIfPresent(String.self, forKey: .shaderCachePath),
            safeMode: values.decodeIfPresent(Bool.self, forKey: .safeMode) ?? true,
            libraryRoots: values.decodeIfPresent([String].self, forKey: .libraryRoots) ?? [],
            selectedGameID: values.decodeIfPresent(String.self, forKey: .selectedGameID),
            automaticNetworkCheck: values.decodeIfPresent(Bool.self, forKey: .automaticNetworkCheck) ?? false,
            allowExperimentalProviders: values.decodeIfPresent(Bool.self, forKey: .allowExperimentalProviders) ?? false,
            metalFXUpscaling: values.decodeIfPresent(MetalFXUpscalingConfig.self, forKey: .metalFXUpscaling)
        ).validated()
    }

    public func encode(to encoder: Encoder) throws {
        let settings = try validated()
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.currentSchemaVersion, forKey: .schemaVersion)
        try values.encode(settings.providerID, forKey: .providerID)
        try values.encodeIfPresent(settings.prefixPath, forKey: .prefixPath)
        try values.encodeIfPresent(settings.runtimeRootPath, forKey: .runtimeRootPath)
        try values.encodeIfPresent(settings.shaderCachePath, forKey: .shaderCachePath)
        try values.encode(settings.safeMode, forKey: .safeMode)
        try values.encode(settings.allowExperimentalProviders, forKey: .allowExperimentalProviders)
        try values.encode(settings.libraryRoots, forKey: .libraryRoots)
        try values.encodeIfPresent(settings.selectedGameID, forKey: .selectedGameID)
        try values.encode(settings.automaticNetworkCheck, forKey: .automaticNetworkCheck)
        try values.encodeIfPresent(settings.metalFXUpscaling, forKey: .metalFXUpscaling)
    }
}

public struct BridgeSettingsError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct BridgeSettingsStore {
    public let url: URL
    public init(url: URL) { self.url = url.standardizedFileURL }
    public var backupURL: URL { url.appendingPathExtension("backup") }
    public var backupAvailable: Bool {
        guard let data = try? existingData(at: backupURL) else { return false }
        return (try? decode(data)) != nil
    }

    /// Missing settings and legacy schemas are resolved in memory without disk writes.
    public func load() throws -> BridgeSettings {
        try validateStoreURL()
        guard let data = try existingData(at: url) else { return BridgeSettings() }
        return try decode(data)
    }

    public func save(_ settings: BridgeSettings) throws {
        try validateStoreURL()
        let data = try encode(settings)
        if let previous = try existingData(at: url) {
            // Do not overwrite unreadable, invalid, or future settings with defaults.
            _ = try decode(previous)
            if previous == data { return }
            if try isLegacy(previous) { _ = try archive(previous, reason: "migration") }
            try previous.write(to: backupURL, options: .atomic)
        }
        try write(data)
    }

    /// Explicit reset preserves even corrupt settings before replacing them.
    @discardableResult
    public func reset() throws -> URL? {
        try validateStoreURL()
        let backup: URL?
        if let previous = try existingData(at: url, enforceSizeLimit: false) {
            backup = try archive(previous, reason: "reset")
        } else { backup = nil }
        try write(encode(BridgeSettings()))
        return backup
    }

    /// A candidate is fully decoded before either the current settings or backups change.
    @discardableResult
    public func restore(from backup: URL) throws -> BridgeSettings {
        try validateStoreURL()
        guard backup.isFileURL, let data = try existingData(at: backup) else {
            throw BridgeSettingsError("The settings backup could not be found.")
        }
        let settings = try decode(data)
        let replacement = try encode(settings)
        if let previous = try existingData(at: url, enforceSizeLimit: false) {
            _ = try archive(previous, reason: "recovery")
        }
        try write(replacement)
        return settings
    }

    @discardableResult
    public func recoverFromBackup() throws -> BridgeSettings { try restore(from: backupURL) }

    private func validateStoreURL() throws {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.lastPathComponent.isEmpty else {
            throw BridgeSettingsError("Settings must be saved to an absolute file URL.")
        }
    }

    private func existingData(at candidate: URL, enforceSizeLimit: Bool = true) throws -> Data? {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: candidate.path) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw BridgeSettingsError("The settings file must be a regular file, not a directory or symbolic link.")
        }
        if enforceSizeLimit, let size = attributes[.size] as? NSNumber, size.int64Value > 1_048_576 {
            throw BridgeSettingsError("The settings file is unexpectedly large. Its contents have been preserved.")
        }
        return try Data(contentsOf: candidate)
    }

    private func decode(_ data: Data) throws -> BridgeSettings {
        do { return try JSONDecoder().decode(BridgeSettings.self, from: data) }
        catch let error as BridgeSettingsError { throw error }
        catch { throw BridgeSettingsError("The saved settings are unreadable. Preserve or restore the settings before saving changes.") }
    }

    private func encode(_ settings: BridgeSettings) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        guard data.count <= 1_048_576 else {
            throw BridgeSettingsError("The settings exceed the supported file size. The previous settings have been preserved.")
        }
        return data
    }

    private func isLegacy(_ data: Data) throws -> Bool {
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (object?["schemaVersion"] as? Int ?? 0) == 0
    }

    private func write(_ data: Data) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private func archive(_ data: Data, reason: String) throws -> URL {
        let backup = url.deletingLastPathComponent().appendingPathComponent(
            "\(url.lastPathComponent).\(reason)-\(UUID().uuidString).backup")
        try data.write(to: backup, options: .atomic)
        return backup
    }
}

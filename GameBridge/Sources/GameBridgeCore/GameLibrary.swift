import Foundation

public enum GameCompatibilityStatus: String, Codable, CaseIterable {
    case verified, untested, experimental, unsupported
}

/// Evidence about GameBridge, rather than a game's installation or a user's ownership.
public struct GameCompatibility: Codable, Equatable {
    public let status: GameCompatibilityStatus
    public let evidence: String
    public let sourceURL: String?
    public let checkedAt: String?

    public init(status: GameCompatibilityStatus, evidence: String,
                sourceURL: String? = nil, checkedAt: String? = nil) {
        self.status = status
        self.evidence = evidence
        self.sourceURL = sourceURL
        self.checkedAt = checkedAt
    }

    public static let untested = GameCompatibility(
        status: .untested,
        evidence: "This game has not been tested with GameBridge. Installation metadata does not establish compatibility.")
}

public struct GameProfile: Codable, Identifiable, Equatable {
    public let steamID: String
    public let title: String
    public let installDirectory: String?
    public let launchArguments: [String]
    public let engineID: String?
    public let genre: String?
    public let compatibility: GameCompatibility
    /// Alternative provider backends. A matching declaration is necessary, not proof of playability.
    public let requiredGraphicsCapabilities: [String]
    public let renderer: GameRenderer
    public let conservativeCPU: Bool
    public let recordFrames: Bool
    public let useGameRules: Bool
    public var id: String { steamID }

    public init(steamID: String, title: String, installDirectory: String? = nil,
                launchArguments: [String]? = nil, engineID: String? = nil,
                genre: String? = nil, compatibility: GameCompatibility = .untested,
                requiredGraphicsCapabilities: [String] = [], renderer: GameRenderer = .automatic,
                conservativeCPU: Bool = false, recordFrames: Bool = false, useGameRules: Bool = true) throws {
        let normalizedID = try Self.normalizedSteamID(steamID)
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTitle.isEmpty else { throw BridgeError("Enter a game title.") }
        guard normalizedTitle.utf8.count <= 512,
              !normalizedTitle.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw BridgeError("The game title must be at most 512 bytes and cannot contain control characters.")
        }
        let defaults = GameRule.bundled[normalizedID]?.defaultFPSLimit.map { ["+fps_max", String($0)] }
        let arguments = launchArguments ?? (useGameRules ? defaults : nil) ?? []
        guard arguments.count <= 64 else { throw BridgeError("Use at most 64 launch arguments.") }
        for argument in arguments {
            guard !argument.isEmpty, argument.utf8.count <= 4096,
                  !argument.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw BridgeError("Each launch argument must contain 1 to 4096 bytes and no control characters.")
            }
        }
        if let engineID {
            guard !engineID.isEmpty, engineID.utf8.count <= 80,
                  engineID.utf8.allSatisfy(Self.isIdentifierByte) else {
                throw BridgeError("Choose a valid engine identifier using letters, digits, dots, underscores or hyphens.")
            }
        }
        if let installDirectory {
            guard !installDirectory.isEmpty,
                  !installDirectory.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw BridgeError("The installation directory cannot be empty or contain control characters.")
            }
        }
        guard requiredGraphicsCapabilities.count <= 16,
              Set(requiredGraphicsCapabilities).count == requiredGraphicsCapabilities.count,
              requiredGraphicsCapabilities.allSatisfy({
                  !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 80
                      && $0.utf8.allSatisfy(Self.isIdentifierByte)
              }) else {
            throw BridgeError("Use at most 16 unique graphics backend identifiers with letters, digits, dots, underscores or hyphens.")
        }
        self.steamID = normalizedID
        self.title = normalizedTitle
        self.installDirectory = installDirectory
        self.launchArguments = arguments
        self.engineID = engineID
        self.genre = genre
        self.compatibility = compatibility
        self.requiredGraphicsCapabilities = requiredGraphicsCapabilities
        self.renderer = renderer
        self.conservativeCPU = conservativeCPU
        self.recordFrames = recordFrames
        self.useGameRules = useGameRules
    }

    // These metadata identifiers are deliberately ASCII. Checking bytes avoids
    // Foundation CharacterSet bridging in optimized catalog initialization.
    private static func isIdentifierByte(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90)
            || (byte >= 97 && byte <= 122) || byte == 45 || byte == 46 || byte == 95
    }

    static func normalizedSteamID(_ steamID: String) throws -> String {
        guard !steamID.isEmpty, steamID.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw BridgeError("Enter a Steam app ID using digits only, without a URL or launch arguments.")
        }
        let normalizedID = String(steamID.drop(while: { $0 == "0" }))
        guard !normalizedID.isEmpty else { throw BridgeError("The Steam app ID must be greater than zero.") }
        guard normalizedID.utf8.count <= 20 else { throw BridgeError("The Steam app ID is too long.") }
        return normalizedID
    }

    public static let cs2 = try! GameProfile(steamID: "730", title: "Counter-Strike 2",
        requiredGraphicsCapabilities: ["dxmt-d3d11-metal"])

    private enum CodingKeys: String, CodingKey {
        case steamID, title, installDirectory, launchArguments, engineID, genre, compatibility, requiredGraphicsCapabilities, renderer, conservativeCPU, recordFrames, useGameRules
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(steamID: values.decode(String.self, forKey: .steamID),
                      title: values.decode(String.self, forKey: .title),
                      installDirectory: values.decodeIfPresent(String.self, forKey: .installDirectory),
                      launchArguments: values.decodeIfPresent([String].self, forKey: .launchArguments),
                      engineID: values.decodeIfPresent(String.self, forKey: .engineID),
                      genre: values.decodeIfPresent(String.self, forKey: .genre),
                      compatibility: values.decodeIfPresent(GameCompatibility.self, forKey: .compatibility) ?? .untested,
                      requiredGraphicsCapabilities: values.decodeIfPresent([String].self, forKey: .requiredGraphicsCapabilities) ?? [],
                      renderer: values.decodeIfPresent(GameRenderer.self, forKey: .renderer) ?? .automatic,
                      conservativeCPU: values.decodeIfPresent(Bool.self, forKey: .conservativeCPU) ?? false,
                      recordFrames: values.decodeIfPresent(Bool.self, forKey: .recordFrames) ?? false,
                      useGameRules: values.decodeIfPresent(Bool.self, forKey: .useGameRules) ?? true)
    }
}

public struct GameLibraryStore {
    public let url: URL
    public init(url: URL) { self.url = url.standardizedFileURL }
    public var backupURL: URL { url.appendingPathExtension("bak") }
    public var historyDirectory: URL { url.deletingLastPathComponent().appendingPathComponent("library-history", isDirectory: true) }
    public var backupAvailable: Bool { (try? decoded(readLibraryData(at: backupURL))) != nil }

    private struct Document: Codable {
        let version: Int
        var games: [GameProfile]
        var hiddenSteamIDs: [String]?
    }

    public func load() throws -> [GameProfile] { try loadDocument().games }

    private func loadDocument() throws -> Document {
        do { return try decoded(readLibraryData(at: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Document(version: 1, games: []) }
    }

    public func save(_ profiles: [GameProfile]) throws {
        var document = try loadDocument()
        document.games = profiles
        try saveDocument(document)
    }

    private func saveDocument(_ document: Document) throws {
        try rejectDuplicates(document.games)
        // Preserve an existing unreadable library, even when save is called directly.
        let previous: Data?
        do {
            let snapshot = try readLibraryData(at: url)
            _ = try decoded(snapshot)
            previous = snapshot
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            previous = nil
        }
        let data = try encoded(document)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let previous {
            if FileManager.default.fileExists(atPath: backupURL.path) {
                _ = try archive(readLibraryData(at: backupURL), kind: "backup")
            }
            try previous.write(to: backupURL, options: .atomic)
        }
        try data.write(to: url, options: .atomic)
        pruneBackupHistory()
    }

    public func mergeDiscovered(_ profiles: [GameProfile]) throws -> [GameProfile] {
        var document = try loadDocument()
        var excluded = Set(document.games.map(\.id)).union(document.hiddenSteamIDs ?? [])
        let additions = profiles.filter { excluded.insert($0.id).inserted }
        if !additions.isEmpty {
            document.games += additions
            try saveDocument(document)
        }
        return document.games
    }

    @discardableResult
    public func add(_ profile: GameProfile) throws -> [GameProfile] {
        var document = try loadDocument()
        guard !document.games.contains(where: { $0.id == profile.id }) else {
            throw BridgeError("A game with Steam app ID \(profile.steamID) is already in your library.")
        }
        document.games.append(profile)
        document.hiddenSteamIDs?.removeAll { $0 == profile.id }
        try saveDocument(document)
        return document.games
    }

    @discardableResult
    public func update(_ profile: GameProfile) throws -> [GameProfile] {
        var document = try loadDocument()
        guard let index = document.games.firstIndex(where: { $0.id == profile.id }) else {
            throw BridgeError("There is no game with Steam app ID \(profile.steamID) to edit.")
        }
        document.games[index] = profile
        try saveDocument(document)
        return document.games
    }

    /// Hide the profile from discovery as part of the same atomic library write.
    @discardableResult
    public func remove(steamID: String) throws -> [GameProfile] {
        let id = try GameProfile.normalizedSteamID(steamID)
        var document = try loadDocument()
        guard let index = document.games.firstIndex(where: { $0.id == id }) else {
            throw BridgeError("There is no game with Steam app ID \(id) to remove.")
        }
        document.games.remove(at: index)
        document.hiddenSteamIDs = Set(document.hiddenSteamIDs ?? []).union([id]).sorted()
        try saveDocument(document)
        return document.games
    }

    /// Explicit recovery is the only operation allowed to replace an unreadable library.
    /// The original bytes are retained in a recovery archive, which history pruning never removes.
    @discardableResult
    public func recoverFromBackup() throws -> [GameProfile] {
        let document = try decoded(readLibraryData(at: backupURL))
        let data = try encoded(document)
        _ = try preserveForRecovery()
        try data.write(to: url, options: .atomic)
        return document.games
    }

    /// Starts an empty library after preserving the current file, including corrupt data.
    /// A valid backup remains available for a later explicit restore.
    @discardableResult
    public func recoverAsEmpty() throws -> URL? {
        let preserved = try preserveForRecovery()
        try encoded(Document(version: 1, games: [])).write(to: url, options: .atomic)
        return preserved
    }

    private func readLibraryData(at location: URL) throws -> Data {
        let resolved = location.resolvingSymlinksInPath()
        let attributes = try FileManager.default.attributesOfItem(atPath: resolved.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw BridgeError("The library path must contain a regular JSON file.")
        }
        let limit = 4_194_304
        let handle = try FileHandle(forReadingFrom: resolved)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(65_536, limit - data.count + 1)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else {
                throw BridgeError("The library file is too large to read safely. Its original contents have been preserved.")
            }
        }
        return data
    }

    private func decoded(_ data: Data) throws -> Document {
        let decoder = JSONDecoder()
        let document: Document
        // Array files are the original format. Reading them is passive; the next save migrates them.
        if data.first(where: { ![9, 10, 13, 32].contains($0) }) == 91 {
            document = try Document(version: 1, games: decoder.decode([GameProfile].self, from: data))
        } else {
            document = try decoder.decode(Document.self, from: data)
            guard document.version == 1 else {
                throw BridgeError("This library uses format version \(document.version), which this app cannot read. It has not been changed.")
            }
        }
        try rejectDuplicates(document.games)
        return document
    }

    private func encoded(_ document: Document) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(document)
        guard data.count <= 4_194_304 else {
            throw BridgeError("The library exceeds its 4 MB storage limit. Its current file and backup have not been changed.")
        }
        return data
    }

    private func preserveForRecovery() throws -> URL? {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let source = url.resolvingSymlinksInPath()
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw BridgeError("The library path is not a regular file and cannot be recovered automatically.")
        }
        try FileManager.default.createDirectory(at: historyDirectory, withIntermediateDirectories: true)
        let destination = historyDirectory.appendingPathComponent("recovery-\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString).json")
        // Copy rather than buffer, so explicit recovery also preserves an oversized corrupt file.
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    private func archive(_ data: Data, kind: String) throws -> URL {
        try FileManager.default.createDirectory(at: historyDirectory, withIntermediateDirectories: true)
        let name = "\(kind)-\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString).json"
        let destination = historyDirectory.appendingPathComponent(name)
        try data.write(to: destination, options: .atomic)
        return destination
    }

    private func pruneBackupHistory() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: historyDirectory,
                    includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return }
        let backups = files.filter { $0.lastPathComponent.hasPrefix("backup-") && $0.pathExtension == "json" }
            .sorted {
                let first = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let second = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return first == second ? $0.lastPathComponent > $1.lastPathComponent : first > second
            }
        for file in backups.dropFirst(5) { try? FileManager.default.removeItem(at: file) }
    }

    private func rejectDuplicates(_ profiles: [GameProfile]) throws {
        var ids = Set<String>()
        for profile in profiles where !ids.insert(profile.id).inserted {
            throw BridgeError("The game library contains duplicate Steam app ID \(profile.steamID).")
        }
    }
}

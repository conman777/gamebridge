import Foundation

public struct GameProfile: Codable, Identifiable, Equatable {
    public let steamID: String
    public let title: String
    public let installDirectory: String?
    public var id: String { steamID }

    public init(steamID: String, title: String, installDirectory: String? = nil) throws {
        guard !steamID.isEmpty, steamID.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw BridgeError("Enter a Steam app ID using digits only, without a URL or launch arguments.")
        }
        let normalizedID = String(steamID.drop(while: { $0 == "0" }))
        guard !normalizedID.isEmpty else { throw BridgeError("The Steam app ID must be greater than zero.") }
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTitle.isEmpty else { throw BridgeError("Enter a game title.") }
        self.steamID = normalizedID
        self.title = normalizedTitle
        self.installDirectory = installDirectory
    }

    public static let cs2 = try! GameProfile(steamID: "730", title: "Counter-Strike 2")

    private enum CodingKeys: String, CodingKey { case steamID, title, installDirectory }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(steamID: values.decode(String.self, forKey: .steamID),
                      title: values.decode(String.self, forKey: .title),
                      installDirectory: values.decodeIfPresent(String.self, forKey: .installDirectory))
    }
}

public struct GameLibraryStore {
    public let url: URL
    public init(url: URL) { self.url = url.standardizedFileURL }

    public func load() throws -> [GameProfile] {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [.cs2] }
        let profiles = try JSONDecoder().decode([GameProfile].self, from: data)
        try rejectDuplicates(profiles)
        return profiles
    }

    public func save(_ profiles: [GameProfile]) throws {
        try rejectDuplicates(profiles)
        // Preserve an existing unreadable library, even when save is called directly.
        _ = try load()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profiles)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    @discardableResult
    public func add(_ profile: GameProfile) throws -> [GameProfile] {
        var profiles = try load()
        guard !profiles.contains(where: { $0.id == profile.id }) else {
            throw BridgeError("A game with Steam app ID \(profile.steamID) is already in your library.")
        }
        profiles.append(profile)
        try save(profiles)
        return profiles
    }

    private func rejectDuplicates(_ profiles: [GameProfile]) throws {
        var ids = Set<String>()
        for profile in profiles where !ids.insert(profile.id).inserted {
            throw BridgeError("The game library contains duplicate Steam app ID \(profile.steamID).")
        }
    }
}

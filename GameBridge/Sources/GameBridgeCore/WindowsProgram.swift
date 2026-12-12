import Foundation

/// A shortcut and its Wine environment have independent identities. A setup
/// program may disappear after installation while its environment stays useful.
public struct WindowsProgram: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var executable: URL
    public var workingDirectory: URL?
    public var arguments: [String]
    public var renderer: GameRenderer
    public var environmentAnchor: URL
    public var source: String?
    public var importNote: String?
    public var storeKey: String?
    public var useGameRules = true

    public init(file: URL, renderer: GameRenderer = .automatic) {
        id = UUID()
        executable = file.standardizedFileURL
        title = file.deletingPathExtension().lastPathComponent
        arguments = []
        self.renderer = renderer
        environmentAnchor = file.standardizedFileURL
    }

    public var directory: URL { workingDirectory ?? executable.deletingLastPathComponent() }
    public var environmentKey: String { GameCompatibilityPlan.standaloneKey(environmentAnchor) }

    public func validate() throws {
        func valid(_ text: String, limit: Int) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= limit &&
                !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }
        for path in [executable, directory, environmentAnchor] {
            guard path.isFileURL, path.host?.isEmpty != false, path.query == nil, path.fragment == nil,
                  path.path.hasPrefix("/"), valid(path.path, limit: 4096) else {
                throw BridgeError("Choose a local file or working directory.")
            }
        }
        guard storeKey.map(GameRule.validStoreKey) ?? true,
              executable.pathExtension.lowercased() == "exe", environmentAnchor.pathExtension.lowercased() == "exe",
              valid(title, limit: 512), source.map({ valid($0, limit: 128) }) ?? true,
              importNote.map({ valid($0, limit: 512) }) ?? true else {
            throw BridgeError("Check the Windows executable and shortcut name.")
        }
        guard arguments.count <= 64, arguments.allSatisfy({ valid($0, limit: 4096) }) else {
            throw BridgeError("Use up to 64 nonempty launch arguments, one per line.")
        }
    }

    public func preview(paths: BridgePaths) throws -> GameCompatibilityPlan {
        try validate()
        let managed = paths.root.appendingPathComponent("prefixes/standalone").resolvingSymlinksInPath().path + "/"
        let active = paths.prefix.resolvingSymlinksInPath().path + "/"
        let expected = paths.root.appendingPathComponent("prefixes/standalone").standardizedFileURL.path + "/"
        if paths.prefix.path.hasPrefix(expected), !active.hasPrefix(managed) {
            throw BridgeError("The Windows environment points outside the managed directory.")
        }
        for url in [executable, directory] {
            let path = url.resolvingSymlinksInPath().path
            guard !path.hasPrefix(managed) || path.hasPrefix(active) else {
                throw BridgeError("This program belongs to a different Windows environment. Choose its original environment and engine.")
            }
        }
        let values = try? directory.resourceValues(forKeys: [.isDirectoryKey])
        guard values?.isDirectory == true else { throw BridgeError("The working directory is unavailable.") }
        return try GameCompatibilityPlan.standalone(executable, paths: paths, renderer: renderer,
                                                     arguments: arguments, storeKey: storeKey, useGameRules: useGameRules)
    }
}

/// Keep shortcut changes independent from the Steam library and never write
/// over unreadable or unexpectedly changed metadata.
public struct WindowsProgramStore {
    private struct Document: Codable {
        var version: Int
        var programs: [WindowsProgram]
    }
    let file: URL
    private static let limit = 2 * 1024 * 1024
    public init(root: URL) { file = root.appendingPathComponent("programs.json") }

    private func validate(_ programs: [WindowsProgram]) throws {
        guard programs.count <= 1024, Set(programs.map(\.id)).count == programs.count else {
            throw BridgeError("The Windows shortcut list is too large or contains duplicate identifiers.")
        }
        for program in programs { try program.validate() }
    }

    public func load() throws -> [WindowsProgram] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let data = try EngineProviderManifest.boundedData(at: file, maxBytes: Self.limit)
        let document = try JSONDecoder().decode(Document.self, from: data)
        guard document.version == 1 else { throw BridgeError("Unsupported Windows shortcut format.") }
        try validate(document.programs)
        return document.programs
    }

    public func replace(_ previous: [WindowsProgram], with programs: [WindowsProgram]) throws {
        try validate(programs)
        guard try load() == previous else { throw BridgeError("Windows shortcuts changed on disk. Reopen GameBridge before saving.") }
        let data = try JSONEncoder().encode(Document(version: 1, programs: programs))
        guard data.count <= Self.limit else { throw BridgeError("The Windows shortcut list exceeds 2 MB.") }
        try LocalRecordFiles.write(data, to: file)
    }
}

/// Resolve only a user-selected local manifest. Installation paths, launch
/// commands, links, prerequisite installers and credentials are never imported.
public enum LocalGameImport {
    private struct GOG: Decodable {
        struct PlayTask: Decodable {
            let isPrimary: Bool?
            let path: String?
            let workingDir: String?
            let type: String?
            let arguments: ArgumentPresence?
        }
        let playTasks: [PlayTask]
        let name: String?
    }

    private struct ArgumentPresence: Decodable {
        let supplied: Bool
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let string = try? value.decode(String.self) { supplied = !string.isEmpty }
            else if let array = try? value.decode([String].self) { supplied = !array.isEmpty }
            else { supplied = true }
        }
    }

    private struct Epic: Decodable {
        let AppName: String?
        let DisplayName: String?
        let LaunchExecutable: String
        let LaunchCommand: ArgumentPresence?
        let bCanRunOffline: Bool?
        let bIsExecutable: Bool?
    }

    public static func read(_ file: URL, epicGameDirectory: URL? = nil) throws -> WindowsProgram {
        let ext = file.pathExtension.lowercased()
        if ext == "exe" { return WindowsProgram(file: file) }
        guard ext == "info" || ext == "item" else {
            throw BridgeError("Choose a Windows executable, GOG .info file or Epic .item file.")
        }
        let data = try EngineProviderManifest.boundedData(at: file, maxBytes: 2 * 1024 * 1024)
        let root: URL, name: String?, path: String, work: String?, source: String, hasArguments: Bool
        var storeKey: String?
        if ext == "info" {
            let stem = file.deletingPathExtension().lastPathComponent.lowercased()
            guard stem.hasPrefix("goggame-"), stem.count > 8,
                  stem.dropFirst(8).utf8.allSatisfy({ (48...57).contains($0) }),
                  let info = try? JSONDecoder().decode(GOG.self, from: data) else {
                throw BridgeError("Choose the installed game’s goggame-<id>.info file.")
            }
            let primary = info.playTasks.filter { $0.isPrimary == true }
            guard primary.count == 1, let task = primary.first, let executable = task.path,
                  task.type == nil || task.type?.lowercased() == "filetask" else {
                throw BridgeError("This GOG game has no unique primary executable. Choose its .exe directly.")
            }
            source = "GOG"
            storeKey = "gog-" + String(stem.dropFirst(8))
            root = file.deletingLastPathComponent()
            path = executable
            name = info.name
            work = task.workingDir ?? ""
            hasArguments = task.arguments?.supplied == true
        } else {
            guard let folder = epicGameDirectory, let item = try? JSONDecoder().decode(Epic.self, from: data),
                  item.bIsExecutable != false else {
                throw BridgeError("Choose an Epic game manifest and the matching installed game folder.")
            }
            guard item.bCanRunOffline != false else {
                throw BridgeError("This game requires Epic online services. Start it through the official launcher.")
            }
            source = "Epic"
            if let app = item.AppName, EngineProviderManifest.validIdentifier(app) { storeKey = "epic-" + app }
            root = folder
            path = item.LaunchExecutable
            name = item.DisplayName
            work = nil
            hasArguments = item.LaunchCommand?.supplied == true
        }
        let exe = try resolve(path, in: root, directory: false)
        var program = WindowsProgram(file: exe)
        program.source = source
        program.storeKey = storeKey
        if let name, !name.isEmpty { program.title = name }
        if let work { program.workingDirectory = try resolve(work, in: root, directory: true) }
        var notes = [String]()
        if hasArguments { notes.append("The store specifies launch arguments. Review and enter any required arguments manually.") }
        if source == "Epic" { notes.append("Some Epic games require the official launcher even when offline play is listed.") }
        if !notes.isEmpty { program.importNote = notes.joined(separator: " ") }
        try program.validate()
        return program
    }

    private static func resolve(_ relative: String, in folder: URL, directory: Bool) throws -> URL {
        let path = relative.replacingOccurrences(of: "\\", with: "/")
        let parts = path.split(separator: "/")
        let invalid = BridgeError("The manifest must refer to files inside the selected game folder.")
        guard folder.isFileURL, folder.standardizedFileURL.path != "/", path.utf8.count <= 4096,
              !path.hasPrefix("/"), !path.contains(":"), !parts.contains(".."), parts.count <= 32,
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw invalid }
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        var url = root
        for part in parts where part != "." {
            url.appendPathComponent(String(part))
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink == false else { throw invalid }
        }
        let metadata = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        let correctType = directory ? metadata.isDirectory == true
            : metadata.isRegularFile == true && url.pathExtension.lowercased() == "exe"
        guard correctType, url == root || url.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else {
            throw invalid
        }
        return url
    }
}

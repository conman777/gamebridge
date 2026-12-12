import Foundation
import Darwin

public enum GameInstallationState: String, Codable, CaseIterable {
    case unknown, notInstalled, installing, updating, installed, unavailable
}

public struct GameInstallation: Codable, Equatable {
    public let state: GameInstallationState
    public let directory: String?
    public let reason: String
    public var isInstalled: Bool { state == .installed }

    public init(state: GameInstallationState, directory: String? = nil, reason: String) {
        self.state = state
        self.directory = directory
        self.reason = reason
    }
}

/// Passive installation inspection. Callers supply selected library roots explicitly.
/// It never opens Steam, inspects account data, or changes an installation.
public enum GameInstallationDiscovery {
    /// A Mac and Windows depot can use the same app ID and directory name.
    /// Keep ordinary metadata inspection available for finding shared Mac assets.
    public static func inspectWindows(profile: GameProfile, libraryRoots: [URL]) -> GameInstallation {
        if profile.id == PoE2Setup.profile.id && profile.installDirectory == nil {
            return PoE2Setup.windowsInstallation(roots: libraryRoots)
        }
        let first = inspect(profile: profile, libraryRoots: libraryRoots)
        guard first.isInstalled, let folder = first.directory, isMacOnly(URL(fileURLWithPath: folder)) else { return first }
        if profile.installDirectory == nil {
            for root in libraryRoots {
                let next = inspect(profile: profile, libraryRoots: [root])
                if next.isInstalled, let path = next.directory, path != folder, !isMacOnly(URL(fileURLWithPath: path)) {
                    return next
                }
            }
        }
        return GameInstallation(state: .notInstalled, directory: folder,
            reason: "This is a Mac application. Use Mac Steam or install the Windows version in a separate Steam library.")
    }

    static func isMacOnly(_ folder: URL) -> Bool {
        guard let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles]) else { return false }
        for _ in 0..<1024 {
            guard let item = entries.nextObject() as? URL else { break }
            if item.pathExtension.lowercased() == "app",
               (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                return WindowsExecutable.discover(in: folder, preferred: []) == nil
            }
        }
        return false
    }

    public static func inspect(profile: GameProfile, libraryRoots: [URL]) -> GameInstallation {
        if let selectedDirectory = profile.installDirectory {
            let directory = URL(fileURLWithPath: selectedDirectory).standardizedFileURL
            guard (selectedDirectory as NSString).isAbsolutePath else {
                return GameInstallation(state: .unavailable, directory: selectedDirectory,
                    reason: "Choose an absolute installation directory.")
            }
            // A selected path is useful when a library has moved. Metadata can still report an update.
            let metadata = inspectRoots(profile: profile, roots: libraryRoots)
            if metadata.state == .installing || metadata.state == .updating { return metadata }
            if metadata.state == .unavailable || metadata.state == .unknown, let metadataDirectory = metadata.directory,
               URL(fileURLWithPath: metadataDirectory).resolvingSymlinksInPath() == directory.resolvingSymlinksInPath() {
                return metadata
            }
            if readableDirectory(directory) {
                return GameInstallation(state: .installed, directory: directory.path,
                    reason: "The selected installation directory is present. Gameplay has not been verified.")
            }
            if metadata.state == .installed { return metadata }
            return GameInstallation(state: .unavailable, directory: directory.path,
                reason: "The selected installation directory is missing or unreadable. Reconnect its drive or select the moved directory.")
        }
        return inspectRoots(profile: profile, roots: libraryRoots)
    }

    /// Reads only the selected root's libraryfolders.vdf, including older direct-path entries.
    /// Missing metadata is a normal case: the selected root remains available for inspection.
    public static func discoverLibraryRoots(selectedRoot: URL, driveMappings: [String: URL] = [:]) throws -> [URL] {
        guard selectedRoot.isFileURL else { throw BridgeError("Select a local Steam library directory.") }
        // Discovery returns directory URLs consistently, regardless of a caller's trailing slash.
        let selected = URL(fileURLWithPath: selectedRoot.standardizedFileURL.path, isDirectory: true)
        let apps = steamAppsDirectory(selected)
        guard readableDirectory(apps) else {
            throw BridgeError("The selected Steam library is missing or unreadable.")
        }
        let metadata = apps.appendingPathComponent("libraryfolders.vdf")
        guard FileManager.default.fileExists(atPath: metadata.path) else { return [selected] }
        let document = try readKeyValues(metadata)
        guard let folders = try document.object("libraryfolders") else {
            throw BridgeError("The selected libraryfolders.vdf has no libraryfolders section.")
        }
        var roots = [selected]
        var seen = Set([apps.path])
        for (index, value) in folders.entries where !index.isEmpty && index.utf8.allSatisfy({ (48...57).contains($0) }) {
            let path: String?
            switch value {
            case .string(let directPath): path = directPath
            case .object(let details): path = try details.string("path")
            }
            guard let path, !path.isEmpty,
                  !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { continue }
            // Windows paths need explicit mappings, never inferred account or prefix state.
            guard let root = mappedLibraryPath(path, driveMappings: driveMappings) else { continue }
            if seen.insert(steamAppsDirectory(root).path).inserted { roots.append(root) }
        }
        return roots
    }

    /// Scans selected Steam library roots for installed `appmanifest_*.acf` entries so games
    /// downloaded in Steam appear in the library automatically without manual App ID entry.
    public static func discoverInstalledGames(libraryRoots: [URL]) -> [GameProfile] {
        let ignoredAppIDs: Set<String> = ["228980"] // Steamworks Common Redistributables
        let fm = FileManager.default
        var discovered: [GameProfile] = []
        var seenIDs = Set<String>()
        var inspectedApps = Set<String>()
        for root in libraryRoots where root.isFileURL {
            let apps = steamAppsDirectory(root.standardizedFileURL)
            guard inspectedApps.insert(apps.path).inserted, readableDirectory(apps),
                  let entries = try? fm.contentsOfDirectory(at: apps, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { continue }
            for file in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = file.lastPathComponent
                guard name.hasPrefix("appmanifest_"), name.hasSuffix(".acf") else { continue }
                guard let metadata = try? readKeyValues(file),
                      let state = try? metadata.object("AppState"),
                      let rawID = try? state.string("appid"),
                      let appID = try? GameProfile.normalizedSteamID(rawID),
                      !ignoredAppIDs.contains(appID),
                      seenIDs.insert(appID).inserted,
                      let title = try? state.string("name"), !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let template = GameCatalog.entry(steamID: appID)?.profile
                if let profile = try? GameProfile(steamID: appID, title: title,
                                                  launchArguments: template?.launchArguments,
                                                  engineID: template?.engineID,
                                                  genre: template?.genre,
                                                  compatibility: template?.compatibility ?? .untested,
                                                  requiredGraphicsCapabilities: template?.requiredGraphicsCapabilities ?? []) {
                    discovered.append(profile)
                }
            }
        }
        return discovered
    }

    private static func inspectRoots(profile: GameProfile, roots: [URL]) -> GameInstallation {
        guard !roots.isEmpty else {
            return GameInstallation(state: .unknown,
                reason: "Select a Steam library or installation directory to inspect this game.")
        }
        var problems = [GameInstallation]()
        var pending: GameInstallation?
        var unknown: GameInstallation?
        var inspected = Set<String>()
        for root in roots {
            guard root.isFileURL else {
                problems.append(GameInstallation(state: .unavailable, reason: "A library path is not a local directory."))
                continue
            }
            let apps = steamAppsDirectory(root.standardizedFileURL)
            guard inspected.insert(apps.path).inserted else { continue }
            guard readableDirectory(apps) else {
                problems.append(GameInstallation(state: .unavailable, directory: apps.path,
                    reason: "A selected library is missing or unreadable. Reconnect its drive or choose its new location."))
                continue
            }
            let manifest = apps.appendingPathComponent("appmanifest_\(profile.steamID).acf")
            guard FileManager.default.fileExists(atPath: manifest.path) else { continue }
            do {
                let result = try inspectManifest(manifest, profile: profile, apps: apps)
                if result.state == .installed { return result }
                if result.state == .installing || result.state == .updating {
                    pending = pending ?? result
                } else if result.state == .unavailable { problems.append(result) }
                else if result.state == .unknown { unknown = unknown ?? result }
            } catch {
                problems.append(GameInstallation(state: .unavailable, directory: apps.path,
                    reason: "This game's installation metadata is unreadable or invalid: \(error.localizedDescription)"))
            }
        }
        if let pending { return pending }
        if let unknown { return unknown }
        if let problem = problems.first { return problem }
        return GameInstallation(state: .notInstalled,
            reason: "No installation for this app ID was found in the selected libraries. This does not indicate ownership.")
    }

    private static func inspectManifest(_ manifest: URL, profile: GameProfile, apps: URL) throws -> GameInstallation {
        let metadata = try readKeyValues(manifest)
        guard let state = try metadata.object("AppState"),
              let appID = try state.string("appid"),
              try GameProfile.normalizedSteamID(appID) == profile.id,
              let flagsString = try state.string("StateFlags"), !flagsString.isEmpty,
              flagsString.utf8.allSatisfy({ (48...57).contains($0) }), let flags = UInt64(flagsString) else {
            throw BridgeError("The appmanifest has a missing or mismatched app ID or invalid StateFlags.")
        }
        let installName = try state.string("installdir")
        var directory: URL?
        if let installName, !installName.isEmpty {
            // Steam records a single folder name. Never traverse outside steamapps/common.
            guard installName != ".", installName != "..",
                  !installName.contains("/"), !installName.contains("\\"),
                  !installName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw BridgeError("The appmanifest installation folder is unsafe.")
            }
            let common = apps.appendingPathComponent("common", isDirectory: true).standardizedFileURL
            let candidate = common.appendingPathComponent(installName, isDirectory: true).standardizedFileURL
            let resolvedCommon = common.resolvingSymlinksInPath()
            let resolvedCandidate = candidate.resolvingSymlinksInPath()
            guard resolvedCandidate.path.hasPrefix(resolvedCommon.path + "/") else {
                throw BridgeError("The installation folder resolves outside this Steam library.")
            }
            directory = candidate
        }
        let fullyInstalled: UInt64 = 4
        let updateRequired: UInt64 = 2
        let filesMissing: UInt64 = 32
        let filesCorrupt: UInt64 = 128
        let uninstalling: UInt64 = 2048
        if flags & (filesMissing | filesCorrupt | uninstalling) != 0 {
            return GameInstallation(state: .unavailable, directory: directory?.path,
                reason: "Steam metadata reports missing or damaged files, or an uninstall in progress. Verify or repair the installation in Steam when testing is permitted.")
        }
        // New client flags must not silently turn into a confirmed installation.
        let knownFlags: UInt64 = (1 << 22) - 1
        if flags & ~knownFlags != 0 || flags & (1 | fullyInstalled) == (1 | fullyInstalled) {
            return GameInstallation(state: .unknown, directory: directory?.path,
                reason: "Steam metadata contains unknown or conflicting installation flags. Confirm its state in Steam when testing is permitted.")
        }
        // Valve's app-state flags combine: preserve bit semantics when installed is also set.
        let activeTransfer: UInt64 = 256 | 512 | 1024 | 32768 | 65536 | 131072 | 262144 | 524288 | 1048576 | 2097152
        let busy = flags & (updateRequired | activeTransfer) != 0
        if busy {
            let updating = flags & (fullyInstalled | updateRequired) != 0
            return GameInstallation(state: updating ? .updating : .installing, directory: directory?.path,
                reason: updating ? "Steam metadata reports a pending or active update." : "Steam metadata reports a pending or active installation.")
        }
        if flags & fullyInstalled != 0 {
            guard let directory, readableDirectory(directory) else {
                return GameInstallation(state: .unavailable, directory: directory?.path,
                    reason: "Steam metadata records an installation, but its game directory is missing or unreadable.")
            }
            return GameInstallation(state: .installed, directory: directory.path,
                reason: "Steam metadata and the game directory are present. File completeness and gameplay have not been verified.")
        }
        if flags & 1 != 0 {
            return GameInstallation(state: .notInstalled, directory: directory?.path,
                reason: "Steam metadata reports this game is uninstalled.")
        }
        return GameInstallation(state: .unknown, directory: directory?.path,
            reason: "The appmanifest has no recognized completed or active installation state.")
    }

    private static func steamAppsDirectory(_ root: URL) -> URL {
        root.lastPathComponent.lowercased() == "steamapps" ? root : root.appendingPathComponent("steamapps", isDirectory: true)
    }

    private static func mappedLibraryPath(_ path: String, driveMappings: [String: URL]) -> URL? {
        if (path as NSString).isAbsolutePath {
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let characters = Array(normalized)
        guard characters.count >= 3, characters[1] == ":", characters[2] == "/" else { return nil }
        let drive = String(characters[0]).lowercased()
        guard drive.utf8.count == 1, drive.utf8.allSatisfy({ (97...122).contains($0) }),
              let mapping = driveMappings.first(where: { $0.key.lowercased() == drive })?.value,
              mapping.isFileURL else { return nil }
        let components = String(characters.dropFirst(3)).split(separator: "/", omittingEmptySubsequences: true)
        guard components.allSatisfy({ $0 != "." && $0 != ".." }) else { return nil }
        guard let root = physicalDirectory(mapping.standardizedFileURL) else { return nil }
        return physicalDirectory(root, appending: components.map(String.init), confinedTo: root.path)
    }

    /// Resolve every existing ancestor before accepting a missing suffix. Foundation's
    /// whole-path resolution can leave ancestor symlinks unresolved when a leaf is absent.
    private static func physicalDirectory(_ url: URL, appending components: [String]? = nil,
                                          confinedTo anchor: String? = nil) -> URL? {
        var current = components == nil ? "/" : url.path
        let names = components ?? url.pathComponents.filter { $0 != "/" }
        let boundary = anchor.map { $0 == "/" ? "/" : $0 + "/" }
        for (index, name) in names.enumerated() {
            let candidate = current == "/" ? "/" + name : current + "/" + name
            var attributes = stat()
            if lstat(candidate, &attributes) == 0 {
                // lstat detects dangling or cyclic links, which fileExists would hide.
                guard let pointer = realpath(candidate, nil) else { return nil }
                let resolved = String(cString: pointer)
                free(pointer)
                var target = stat()
                guard stat(resolved, &target) == 0, (target.st_mode & S_IFMT) == S_IFDIR else { return nil }
                if let anchor, let boundary {
                    guard resolved == anchor || resolved.hasPrefix(boundary) else { return nil }
                }
                current = resolved
            } else {
                guard errno == ENOENT else { return nil }
                // An ordinary missing component has no existing descendants to inspect.
                // Windows components were already checked for traversal above.
                let remainder = names.dropFirst(index).joined(separator: "/")
                let missing = current == "/" ? "/" + remainder : current + "/" + remainder
                return URL(fileURLWithPath: missing, isDirectory: true)
            }
        }
        return URL(fileURLWithPath: current, isDirectory: true)
    }

    private static func readableDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue && FileManager.default.isReadableFile(atPath: url.path)
    }

    /// Summarize common Steam first-run requests without interpreting script
    /// commands, following includes, exporting registry values or trusting paths.
    static func firstRunSummary(in folder: URL) -> String? {
        let file = folder.appendingPathComponent("installscript.vdf")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            let data = try EngineProviderManifest.boundedData(at: file, maxBytes: 1_048_576)
            guard let text = String(data: data, encoding: .utf8) else { throw BridgeError("Invalid script encoding.") }
            var reader = KeyValuesParser(text)
            guard let script = try reader.parse().object("InstallScript") else { throw BridgeError("Unknown script layout.") }
            var requests = Set<String>()
            for (key, value) in script.entries {
                if key.lowercased() == "registry" { requests.insert("registry settings") }
                if key.lowercased() == "run process", case .object(let entries) = value {
                    for (title, child) in entries.entries {
                        var labels = [title.lowercased()]
                        if case .object(let details) = child {
                            for (name, field) in details.entries where name.lowercased().hasPrefix("process ") {
                                if case .string(let path) = field { labels.append(path.lowercased()) }
                            }
                        }
                        if labels.contains(where: { $0.contains("dxsetup") || $0.contains("directx") }) {
                            requests.insert("DirectX")
                        } else if labels.contains(where: { $0.contains("vcredist") || $0.contains("vc_redist") }) {
                            requests.insert("Visual C++")
                        } else { requests.insert("publisher setup") }
                    }
                }
            }
            return requests.isEmpty ? "Steam first-run script detected." :
                "Steam handles first-run setup for " + requests.sorted().joined(separator: ", ") + "."
        } catch {
            return "An unrecognized first-run script will be left to Steam."
        }
    }

    private static func readKeyValues(_ url: URL) throws -> KeyValuesObject {
        let metadataDirectory = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        let metadataPath = url.resolvingSymlinksInPath().path
        guard metadataPath.hasPrefix(metadataDirectory + "/") else {
            throw BridgeError("Steam installation metadata resolves outside the selected library.")
        }
        let source = url.resolvingSymlinksInPath()
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw BridgeError("Steam installation metadata must be a regular file.")
        }
        let limit = 1_048_576
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(65_536, limit - data.count + 1)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else {
                throw BridgeError("Steam installation metadata exceeds the 1 MB inspection limit.")
            }
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw BridgeError("Steam installation metadata is not valid UTF-8.")
        }
        var parser = KeyValuesParser(text)
        return try parser.parse()
    }
}

private indirect enum KeyValuesValue {
    case string(String), object(KeyValuesObject)
}

private struct KeyValuesObject {
    let entries: [(String, KeyValuesValue)]

    func string(_ key: String) throws -> String? {
        guard let value = try value(key) else { return nil }
        guard case .string(let string) = value else { throw BridgeError("Expected a string for \(key).") }
        return string
    }

    func object(_ key: String) throws -> KeyValuesObject? {
        guard let value = try value(key) else { return nil }
        guard case .object(let object) = value else { throw BridgeError("Expected a section for \(key).") }
        return object
    }

    private func value(_ key: String) throws -> KeyValuesValue? {
        let matches = entries.filter { $0.0.caseInsensitiveCompare(key) == .orderedSame }
        guard matches.count <= 1 else { throw BridgeError("Steam installation metadata contains duplicate \(key) fields.") }
        return matches.first?.1
    }
}

/// A bounded KeyValues reader. It deliberately does not interpret commands, includes or conditions.
private struct KeyValuesParser {
    private enum Token {
        case text(String), open, close
    }

    private let characters: [Character]
    private var index = 0
    private var tokens = 0

    init(_ text: String) { characters = Array(text) }

    mutating func parse() throws -> KeyValuesObject {
        let object = try parseObject(depth: 0, requiresEnd: false)
        return object
    }

    private mutating func parseObject(depth: Int, requiresEnd: Bool) throws -> KeyValuesObject {
        guard depth <= 32 else { throw BridgeError("Steam installation metadata nesting is too deep.") }
        var entries = [(String, KeyValuesValue)]()
        while let token = try nextToken() {
            if case .close = token {
                guard requiresEnd else { throw BridgeError("Unexpected closing brace in Steam installation metadata.") }
                return KeyValuesObject(entries: entries)
            }
            guard case .text(let key) = token, let value = try nextToken() else {
                throw BridgeError("A Steam installation metadata field has no value.")
            }
            switch value {
            case .open:
                entries.append((key, .object(try parseObject(depth: depth + 1, requiresEnd: true))))
            case .text(let string):
                entries.append((key, .string(string)))
            case .close:
                throw BridgeError("A Steam installation metadata field has no value.")
            }
        }
        guard !requiresEnd else { throw BridgeError("A Steam installation metadata section is incomplete.") }
        return KeyValuesObject(entries: entries)
    }

    private mutating func nextToken() throws -> Token? {
        while index < characters.count {
            if characters[index].isWhitespace || (index == 0 && characters[index] == "\u{feff}") { index += 1; continue }
            if characters[index] == "/", index + 1 < characters.count, characters[index + 1] == "/" {
                while index < characters.count, characters[index] != "\n" { index += 1 }
                continue
            }
            break
        }
        guard index < characters.count else { return nil }
        tokens += 1
        guard tokens <= 32_768 else { throw BridgeError("Steam installation metadata has too many fields.") }
        let first = characters[index]
        index += 1
        if first == "{" { return .open }
        if first == "}" { return .close }
        if first == "\"" {
            var result = ""
            while index < characters.count {
                let character = characters[index]
                index += 1
                if character == "\"" { return .text(result) }
                if character == "\\", index < characters.count,
                   characters[index] == "\\" || characters[index] == "\"" {
                    result.append(characters[index]); index += 1
                } else { result.append(character) }
            }
            throw BridgeError("A quoted Steam installation metadata value is incomplete.")
        }
        var result = String(first)
        while index < characters.count, !characters[index].isWhitespace,
              characters[index] != "{", characters[index] != "}" {
            result.append(characters[index]); index += 1
        }
        return .text(result)
    }
}

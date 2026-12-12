import Darwin
import Foundation

/// Steam supplies all Windows binaries, installation receipts and updates.
public enum PoE2Setup {
    /// Logical sizes of the cloned files. Steam determines the actual download.
    public struct PreparedAssets: Equatable, Sendable {
        public let files: Int
        public let bytes: Int64
    }
    public static let profile = GameCatalog.entry(steamID: "2694490")!.profile
    static let folder = "Path of Exile 2"
    static let manifest = "appmanifest_2694490.acf"

    public static func macGame(in library: URL) -> URL? {
        let roots = (try? GameInstallationDiscovery.discoverLibraryRoots(selectedRoot: library)) ?? [library]
        for root in roots {
            let state = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [root])
            guard state.isInstalled, let path = state.directory else { continue }
            let game = URL(fileURLWithPath: path, isDirectory: true)
            if game.lastPathComponent == folder, isDirectory(game.appendingPathComponent("PathOfExileClient.app")),
               isDirectory(game.appendingPathComponent("Bundles2")) { return game }
        }
        return nil
    }

    public static func windowsInstallation(roots: [URL]) -> GameInstallation {
        var pending: GameInstallation?
        for root in roots {
            let apps = root.lastPathComponent.lowercased() == "steamapps" ? root : root.appendingPathComponent("steamapps")
            var info = stat()
            if lstat(apps.appendingPathComponent(manifest).path, &info) != 0 && errno == ENOENT { continue }
            let state = GameInstallationDiscovery.inspect(profile: profile, libraryRoots: [root])
            if let path = state.directory {
                let directory = URL(fileURLWithPath: path)
                if isDirectory(directory.appendingPathComponent("PathOfExileClient.app")) { continue }
                if state.isInstalled {
                    if ["PathOfExileSteam.exe", "PathOfExile_x64Steam.exe", "PathOfExileSteam_x64.exe"].contains(where: {
                        (try? WindowsExecutable.inspect(directory.appendingPathComponent($0)))?.architecture == .x64
                    }) { return state }
                    pending = GameInstallation(state: .unavailable, directory: path,
                        reason: "The Windows game executable is missing. Verify the files in Windows Steam.")
                    continue
                }
            }
            if state.state != .notInstalled { pending = state }
        }
        return pending ?? GameInstallation(state: .notInstalled, reason: "Install the Windows version through Steam.")
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// Only inspect the current Wine user's local game configuration. Wine
    /// sometimes maps Documents to the Mac account. Never follow that link.
    static func windowsRenderer(in prefix: URL) -> GameRenderer? {
        let user = NSUserName()
        guard !user.isEmpty, user != ".", user != "..", !user.contains("/"), isDirectory(prefix) else { return nil }
        var directory = prefix
        for part in ["drive_c", "users", user, "Documents", "My Games", folder] {
            directory = directory.appendingPathComponent(part)
            guard isDirectory(directory) else { return nil }
        }
        let file = directory.appendingPathComponent("poe2_production_Config.ini")
        guard let bytes = try? EngineProviderManifest.boundedData(at: file, maxBytes: 256 * 1024),
              let text = String(data: bytes, encoding: .utf8), !text.contains("\0") else { return nil }
        var display = false
        var renderer: GameRenderer?
        for raw in text.drop(while: { $0 == "\u{feff}" }).split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces).lowercased()
            if line.hasPrefix("[") { display = line == "[display]"; continue }
            guard display, let split = line.firstIndex(of: "="),
                  line[..<split].trimmingCharacters(in: .whitespaces) == "renderer_type" else { continue }
            guard renderer == nil else { return nil }
            switch line[line.index(after: split)...].trimmingCharacters(in: .whitespaces) {
            case "directx11": renderer = .dx11
            case "directx12": renderer = .dx12
            case "vulkan": renderer = .vulkan
            default: return nil
            }
        }
        return renderer
    }

    public static func hasSharedData(steamApps: URL) -> Bool {
        isDirectory(steamApps.appendingPathComponent("common/\(folder)/Bundles2"))
    }

    static func checkDestination(_ apps: URL) throws {
        for path in [manifest, "downloading/2694490", "common/\(folder)"] {
            var info = stat()
            guard lstat(apps.appendingPathComponent(path).path, &info) != 0, errno == ENOENT else {
                throw BridgeError("Windows Steam already has game files or a download. Resume or verify it in Steam. Existing files were left intact.")
            }
        }
    }

    @discardableResult
    public static func prepare(paths: BridgePaths, source: URL,
                               progress: @escaping @Sendable (Int) -> Void) throws -> PreparedAssets {
        let steam = paths.steam.deletingLastPathComponent()
        let apps = steam.appendingPathComponent("steamapps")
        guard paths.steamInstalled, paths.prefixReady, paths.prefixOverride == nil,
              let provider = paths.providerManifest?.id, ExperimentalEngine.choices.contains(provider),
              try EngineProvider.canonicalPlannedPath(apps.appendingPathComponent("common")) ==
                  EngineProvider.canonicalPath(paths.root) + "/prefixes/\(provider)/drive_c/Program Files (x86)/Steam/steamapps/common" else {
            throw BridgeError("Set up Windows Steam in this engine’s default environment first.")
        }
        let roots = try GameInstallationDiscovery.discoverLibraryRoots(selectedRoot: apps,
            driveMappings: ["c": paths.prefix.appendingPathComponent("drive_c"), "z": URL(fileURLWithPath: "/")])
        guard windowsInstallation(roots: roots).state == .notInstalled else {
            throw BridgeError("A Windows Steam installation or download already exists. Resume it in Steam.")
        }
        return try stage(source: source, apps: apps, progress: progress)
    }

    /// Use copy-on-write clones only. No hard links, overwrites or full-size fallback copies.
    @discardableResult
    static func stage(source: URL, apps: URL, progress: (Int) -> Void) throws -> PreparedAssets {
        let fm = FileManager.default
        let library = source.deletingLastPathComponent().deletingLastPathComponent()
        guard macGame(in: library)?.standardizedFileURL.path == source.standardizedFileURL.path,
              library.resolvingSymlinksInPath().path != apps.resolvingSymlinksInPath().path else {
            throw BridgeError("Finish updating Path of Exile 2 in Mac Steam, then refresh the library.")
        }
        let macReceipt = library.appendingPathComponent(manifest)
        let snapshot = try EngineProviderManifest.boundedData(at: macReceipt, maxBytes: 2_000_000)
        try checkDestination(apps)
        let common = apps.appendingPathComponent("common")
        try fm.createDirectory(at: common, withIntermediateDirectories: true)
        guard isDirectory(apps), isDirectory(common) else { throw BridgeError("Steam folders must be real directories.") }
        let staging = common.appendingPathComponent(".poe2-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        var count = 0
        var bytes: Int64 = 0
        var hasBundle = false
        func copyAssets(_ from: URL, _ to: URL, suffixes: [String], depth: Int) throws {
            guard depth <= 32, isDirectory(from) else { throw BridgeError("Unexpected game data directory.") }
            try fm.createDirectory(at: to, withIntermediateDirectories: false)
            for entry in try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil) {
                try Task.checkCancellation()
                // Steam depot 2694493 also uses the common .bundle.bin suffix.
                // Windows gets its own shaders from depot 2694492.
                let name = entry.lastPathComponent.lowercased()
                if name == "shadersmetal" || name.hasPrefix("shadercachemetal.") { continue }
                let target = to.appendingPathComponent(entry.lastPathComponent)
                var info = stat()
                guard lstat(entry.path, &info) == 0 else { throw BridgeError("Mac Steam changed the game files. Finish updates and retry.") }
                if info.st_mode & S_IFMT == S_IFDIR {
                    try copyAssets(entry, target, suffixes: suffixes, depth: depth + 1)
                } else if info.st_mode & S_IFMT == S_IFREG && suffixes.contains(where: entry.lastPathComponent.hasSuffix) {
                    guard clonefile(entry.path, target.path, UInt32(CLONE_NOFOLLOW)) == 0 else {
                        throw BridgeError("Couldn’t clone game files. Both libraries need the same APFS volume and available space. You can install normally in Windows Steam.")
                    }
                    let clone = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    guard clone.isRegularFile == true, clone.isSymbolicLink != true, let size = clone.fileSize,
                          size >= 0, Int64(size) == info.st_size, Int64(size) <= Int64.max - bytes else {
                        throw BridgeError("A Mac game file changed while cloning. Close Steam and retry.")
                    }
                    if entry.lastPathComponent.hasSuffix(".bundle.bin") { hasBundle = true }
                    count += 1
                    bytes += Int64(size)
                    if count % 250 == 0 { progress(count) }
                }
            }
        }
        try copyAssets(source.appendingPathComponent("Bundles2"), staging.appendingPathComponent("Bundles2"),
                       suffixes: [".bundle.bin", "_.index.bin", ".index.dbg"], depth: 0)
        guard hasBundle else { throw BridgeError("No shared Path of Exile 2 bundles found.") }
        let videos = source.appendingPathComponent("Art/Videos")
        if isDirectory(source.appendingPathComponent("Art")), isDirectory(videos) {
            try fm.createDirectory(at: staging.appendingPathComponent("Art"), withIntermediateDirectories: false)
            try copyAssets(videos, staging.appendingPathComponent("Art/Videos"), suffixes: [".bk2"], depth: 0)
        }
        try Task.checkCancellation()
        guard try EngineProviderManifest.boundedData(at: macReceipt, maxBytes: 2_000_000) == snapshot else {
            throw BridgeError("Mac Steam updated the game while cloning. Wait until it finishes, then retry.")
        }
        try checkDestination(apps)
        guard renamex_np(staging.path, common.appendingPathComponent(folder).path, UInt32(RENAME_EXCL)) == 0 else {
            throw BridgeError("Couldn’t place the shared files. Check available space and resume any existing installation in Steam.")
        }
        return PreparedAssets(files: count, bytes: bytes)
    }
}

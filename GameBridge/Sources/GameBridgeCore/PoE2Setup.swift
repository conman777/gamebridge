import Darwin
import Foundation

/// Steam supplies all Windows binaries, installation receipts and updates.
public enum PoE2Setup {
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
                    if ["PathOfExileSteam.exe", "PathOfExile_x64Steam.exe"].contains(where: {
                        (try? SteamInstallerPlan.validateExecutable(at: directory.appendingPathComponent($0))) != nil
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

    public static func prepare(paths: BridgePaths, source: URL,
                               progress: @escaping @Sendable (Int) -> Void) throws {
        let steam = paths.steam.deletingLastPathComponent()
        let apps = steam.appendingPathComponent("steamapps")
        guard paths.steamInstalled, paths.prefixReady, paths.prefixOverride == nil,
              paths.providerManifest?.id == "native-wine-fex-dxmt",
              try EngineProvider.canonicalPlannedPath(apps.appendingPathComponent("common")) ==
                  EngineProvider.canonicalPath(paths.root) + "/prefixes/native-wine-fex-dxmt/drive_c/Program Files (x86)/Steam/steamapps/common" else {
            throw BridgeError("Set up Windows Steam in the original alpha’s default environment first.")
        }
        try stage(source: source, apps: apps, progress: progress)
    }

    /// Use copy-on-write clones only. No hard links, overwrites or full-size fallback copies.
    static func stage(source: URL, apps: URL, progress: (Int) -> Void) throws {
        let fm = FileManager.default
        let library = source.deletingLastPathComponent().deletingLastPathComponent()
        guard macGame(in: library)?.standardizedFileURL.path == source.standardizedFileURL.path,
              library.resolvingSymlinksInPath().path != apps.resolvingSymlinksInPath().path else {
            throw BridgeError("Finish updating Path of Exile 2 in Mac Steam, then refresh the library.")
        }
        try checkDestination(apps)
        let common = apps.appendingPathComponent("common")
        try fm.createDirectory(at: common, withIntermediateDirectories: true)
        guard isDirectory(apps), isDirectory(common) else { throw BridgeError("Steam folders must be real directories.") }
        let staging = common.appendingPathComponent(".poe2-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        var count = 0
        func copyAssets(_ from: URL, _ to: URL, suffixes: [String], depth: Int) throws {
            guard depth <= 32, isDirectory(from) else { throw BridgeError("Unexpected game data directory.") }
            try fm.createDirectory(at: to, withIntermediateDirectories: false)
            for entry in try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil) {
                try Task.checkCancellation()
                let target = to.appendingPathComponent(entry.lastPathComponent)
                var info = stat()
                guard lstat(entry.path, &info) == 0 else { throw BridgeError("Mac Steam changed the game files. Finish updates and retry.") }
                if info.st_mode & S_IFMT == S_IFDIR {
                    try copyAssets(entry, target, suffixes: suffixes, depth: depth + 1)
                } else if info.st_mode & S_IFMT == S_IFREG && suffixes.contains(where: entry.lastPathComponent.hasSuffix) {
                    guard clonefile(entry.path, target.path, UInt32(CLONE_NOFOLLOW)) == 0 else {
                        throw BridgeError("Couldn’t clone game files. Both libraries need the same APFS volume and available space. You can install normally in Windows Steam.")
                    }
                    count += 1
                    if count % 250 == 0 { progress(count) }
                }
            }
        }
        try copyAssets(source.appendingPathComponent("Bundles2"), staging.appendingPathComponent("Bundles2"),
                       suffixes: [".bundle.bin", "_.index.bin", ".index.dbg"], depth: 0)
        guard count > 0 else { throw BridgeError("No shared Path of Exile 2 bundles found.") }
        let videos = source.appendingPathComponent("Art/Videos")
        if isDirectory(source.appendingPathComponent("Art")), isDirectory(videos) {
            try fm.createDirectory(at: staging.appendingPathComponent("Art"), withIntermediateDirectories: false)
            try copyAssets(videos, staging.appendingPathComponent("Art/Videos"), suffixes: [".bk2"], depth: 0)
        }
        try Task.checkCancellation()
        try checkDestination(apps)
        guard renamex_np(staging.path, common.appendingPathComponent(folder).path, UInt32(RENAME_EXCL)) == 0 else {
            throw BridgeError("Couldn’t place the shared files. Check available space and resume any existing installation in Steam.")
        }
    }
}

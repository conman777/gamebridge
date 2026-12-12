import Foundation
import Darwin

extension SteamWin64Manifest {
    /// Download and inspect Valve's client in a *new* temporary folder.
    /// This step never publishes or launches an executable, even on success.
    static func stageClient(in staging: URL, cacheDir: URL,
                            progress: @escaping @Sendable (RuntimeInstallProgress) -> Void) async throws -> Self {
        let fm = FileManager.default
        let values = try staging.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true,
              try fm.contentsOfDirectory(atPath: staging.path).isEmpty else {
            throw BridgeError("Steam needs a new empty folder to prepare its Windows client.")
        }
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let manifestFile = cacheDir.appendingPathComponent("steam_client_win64")
        progress(.init(phase: "Fetching official 64-bit Steam manifest"))
        try await Download.fetch(SteamWin64Manifest.manifestURL, to: manifestFile, allowedHostSuffixes: ["steamstatic.com"])
        let manifestData = try EngineProviderManifest.boundedData(at: manifestFile, maxBytes: 2_000_000)
        let manifest = try SteamWin64Manifest.parse(String(decoding: manifestData, as: UTF8.self))
        let totalBytes = manifest.packages.reduce(Int64(0)) { $0 + $1.size }
        var completedBytes: Int64 = 0
        var downloadedArchives: [(SteamWin64Manifest.Package, URL)] = []

        for (index, pkg) in manifest.packages.enumerated() {
            try Task.checkCancellation()
            let destination = cacheDir.appendingPathComponent(pkg.file)
            let baseCompleted = completedBytes
            let phase = "Downloading Steam (\(index + 1)/\(manifest.packages.count))"
            do {
                try await Download.fetch(pkg.url, to: destination, expectedHash: pkg.sha256, allowedHostSuffixes: ["steamstatic.com"]) { update in
                    let current = baseCompleted + (update.completedBytes ?? 0)
                    progress(.init(phase: phase, completedBytes: min(current, totalBytes), totalBytes: totalBytes))
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                throw BridgeError("Steam package \(index + 1) of \(manifest.packages.count) could not be downloaded. \(error.localizedDescription) Retry to reuse verified packages.")
            }
            completedBytes += pkg.size
            progress(.init(phase: phase, completedBytes: completedBytes, totalBytes: totalBytes))
            downloadedArchives.append((pkg, destination))
        }

        for (index, (package, archive)) in downloadedArchives.enumerated() {
            try Task.checkCancellation()
            progress(.init(phase: "Extracting Steam (\(index + 1)/\(downloadedArchives.count))",
                           completedBytes: Int64(index), totalBytes: Int64(downloadedArchives.count)))
            guard try Download.sha256(archive, maxBytes: package.size) == package.sha256 else {
                throw BridgeError("A Steam package changed before extraction. Retry the installation.")
            }
            try SteamWin64Manifest.validateAndExtractZip(archive, to: staging)
        }

        let packageDir = staging.appendingPathComponent("package", isDirectory: true)
        try fm.createDirectory(at: packageDir, withIntermediateDirectories: true)
        try manifestData.write(to: packageDir.appendingPathComponent("steam_client_win64.manifest"), options: .atomic)

        let stagedSteamExe = staging.appendingPathComponent("steam.exe")
        try SteamInstallerPlan.validateExecutable(at: stagedSteamExe)
        guard try WindowsExecutable.inspect(stagedSteamExe).architecture == .x64 else {
            throw BridgeError("Valve’s Windows client did not supply a 64-bit steam.exe.")
        }
        return manifest
    }

    /// Use the ZIP reader in macOS bsdtar. The Python command in /usr/bin
    /// needs developer tools on a clean Mac. Valve prepends a 20-byte header
    /// to its ZIPs, so pass a seekable file and let libarchive find the directory.
    public static func validateAndExtractZip(_ archive: URL, to destination: URL) throws {
        let tar = "/usr/bin/tar"
        let input = try archive.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        let root = try destination.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard input.isRegularFile == true, input.isSymbolicLink != true,
              root.isDirectory == true, root.isSymbolicLink != true else {
            throw BridgeError("Steam needs a regular archive and a private staging directory.")
        }
        let handle = try FileHandle(forReadingFrom: archive)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 24) ?? Data()
        let signature: [UInt8] = [0x50, 0x4b, 0x03, 0x04]
        guard header.starts(with: signature) || header.dropFirst(20).starts(with: signature) else {
            throw BridgeError("The downloaded Steam package is not a supported ZIP.")
        }

        let paths = try ProcessRunner.capture(tar, ["-tf", archive.path], timeout: 60,
                                               maxBytes: 16_000_000).split(separator: "\n")
        let details = try ProcessRunner.capture(tar, ["-tvf", archive.path], timeout: 60,
                                                 maxBytes: 32_000_000).split(separator: "\n")
        guard !paths.isEmpty, paths.count <= 100_000, paths.count == details.count else {
            throw BridgeError("The Steam ZIP listing is incomplete or unsupported.")
        }
        var directories = Set<String>()
        var files = Set<String>()
        for (listed, detail) in zip(paths, details) {
            try Task.checkCancellation()
            guard detail.first == "-" || detail.first == "d" else {
                throw BridgeError("The Steam ZIP contains a link or a special file.")
            }
            // bsdtar escapes literal backslashes in its listing. Mixed DOS
            // and POSIX separators must produce the same paths when extracted.
            var path = listed.replacingOccurrences(of: "\\\\", with: "/")
            if path.hasSuffix("/") { path.removeLast() }
            try EngineProviderManifest.validateRelativePath(path)
            let parts = path.split(separator: "/")
            guard parts.count <= 64 else { throw BridgeError("A Steam package path is too deep.") }
            var current = destination
            for (index, part) in parts.enumerated() {
                current.appendPathComponent(String(part))
                let directory = index < parts.count - 1 || detail.first == "d"
                let key = current.path
                if directory && directories.contains(key) { continue }
                guard !files.contains(key), directory || !directories.contains(key) else {
                    throw BridgeError("The Steam ZIP contains conflicting entries.")
                }
                var info = stat()
                if lstat(key, &info) == 0 {
                    guard directory ? (info.st_mode & S_IFMT == S_IFDIR)
                            : (info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1) else {
                        throw BridgeError("A Steam package path is redirected or already in use.")
                    }
                } else if errno != ENOENT {
                    throw BridgeError("A Steam staging path cannot be checked.")
                }
                if directory { directories.insert(key) } else { files.insert(key) }
            }
        }
        guard !files.isEmpty else { throw BridgeError("The Steam package contains no files.") }
        _ = try ProcessRunner.capture(tar, ["-xf", archive.path, "-C", destination.path, "-s", #",\\,/,g"#,
            "--no-same-owner", "--no-same-permissions", "--no-mac-metadata", "--no-xattrs", "--no-acls",
            "--no-fflags"], timeout: 120)
        for file in files {
            var info = stat()
            guard lstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                throw BridgeError("The Steam ZIP did not produce the expected files.")
            }
        }
    }
}

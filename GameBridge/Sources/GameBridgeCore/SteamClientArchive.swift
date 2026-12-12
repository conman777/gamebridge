import Foundation
import Darwin

extension SteamWin64Manifest {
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

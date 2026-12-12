import Foundation
import CryptoKit
import Darwin

public struct RuntimeInstallProgress: Sendable {
    public let phase: String
    public let completedBytes: Int64?
    public let totalBytes: Int64?
    public var fraction: Double? {
        guard let completedBytes, let totalBytes, totalBytes > 0 else { return nil }
        return min(1, Double(completedBytes) / Double(totalBytes))
    }
    public init(phase: String, completedBytes: Int64? = nil, totalBytes: Int64? = nil) {
        self.phase = phase; self.completedBytes = completedBytes; self.totalBytes = totalBytes
    }
}

public struct RuntimeArchiveSpec: Sendable {
    public let archiveURL: URL
    public let sha256: String
    public let manifest: EngineProviderManifest?
    public let issuedAt: Date?
    /// Only built-in, checksum-pinned Wine archives can omit a signed manifest.
    public init(archiveURL: URL, sha256: String, manifest: EngineProviderManifest, issuedAt: Date? = nil) throws {
        guard archiveURL.scheme == "https", archiveURL.host != nil, archiveURL.user == nil, archiveURL.password == nil,
              EngineProviderManifest.validSHA256(sha256) else {
            throw BridgeError("The runtime archive requires an HTTPS URL and SHA-256 identity.")
        }
        _ = try manifest.validated()
        self.archiveURL = archiveURL; self.sha256 = sha256; self.manifest = manifest; self.issuedAt = issuedAt
    }
    private init(pinned url: URL, hash: String) {
        archiveURL = url; sha256 = hash; manifest = nil; issuedAt = nil
    }
    public static let standalone = RuntimeArchiveSpec(pinned: RuntimeSpec.archiveURL, hash: RuntimeSpec.sha256)
    // Matches the exact upstream version used to rebuild the DXMT window driver.
    static let rosetta = RuntimeArchiveSpec(
        pinned: URL(string: "https://github.com/Gcenx/macOS_Wine_builds/releases/download/11.18/wine-staging-11.18-macos-x64.tar.xz")!,
        hash: "b63704b91af269bc026a87f12bd297c4a50caaf570c322e600b6621ef918f127")
    var wineVersion: String { sha256 == Self.rosetta.sha256 ? "11.18" : "11.17" }
}

/// Signed metadata is authenticated against explicitly configured public keys.
/// The application ships no private signing key and never trusts a key in a feed.
public enum RuntimeUpdate {
    private struct Envelope: Decodable { let payload: String; let signature: String; let keyID: String }
    private struct Payload: Decodable {
        let schemaVersion: Int
        let issuedAt: String
        let expiresAt: String
        let provider: EngineProviderManifest
        let archiveURL: String
        let archiveSHA256: String
    }
    public static func verify(_ data: Data, trustedPublicKeys: [Data], now: Date = Date()) throws -> RuntimeArchiveSpec {
        guard data.count <= 48_000_000 else { throw BridgeError("The update metadata is too large.") }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard EngineProviderManifest.validSHA256(envelope.keyID),
              let payload = Data(base64Encoded: envelope.payload), payload.count <= 32_000_000,
              let signature = Data(base64Encoded: envelope.signature), signature.count == 64 else {
            throw BridgeError("The runtime update envelope is malformed.")
        }
        var authenticated = false
        for raw in trustedPublicKeys where raw.count == 32 {
            let keyID = SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined()
            if keyID == envelope.keyID, let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
               key.isValidSignature(signature, for: payload) { authenticated = true; break }
        }
        guard authenticated else { throw BridgeError("The runtime update is not signed by a trusted publisher.") }
        let values = try JSONDecoder().decode(Payload.self, from: payload)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        func date(_ value: String) -> Date? {
            if let result = formatter.date(from: value) { return result }
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            defer { formatter.formatOptions = [.withInternetDateTime] }
            return formatter.date(from: value)
        }
        guard values.schemaVersion == 1, let issued = date(values.issuedAt), let expires = date(values.expiresAt),
              issued <= now.addingTimeInterval(300), expires > issued, expires > now,
              let archive = URL(string: values.archiveURL) else {
            throw BridgeError("The runtime update is expired, premature, or unsupported.")
        }
        return try RuntimeArchiveSpec(archiveURL: archive, sha256: values.archiveSHA256, manifest: values.provider, issuedAt: issued)
    }
}

/// Stages and verifies a complete provider before changing the selected runtime.
/// Extraction runs only the system archive utility; it never starts Wine.
public struct RuntimeInstaller {
    public let destination: URL
    public let downloads: URL
    public let logs: URL
    public var previous: URL { destination.deletingLastPathComponent().appendingPathComponent(destination.lastPathComponent + ".previous") }
    public init(destination: URL, downloads: URL, logs: URL) {
        self.destination = destination.standardizedFileURL
        self.downloads = downloads.standardizedFileURL; self.logs = logs.standardizedFileURL
    }

    @discardableResult
    public func install(_ spec: RuntimeArchiveSpec = .standalone, repair: Bool = false,
                        progress: @escaping @Sendable (RuntimeInstallProgress) -> Void = { _ in }) async throws -> EngineProviderManifest {
        try validateDestination()
        let fm = FileManager.default
        for directory in [destination.deletingLastPathComponent(), downloads, logs] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let lock = try RuntimeInstallLock(destination: destination)
        defer { lock.release() }
        try recoverInterruptedReplacement()
        try Task.checkCancellation()
        let selected = EngineProvider(root: destination).inspect().manifest
        let requestedID = spec.manifest?.id ?? "wine-staging-" + spec.wineVersion
        if let selected, selected.id != requestedID {
            throw BridgeError("This package belongs to \(requestedID), but the selected provider is \(selected.id). Install a different provider in its own directory.")
        }
        try validateUpdateChronology(spec)
        // Remember the newest authenticated publisher metadata before promotion.
        // A failed receipt write leaves the active runtime untouched. This is a
        // replay watermark, independent of whether that download later succeeds.
        try saveUpdateReceipt(spec)
        if !repair, fm.fileExists(atPath: destination.path) {
            let inspection = EngineProvider(root: destination).inspect()
            if let manifest = inspection.manifest,
               (spec.manifest.map { $0 == manifest } ?? (manifest.id == requestedID && manifest.version == spec.wineVersion)),
               inspection.state == .ready || inspection.state == .incompatible {
                progress(.init(phase: "Runtime files already verified"))
                return manifest
            }
        }
        let archive = downloads.appendingPathComponent("runtime-\(spec.sha256).tar.xz")
        progress(.init(phase: "Downloading runtime"))
        var attempt = 0
        while true {
            do {
                try await Download.fetch(spec.archiveURL, to: archive, expectedHash: spec.sha256, progress: progress)
                break
            } catch is CancellationError { throw CancellationError() }
            catch {
                attempt += 1
                guard attempt < 3 else { throw error }
                progress(.init(phase: "Retrying download (\(attempt + 1)/3)"))
                try await Task.sleep(nanoseconds: UInt64(attempt) * 500_000_000)
            }
        }
        try Task.checkCancellation()
        guard try Download.sha256(archive) == spec.sha256 else { throw BridgeError("The cached runtime archive failed its checksum.") }
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".runtime-stage-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        progress(.init(phase: "Checking archive paths"))
        try preflightArchive(archive, allowPinnedFileLinks: spec.manifest == nil)
        progress(.init(phase: "Extracting runtime"))
        let output = logs.appendingPathComponent("runtime-extract-\(UUID().uuidString).log")
        _ = try await ProcessRunner.run(CommandPlan(executable: URL(fileURLWithPath: "/usr/bin/tar"),
                                                  arguments: ["-xf", archive.path, "-C", staging.path, "--no-same-owner"],
                                                  environment: ["PATH": "/usr/bin:/bin"]), log: output, timeout: 180)
        try Task.checkCancellation()
        progress(.init(phase: "Verifying every runtime file"))
        let provider = EngineProvider(root: staging)
        let manifest: EngineProviderManifest
        if let expected = spec.manifest {
            let decoded = try EngineProviderManifest.load(at: staging.appendingPathComponent(EngineProviderManifest.filename))
            guard decoded == expected else { throw BridgeError("The downloaded provider does not match its signed manifest.") }
            manifest = try decoded.validated()
        } else {
            manifest = try standaloneManifest(provider, version: spec.wineVersion)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(manifest).write(to: staging.appendingPathComponent(EngineProviderManifest.filename), options: .atomic)
        }
        try provider.verifyFiles(manifest)
        try Task.checkCancellation()
        progress(.init(phase: "Activating verified runtime"))
        try replace(with: staging)
        progress(.init(phase: "Runtime installed; no programs were started"))
        return manifest
    }
    private struct UpdateReceipt: Codable {
        let providerID: String
        let archiveSHA256: String
        let issuedAt: Date
    }
    private var updateReceiptURL: URL {
        destination.deletingLastPathComponent().appendingPathComponent(".\(destination.lastPathComponent).update-receipt.json")
    }
    private func validateUpdateChronology(_ spec: RuntimeArchiveSpec) throws {
        guard let issuedAt = spec.issuedAt, let manifest = spec.manifest,
              FileManager.default.fileExists(atPath: updateReceiptURL.path) else { return }
        let previous = try JSONDecoder().decode(UpdateReceipt.self,
                                               from: EngineProviderManifest.boundedData(at: updateReceiptURL, maxBytes: 65_536))
        guard previous.providerID == manifest.id,
              issuedAt > previous.issuedAt || (issuedAt == previous.issuedAt && spec.sha256 == previous.archiveSHA256) else {
            throw BridgeError("This update predates the installed publisher metadata. Use explicit rollback to select a previous runtime.")
        }
    }
    private func saveUpdateReceipt(_ spec: RuntimeArchiveSpec) throws {
        guard let issuedAt = spec.issuedAt, let manifest = spec.manifest else { return }
        let receipt = UpdateReceipt(providerID: manifest.id, archiveSHA256: spec.sha256, issuedAt: issuedAt)
        try JSONEncoder().encode(receipt).write(to: updateReceiptURL, options: .atomic)
    }

    @discardableResult
    public func rollback() throws -> EngineProviderManifest {
        try validateDestination()
        let lock = try RuntimeInstallLock(destination: destination)
        defer { lock.release() }
        try recoverInterruptedReplacement()
        let backupValues = try? previous.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard backupValues?.isDirectory == true, backupValues?.isSymbolicLink != true else {
            throw BridgeError("The rollback provider must be a dedicated directory, not a symlink.")
        }
        let backup = EngineProvider(root: previous)
        let inspection = backup.inspect()
        guard let manifest = inspection.manifest, inspection.state == .ready || inspection.state == .incompatible else {
            throw BridgeError("There is no intact previous runtime to restore.")
        }
        let fm = FileManager.default
        let hadCurrent = fm.fileExists(atPath: destination.path)
        try Task.checkCancellation()
        if hadCurrent {
            // macOS exchanges both directory names atomically, leaving a valid
            // active provider even if the process is interrupted at this point.
            guard renamex_np(destination.path, previous.path, UInt32(RENAME_SWAP)) == 0 else {
                throw BridgeError("The runtime rollback could not atomically exchange the providers (error \(errno)). Both copies remain preserved.")
            }
        } else { try fm.moveItem(at: previous, to: destination) }
        return manifest
    }

    private func standaloneManifest(_ provider: EngineProvider, version: String) throws -> EngineProviderManifest {
        let wine = "\(RuntimeSpec.bundleName)/Contents/Resources/wine/bin/wine"
        let server = "\(RuntimeSpec.bundleName)/Contents/Resources/wine/bin/wineserver"
        let files = try provider.inventoriedFiles()
        let components = try files.map { path -> EngineComponent in
            let file = try provider.containedFile(path)
            return EngineComponent(path: path, sha256: try Download.sha256(file),
                                   executable: FileManager.default.isExecutableFile(atPath: file.path))
        }
        let licenses = files.filter { $0.lowercased().hasSuffix("license") || $0.lowercased().hasSuffix("copying") || $0.lowercased().hasSuffix("license.txt") }
        return try EngineProviderManifest(id: "wine-staging-" + version, name: "Wine Staging", version: version,
                                          architecture: "x86_64", minOS: "14.0", rosettaRequired: true,
                                          wineRelativePath: wine, wineserverRelativePath: server,
                                          components: components, sourceURL: "https://github.com/Gcenx/macOS_Wine_builds/releases/tag/" + version,
                                          licenseRelativePaths: licenses).validated()
    }

    private func preflightArchive(_ archive: URL, allowPinnedFileLinks: Bool) throws {
        // Link entries can write outside the destination before a later inventory
        // check. Accepted provider archives therefore store dereferenced files.
        let listing = try ProcessRunner.capture("/usr/bin/tar", ["-tf", archive.path], timeout: 60, maxBytes: 16_000_000)
        let verbose = try ProcessRunner.capture("/usr/bin/tar", ["-tvf", archive.path], timeout: 60, maxBytes: 32_000_000)
        let lines = listing.split(separator: "\n").map(String.init)
        let detailed = verbose.split(separator: "\n").map(String.init)
        var names = Set<String>()
        var normalized: [String] = []
        for line in lines {
            var path = line
            if path == "." { normalized.append(""); continue }
            if path.hasPrefix("./") { path.removeFirst(2) }
            if path.hasSuffix("/") { path.removeLast() }
            if path.isEmpty { normalized.append(""); continue }
            try EngineProviderManifest.validateRelativePath(path)
            guard names.insert(path).inserted else { throw BridgeError("The runtime archive contains duplicate paths.") }
            normalized.append(path)
        }
        guard !names.isEmpty, names.count <= 100_000, detailed.count == normalized.count else {
            throw BridgeError("The runtime archive listing is incomplete or unsupported.")
        }
        var links: [String: String] = [:]
        var regularFiles = Set<String>()
        for (name, line) in zip(normalized, detailed) {
            if line.first == "-" { regularFiles.insert(name); continue }
            if line.first == "d" { continue }
            guard allowPinnedFileLinks, line.first == "l", let delimiter = line.range(of: " -> ", options: .backwards) else {
                throw BridgeError("The runtime archive contains links or special files. Use a complete provider archive with regular files only.")
            }
            let target = String(line[delimiter.upperBound...])
            guard !target.hasPrefix("/"), !target.contains("\\"), !target.contains(":"),
                  !target.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw BridgeError("The pinned runtime archive contains an unsafe link.")
            }
            var parts = name.split(separator: "/").dropLast().map(String.init)
            for part in target.split(separator: "/") {
                if part == "." { continue }
                if part == ".." {
                    guard !parts.isEmpty else { throw BridgeError("The pinned runtime link escapes the provider directory.") }
                    parts.removeLast()
                } else { parts.append(String(part)) }
            }
            let resolved = parts.joined(separator: "/")
            try EngineProviderManifest.validateRelativePath(resolved)
            guard !names.contains(where: { $0.hasPrefix(name + "/") }) else {
                throw BridgeError("The pinned runtime archive contains a directory symlink.")
            }
            links[name] = resolved
        }
        for (name, target) in links {
            var resolved = target
            var visited = Set([name])
            while let next = links[resolved] {
                guard visited.insert(resolved).inserted else { throw BridgeError("The pinned runtime archive contains a link cycle.") }
                resolved = next
            }
            guard regularFiles.contains(resolved) else { throw BridgeError("The pinned runtime archive contains a broken or directory link.") }
        }
        guard allowPinnedFileLinks || links.isEmpty else {
            throw BridgeError("The runtime archive contains links or special files. Use a complete provider archive with regular files only.")
        }
    }

    private func validateDestination() throws {
        let resolved = try EngineProvider.canonicalPlannedPath(destination)
        func overlaps(_ other: URL) throws -> Bool {
            let path = try EngineProvider.canonicalPlannedPath(other)
            return resolved == path || resolved.hasPrefix(path + "/") || path.hasPrefix(resolved + "/")
        }
        guard destination.isFileURL, destination.path != "/", destination.pathComponents.count > 2,
              !destination.lastPathComponent.hasPrefix("."),
              try !overlaps(downloads), try !overlaps(logs) else {
            throw BridgeError("Choose a dedicated runtime provider directory.")
        }
        let values = try? destination.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values?.isSymbolicLink != true, values?.isDirectory != false else {
            throw BridgeError("The runtime destination must be a directory, not a symlink or file.")
        }
        if values?.isDirectory == true {
            let files = try FileManager.default.contentsOfDirectory(atPath: destination.path)
            let manifestURL = destination.appendingPathComponent(EngineProviderManifest.filename)
            let manifest = try? EngineProviderManifest.load(at: manifestURL)
            let recognized = manifest.flatMap { try? $0.validated() } != nil
            let legacyWine = destination.appendingPathComponent("\(RuntimeSpec.bundleName)/Contents/Resources/wine/bin/wine")
            let legacy = destination.lastPathComponent == "wine-staging-11.17" && FileManager.default.fileExists(atPath: legacyWine.path)
            guard files.isEmpty || recognized || legacy else {
                throw BridgeError("The selected runtime directory contains unrelated or unrecognized files. Choose an empty directory or an identified provider; its contents have been preserved.")
            }
        }
    }
    private func recoverInterruptedReplacement() throws {
        let fm = FileManager.default
        let journalURL = transactionURL
        if fm.fileExists(atPath: journalURL.path) {
            let journal = try JSONDecoder().decode(ReplacementJournal.self,
                                                  from: EngineProviderManifest.boundedData(at: journalURL, maxBytes: 65_536))
            let parent = destination.deletingLastPathComponent()
            let allowedPrefixes = [".runtime-stage-", ".runtime-quarantine-", ".runtime-old-backup-"]
            func journalPath(_ name: String) throws -> URL {
                guard !name.contains("/"), name == previous.lastPathComponent || allowedPrefixes.contains(where: name.hasPrefix) else {
                    throw BridgeError("The runtime recovery journal contains an unsafe path.")
                }
                return parent.appendingPathComponent(name)
            }
            let staging = try journalPath(journal.stagingName)
            let currentBackup = try journal.currentBackupName.map(journalPath)
            let olderBackup = try journal.olderBackupName.map(journalPath)
            let activated = fm.fileExists(atPath: destination.path) && !fm.fileExists(atPath: staging.path)
            if !fm.fileExists(atPath: destination.path), let currentBackup, fm.fileExists(atPath: currentBackup.path) {
                try fm.moveItem(at: currentBackup, to: destination)
            }
            if let olderBackup, fm.fileExists(atPath: olderBackup.path) {
                if !fm.fileExists(atPath: previous.path) { try fm.moveItem(at: olderBackup, to: previous) }
                else if activated {
                    let installed = EngineProvider(root: destination).inspect()
                    guard installed.state == .ready || installed.state == .incompatible else {
                        throw BridgeError("The interrupted installation has an invalid active runtime. Its previous copies remain preserved for recovery.")
                    }
                    try fm.removeItem(at: olderBackup)
                }
            }
            if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
            try fm.removeItem(at: journalURL)
        }
        if !fm.fileExists(atPath: destination.path), fm.fileExists(atPath: previous.path) {
            let inspection = EngineProvider(root: previous).inspect()
            guard inspection.state == .ready || inspection.state == .incompatible else {
                throw BridgeError("An interrupted runtime installation left an invalid backup. Preserve it and select a verified provider before continuing.")
            }
            try fm.moveItem(at: previous, to: destination)
        }
    }
    private struct ReplacementJournal: Codable {
        let stagingName: String
        let currentBackupName: String?
        let olderBackupName: String?
    }
    private var transactionURL: URL {
        destination.deletingLastPathComponent().appendingPathComponent(".\(destination.lastPathComponent).install-transaction.json")
    }
    private func replace(with staging: URL) throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        let olderBackup = destination.deletingLastPathComponent().appendingPathComponent(".runtime-old-backup-\(UUID().uuidString)")
        let hadBackup = fm.fileExists(atPath: previous.path)
        let hadCurrent = fm.fileExists(atPath: destination.path)
        let current = EngineProvider(root: destination).inspect()
        let currentIntact = current.state == .ready || current.state == .incompatible
        // A repair must retain the last intact rollback copy. A damaged current
        // provider is preserved separately rather than replacing that copy.
        let currentBackup = currentIntact ? previous
            : destination.deletingLastPathComponent().appendingPathComponent(".runtime-quarantine-\(UUID().uuidString)")
        let moveOlderBackup = hadBackup && currentIntact
        let journal = ReplacementJournal(stagingName: staging.lastPathComponent,
                                         currentBackupName: hadCurrent ? currentBackup.lastPathComponent : nil,
                                         olderBackupName: moveOlderBackup ? olderBackup.lastPathComponent : nil)
        try JSONEncoder().encode(journal).write(to: transactionURL, options: .atomic)
        do {
            if moveOlderBackup { try fm.moveItem(at: previous, to: olderBackup) }
            if hadCurrent { try fm.moveItem(at: destination, to: currentBackup) }
            try fm.moveItem(at: staging, to: destination)
        } catch {
            if hadCurrent, !fm.fileExists(atPath: destination.path) { try? fm.moveItem(at: currentBackup, to: destination) }
            if moveOlderBackup, !fm.fileExists(atPath: previous.path) { try? fm.moveItem(at: olderBackup, to: previous) }
            if fm.fileExists(atPath: destination.path) || !hadCurrent { try? fm.removeItem(at: transactionURL) }
            throw error
        }
        if moveOlderBackup { try? fm.removeItem(at: olderBackup) }
        try fm.removeItem(at: transactionURL)
    }
}

private final class RuntimeInstallLock {
    let url: URL
    private let descriptor: Int32
    private var released = false
    init(destination: URL) throws {
        url = destination.deletingLastPathComponent().appendingPathComponent(".\(destination.lastPathComponent).install-lock")
        descriptor = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw BridgeError("Could not open the runtime installation lock: \(url.path).") }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, (attributes.st_mode & S_IFMT) == S_IFREG else {
            close(descriptor); throw BridgeError("The runtime installation lock is not a regular file.")
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor); throw BridgeError("Another runtime installation is active for this provider.")
        }
        // Kernel locks are released even after a crash. Keep the inode in place
        // so another process never locks a replacement file during handoff.
        let owner = Data("\(getpid())\n".utf8)
        _ = ftruncate(descriptor, 0)
        owner.withUnsafeBytes { bytes in _ = write(descriptor, bytes.baseAddress, bytes.count) }
    }
    func release() {
        guard !released else { return }
        released = true; _ = flock(descriptor, LOCK_UN); close(descriptor)
    }
    deinit { release() }
}

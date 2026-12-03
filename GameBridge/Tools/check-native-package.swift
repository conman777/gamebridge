import Foundation
import ObjectiveC
import Darwin

// Explicit, file-only integration check. Compile alongside GameBridgeCore sources:
// swiftc -parse-as-library Sources/GameBridgeCore/*.swift Tools/check-native-package.swift -o CHECK
// GAMEBRIDGE_SAFE_MODE=1 CHECK --provider DIR --archive FILE --receipt JSON --output NEW_DIR
// Supervise CHECK with EnginePrototype/wine-fex/process_group.py:run_bounded
// (timeout=900, termination_grace=3) to stop every tar child on interruption.
// Prefer running CHECK inside a sandbox that denies network and permits only
// /usr/bin/tar child execution. This program never uses a BridgeService launch API.

private func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw BridgeError(message) }
}

private func emit(_ message: String) {
    FileHandle.standardOutput.write(Data((message + "\n").utf8))
}

private final class ProgressRecord: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [[String: String]] = []
    func record(_ operation: String, _ progress: RuntimeInstallProgress) {
        lock.lock(); defer { lock.unlock() }
        var event = ["operation": operation, "phase": progress.phase]
        if let bytes = progress.completedBytes { event["completedBytes"] = String(bytes) }
        if let bytes = progress.totalBytes { event["totalBytes"] = String(bytes) }
        values.append(event)
        emit("\(operation): \(progress.phase)")
    }
    var events: [[String: String]] { lock.lock(); defer { lock.unlock() }; return values }
}

/// Any accidental Foundation request fails locally. An optional OS sandbox
/// adds enforcement only when the environment permits and verifies its use.
private final class DenyNetworkProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var requests: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request.url?.absoluteString ?? "unknown")
        Self.lock.unlock()
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
    static var attemptedRequests: [String] { lock.lock(); defer { lock.unlock() }; return requests }
    static func resetCanary() { lock.lock(); defer { lock.unlock() }; requests.removeAll() }
}

private final class OfflineTransportGuard: @unchecked Sendable {
    private static let lock = NSLock()
    private static var configurations = 0
    static func configured() { lock.lock(); defer { lock.unlock() }; configurations += 1 }
    static var configurationCount: Int { lock.lock(); defer { lock.unlock() }; return configurations }
    static func resetCanary() { lock.lock(); defer { lock.unlock() }; configurations = 0 }
    static func exchange() throws {
        guard let original = class_getClassMethod(URLSessionConfiguration.self, #selector(getter: URLSessionConfiguration.ephemeral)),
              let guarded = class_getClassMethod(URLSessionConfiguration.self, #selector(URLSessionConfiguration.gamebridgeOfflineConfiguration)) else {
            throw BridgeError("The standalone check cannot enforce local-only download transport.")
        }
        method_exchangeImplementations(original, guarded)
    }
}

private extension URLSessionConfiguration {
    @objc class func gamebridgeOfflineConfiguration() -> URLSessionConfiguration {
        // exchange() maps this selector to Foundation's original implementation.
        let configuration = gamebridgeOfflineConfiguration()
        configuration.protocolClasses = [DenyNetworkProtocol.self]
        OfflineTransportGuard.configured()
        return configuration
    }
}

@main
private enum NativePackageCheck {
    static func main() async {
        do { try await check() }
        catch {
            FileHandle.standardError.write(Data(("FAIL: \(error.localizedDescription)\n").utf8))
            exit(1)
        }
    }

    private static func validateOutput(_ root: URL, inputs: [URL]) throws {
        let fm = FileManager.default
        var attributes = stat()
        try require(lstat(root.path, &attributes) != 0 && errno == ENOENT,
                    "The integration output must be a new, absent path, not an existing file, directory, or link.")
        try require(root.lastPathComponent.hasPrefix("native-installer-integration-"), "Use a clearly owned native-installer-integration-* output directory.")
        var ancestor = root.deletingLastPathComponent()
        while true {
            if lstat(ancestor.path, &attributes) == 0 {
                try require((attributes.st_mode & S_IFMT) == S_IFDIR,
                            "Integration output ancestors must be actual directories, never symbolic links.")
            } else {
                try require(errno == ENOENT, "An output ancestor could not be inspected.")
            }
            if ancestor.path == "/" { break }
            ancestor.deleteLastPathComponent()
        }
        let output = try EngineProvider.canonicalPlannedPath(root)
        for input in inputs {
            let identity = try EngineProvider.canonicalPath(input)
            try require(output != identity && !output.hasPrefix(identity + "/") && !identity.hasPrefix(output + "/"),
                        "The integration output overlaps an input package and has been rejected.")
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let project = fm.fileExists(atPath: cwd.appendingPathComponent("Package.swift").path) ? cwd : cwd.appendingPathComponent("GameBridge")
        try require(fm.fileExists(atPath: project.appendingPathComponent("Sources/GameBridgeCore/RuntimeInstaller.swift").path),
                    "Run the explicit integration checker from the project workspace.")
        let allowedRoots = try [project.appendingPathComponent(".build-artifacts"), URL(fileURLWithPath: "/private/tmp"), fm.temporaryDirectory]
            .map { try EngineProvider.canonicalPlannedPath($0) }
        try require(allowedRoots.contains(where: { output.hasPrefix($0 + "/") }),
                    "Integration output must be inside the workspace .build-artifacts directory or writable temporary storage.")
    }

    private static func check() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let names = Set(["--provider", "--archive", "--receipt", "--output"])
        try require(arguments.count == 8, "Supply --provider DIR --archive FILE --receipt JSON --output NEW_DIR.")
        var options: [String: String] = [:]
        for index in stride(from: 0, to: arguments.count, by: 2) {
            let name = arguments[index]
            try require(names.contains(name) && options[name] == nil, "Unknown or duplicate integration argument.")
            options[name] = arguments[index + 1]
        }
        try require(ProcessInfo.processInfo.environment["GAMEBRIDGE_SAFE_MODE"] == "1", "This check requires GAMEBRIDGE_SAFE_MODE=1.")
        try OfflineTransportGuard.exchange()
        defer { try? OfflineTransportGuard.exchange() }
        // A custom scheme cannot reach a network even if the guard is defective.
        // Check the same ephemeral factory used by DownloadTransfer before doing
        // any installation, then require that no download session is constructed.
        let canary = URLSession(configuration: .ephemeral)
        do {
            _ = try await canary.data(from: URL(string: "gamebridge-offline-canary://local-only")!)
            throw BridgeError("The local transport denial canary unexpectedly succeeded.")
        } catch let error as URLError {
            try require(error.code == .notConnectedToInternet, "The local transport denial canary did not reach the guard.")
        }
        canary.invalidateAndCancel()
        try require(OfflineTransportGuard.configurationCount == 1 && DenyNetworkProtocol.attemptedRequests == ["gamebridge-offline-canary://local-only"], "The ephemeral transport guard was not exercised exactly once.")
        OfflineTransportGuard.resetCanary(); DenyNetworkProtocol.resetCanary()
        let providerRoot = URL(fileURLWithPath: options["--provider"]!, isDirectory: true).standardizedFileURL
        let archive = URL(fileURLWithPath: options["--archive"]!).standardizedFileURL
        let packageReceipt = URL(fileURLWithPath: options["--receipt"]!).standardizedFileURL
        let root = URL(fileURLWithPath: options["--output"]!, isDirectory: true).standardizedFileURL
        let fm = FileManager.default
        try validateOutput(root, inputs: [providerRoot, archive, packageReceipt])
        let sourceManifestURL = providerRoot.appendingPathComponent(EngineProviderManifest.filename)
        let manifestHash = try Download.sha256(sourceManifestURL)
        let receiptHash = try Download.sha256(packageReceipt)
        let receipt = try JSONSerialization.jsonObject(with: EngineProviderManifest.boundedData(at: packageReceipt, maxBytes: 32_000_000)) as? [String: Any]
        guard let receipt, let expectedArchiveHash = receipt["archive_sha256"] as? String,
              let expectedArchiveBytes = receipt["archive_bytes"] as? NSNumber,
              let expectedFileCount = receipt["files"] as? NSNumber else {
            throw BridgeError("The passive package receipt is missing its archive identity and inventory count.")
        }
        let manifest = try EngineProviderManifest.load(at: sourceManifestURL).validated()
        try require(manifest.experimental && manifest.architecture == "arm64", "This check requires an experimental native ARM64 provider.")
        try require(manifest.components.count == expectedFileCount.intValue, "Package receipt inventory count differs from the manifest.")
        try require(try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize == expectedArchiveBytes.intValue, "Archive size differs from the receipt.")
        try require(try Download.sha256(archive) == expectedArchiveHash, "Archive checksum differs from the passive package receipt.")
        emit("Checking source inventory: \(manifest.components.count) files; no engine execution")
        try EngineProvider(root: providerRoot).verifyFiles(manifest)

        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let installer = RuntimeInstaller(destination: root.appendingPathComponent("providers/native"),
                                         downloads: root.appendingPathComponent("downloads"), logs: root.appendingPathComponent("logs"))
        try fm.createDirectory(at: installer.downloads, withIntermediateDirectories: true)
        let cache = installer.downloads.appendingPathComponent("runtime-\(expectedArchiveHash).tar.xz")
        try fm.copyItem(at: archive, to: cache)
        try require(try Download.sha256(cache) == expectedArchiveHash, "The seeded archive cache differs from its source.")
        let spec = try RuntimeArchiveSpec(archiveURL: URL(string: "https://example.invalid/offline-native-provider.tar.gz")!,
                                         sha256: expectedArchiveHash, manifest: manifest)
        let progress = ProgressRecord()
        var checkpoints: [[String: Any]] = []
        func verify(_ operation: String, at location: URL, expected: EngineProviderManifest) throws {
            let inspection = EngineProvider(root: location).inspect()
            try require(inspection.manifest == expected, "\(operation): installed manifest does not match the expected provider.")
            try require(inspection.state == .ready || inspection.state == .incompatible, "\(operation): full integrity inspection failed: \(inspection.issues.joined(separator: "; ")).")
            try require(!inspection.canLaunch && inspection.manifest?.experimental == true, "\(operation): experimental launch gate changed.")
            checkpoints.append(["operation": operation, "root": location.path, "version": expected.version,
                                "filesVerified": expected.components.count, "state": inspection.state.rawValue,
                                "canLaunch": inspection.canLaunch, "manifestSHA256": try Download.sha256(location.appendingPathComponent("provider.json"))])
            emit("PASS \(operation): all \(expected.components.count) files verified; experimental canLaunch=false")
        }
        func install(_ operation: String, repair: Bool = false) async throws {
            let cachedValues = try cache.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            try require(cachedValues.isRegularFile == true && cachedValues.isSymbolicLink != true,
                        "\(operation): the archive cache is not a regular file.")
            try require(try Download.sha256(cache) == expectedArchiveHash, "\(operation): the exact offline cache is missing or damaged.")
            let installed = try await installer.install(spec, repair: repair) { progress.record(operation, $0) }
            try require(installed == manifest, "\(operation): installer returned a different manifest.")
            try verify(operation, at: installer.destination, expected: manifest)
        }
        try await install("initial-install")
        let firstLogs = try fm.contentsOfDirectory(atPath: installer.logs.path).sorted()
        try require(firstLogs.count == 1, "Initial installation should produce exactly one extraction log.")
        try await install("verified-cache-no-op")
        try require(try fm.contentsOfDirectory(atPath: installer.logs.path).sorted() == firstLogs, "An already verified install unexpectedly extracted again.")
        try await install("intact-backup-seed", repair: true)
        try verify("intact-backup", at: installer.previous, expected: manifest)
        let previousIdentity = try installer.previous.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject
        let previousManifestHash = try Download.sha256(installer.previous.appendingPathComponent("provider.json"))
        guard let damagedComponent = manifest.components.first(where: { $0.path == "fex/libarm64ecfex.dll" }) else {
            throw BridgeError("The actual native package lacks its required FEX translator DLL.")
        }
        let damagedFile = installer.destination.appendingPathComponent(damagedComponent.path)
        let handle = try FileHandle(forUpdating: damagedFile)
        guard let originalByte = try handle.read(upToCount: 1)?.first else { throw BridgeError("The translator DLL is empty.") }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data([originalByte ^ 0xff]))
        try handle.close()
        let damagedHash = try Download.sha256(damagedFile)
        let invalid = EngineProvider(root: installer.destination).inspect()
        try require(invalid.state == .invalid && !invalid.canLaunch && invalid.issues.contains(where: { $0.contains(damagedComponent.path) }), "A damaged translator was not rejected by passive inspection.")
        emit("PASS damage-detected: \(damagedComponent.path)")
        try await install("damaged-provider-repair", repair: true)
        try verify("retained-intact-backup", at: installer.previous, expected: manifest)
        try require(try Download.sha256(installer.previous.appendingPathComponent("provider.json")) == previousManifestHash, "Repair changed the last intact backup manifest.")
        let retainedIdentity = try installer.previous.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject
        try require(previousIdentity != nil && retainedIdentity == previousIdentity, "Repair replaced the last intact backup directory.")
        let parent = installer.destination.deletingLastPathComponent()
        let quarantines = try fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(".runtime-quarantine-") }
        try require(quarantines.count == 1, "Repair did not preserve exactly one damaged provider separately.")
        try require(try Download.sha256(quarantines[0].appendingPathComponent(damagedComponent.path)) == damagedHash, "The quarantined damaged translator changed.")
        try require(EngineProvider(root: quarantines[0]).inspect().state == .invalid, "The damaged quarantine unexpectedly appears intact.")

        // A metadata-only prior-version fixture uses the complete real native
        // files. It exercises version-bound promotion/atomic rollback without
        // inventing a publisher signature or claiming a new native code build.
        let installedManifestURL = installer.destination.appendingPathComponent("provider.json")
        var priorJSON = try JSONSerialization.jsonObject(with: EngineProviderManifest.boundedData(at: installedManifestURL, maxBytes: 32_000_000)) as! [String: Any]
        let priorVersion = manifest.version + ".installer-prior-fixture"
        priorJSON["version"] = priorVersion
        try JSONSerialization.data(withJSONObject: priorJSON, options: [.prettyPrinted, .sortedKeys]).write(to: installedManifestURL, options: .atomic)
        let priorManifest = try EngineProviderManifest.load(at: installedManifestURL).validated()
        try require(priorManifest.components == manifest.components, "The prior-version fixture altered a native component identity.")
        try verify("metadata-only-prior-version", at: installer.destination, expected: priorManifest)
        try await install("cached-version-promotion")
        try verify("versioned-rollback-copy", at: installer.previous, expected: priorManifest)
        let rolledBack = try installer.rollback()
        try require(rolledBack == priorManifest, "Rollback selected a different version.")
        try verify("atomic-rollback", at: installer.destination, expected: priorManifest)
        try verify("retained-current-for-redo", at: installer.previous, expected: manifest)
        try require(try installer.rollback() == manifest, "Rollback redo did not select the original package version.")
        try verify("atomic-rollback-redo", at: installer.destination, expected: manifest)
        try verify("retained-prior-after-redo", at: installer.previous, expected: priorManifest)

        let logFiles = try fm.contentsOfDirectory(at: installer.logs, includingPropertiesForKeys: [.isRegularFileKey]).sorted { $0.lastPathComponent < $1.lastPathComponent }
        try require(logFiles.count == 4 && logFiles.allSatisfy { $0.lastPathComponent.hasPrefix("runtime-extract-") && $0.pathExtension == "log" }, "Unexpected process logs were produced.")
        let logReceipts = try logFiles.map { file in
            ["path": file.path, "sha256": try Download.sha256(file), "bytes": try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0] as [String: Any]
        }
        let parentNames = try fm.contentsOfDirectory(atPath: parent.path)
        try require(!parentNames.contains(where: { $0.hasPrefix(".runtime-stage-") || $0.hasPrefix(".runtime-old-backup-") || $0.hasSuffix(".install-transaction.json") }), "The completed installer left an unfinished staging transaction.")
        let allPaths = fm.enumerator(at: root, includingPropertiesForKeys: nil)!.compactMap { ($0 as? URL)?.lastPathComponent.lowercased() }
        try require(!allPaths.contains(where: { ["prefix", "prefixes", "drive_c", ".gamebridge-ready", "steamsetup.exe"].contains($0) }), "A prefix or Steam installer was created by this file-only check.")
        try require(DenyNetworkProtocol.attemptedRequests.isEmpty, "The installer attempted a network request despite the exact cached archive.")
        try require(OfflineTransportGuard.configurationCount == 0, "The installer created a download session despite the exact cached archive.")
        try require(!progress.events.contains(where: { $0["completedBytes"] != nil || $0["phase"]?.hasPrefix("Retrying download") == true }), "A network transfer or retry was reported.")
        try require(try Download.sha256(cache) == expectedArchiveHash && Download.sha256(archive) == expectedArchiveHash, "The cached or input archive changed.")
        try require(try Download.sha256(sourceManifestURL) == manifestHash && Download.sha256(packageReceipt) == receiptHash, "An input package manifest or receipt changed.")
        try EngineProvider(root: providerRoot).verifyFiles(manifest)
        let result: [String: Any] = [
            "schemaVersion": 1, "result": "PASS", "safeMode": true, "providerID": manifest.id,
            "version": manifest.version, "minimumOS": manifest.minOS, "experimental": true, "canLaunch": false,
            "sourceProvider": providerRoot.path, "inputArchive": archive.path, "archiveSHA256": expectedArchiveHash,
            "archiveBytes": expectedArchiveBytes, "inputManifestSHA256": manifestHash, "inputPackageReceiptSHA256": receiptHash,
            "filesVerifiedPerProvider": manifest.components.count, "inputProviderPreserved": true,
            "destination": installer.destination.path, "previous": installer.previous.path, "quarantine": quarantines[0].path,
            "damagedComponent": damagedComponent.path, "damagedComponentSHA256": damagedHash,
            "syntheticPriorVersion": priorVersion, "syntheticFixtureScope": "manifest version only; all actual native file identities unchanged; no signed-update authentication claim",
            "networkRequestsIntercepted": DenyNetworkProtocol.attemptedRequests,
            "downloadSessionConfigurations": OfflineTransportGuard.configurationCount,
            "localOnlyTransportCanaryPassed": true,
            "transportGuard": "Standalone-only ephemeral factory interception; every request fails locally through DenyNetworkProtocol",
            "networkTransferProgressEvents": 0, "archiveCachePrepopulated": true, "prefixesCreated": false,
            "childExecutableAllowedByCheckDesign": "/usr/bin/tar", "runtimeInvocations": 0,
            "runtimeInvocationEvidence": "Reviewed installer call paths contain only system tar; GAMEBRIDGE_SAFE_MODE=1; not a process-event counter",
            "osSandboxEnforcementVerified": false,
            "osSandboxStatus": ProcessInfo.processInfo.environment["GAMEBRIDGE_INTEGRATION_SANDBOX"] ?? "not asserted",
            "supervision": ProcessInfo.processInfo.environment["GAMEBRIDGE_INTEGRATION_SUPERVISION"] ?? "not asserted",
            "harnessExecutableSHA256": try Download.sha256(URL(fileURLWithPath: CommandLine.arguments[0])),
            "checkpoints": checkpoints, "progress": progress.events, "extractionLogs": logReceipts,
            "limits": "File installation/integrity/recovery only; no runtime, graphics, Steam, gameplay, signing, or authenticated publisher-update acceptance."
        ]
        let resultURL = root.appendingPathComponent("integration-result.json")
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: resultURL, options: .atomic)
        emit("PASS full native installer integration: \(resultURL.path)")
        emit("Receipt SHA256: \(try Download.sha256(resultURL))")
    }
}

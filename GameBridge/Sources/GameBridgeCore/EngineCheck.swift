import Foundation
import Metal

/// The diagnostic report is safe to copy. It contains no paths, user names,
/// hardware identifiers, arguments, raw logs or installed game details.
public struct EngineCheckReport: Codable, Sendable {
    public struct Entry: Codable, Identifiable, Sendable {
        public enum State: String, Codable, Sendable { case passed, failed, skipped }
        public let id: String
        public let title: String
        public let state: State
        public let detail: String
    }
    public let schemaVersion: Int
    public let provider: String
    public let version: String
    public let macOS: String
    public let metalDeviceAvailable: Bool
    public let gameplayVerified: Bool
    public let checks: [Entry]
    public var summary: String {
        let passed = checks.filter { $0.state == .passed }.count
        let skipped = checks.filter { $0.state == .skipped }.count
        return "\(passed) passed · \(checks.count - passed - skipped) failed · \(skipped) skipped"
    }
    public func text() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}

enum EngineCheckProbe: String, CaseIterable {
    case platform, wow64, modules, modules32 = "modules-x86", dx10, dx10x86 = "dx10-x86"
    case readback11, readback11x86 = "readback11-x86", readback12

    var filename: String { rawValue + ".exe" }
    var is32: Bool { self == .wow64 || rawValue.hasSuffix("-x86") }
    var requiresGPU: Bool {
        switch self {
        case .platform, .wow64, .modules, .modules32: return false
        default: return true
        }
    }

    var title: String {
        let bits = is32 ? "32-bit" : "64-bit"
        switch self {
        case .platform, .wow64: return "Windows \(bits)"
        case .modules, .modules32: return "Metal libraries · \(bits)"
        case .dx10, .dx10x86: return "DirectX 10 device · \(bits)"
        case .readback11, .readback11x86: return "DirectX 11 pixels · \(bits)"
        case .readback12: return "DirectX 12 pixels · 64-bit"
        }
    }

    static func selected(for provider: String) -> [Self] {
        switch provider {
        case ExperimentalEngine.legacyID: return allCases
        case ExperimentalEngine.metalID: return [.platform, .modules, .dx10, .readback11, .readback12]
        case ExperimentalEngine.compatID: return [.platform, .dx10, .readback11]
        default: return []
        }
    }

    func result(_ state: EngineCheckReport.Entry.State, _ detail: String) -> EngineCheckReport.Entry {
        .init(id: rawValue, title: title, state: state, detail: detail)
    }

    func evaluate(_ output: String) -> EngineCheckReport.Entry {
        let lines = output.split(whereSeparator: \.isNewline)
        let bits = is32 ? "32" : "64"
        switch self {
        case .platform, .wow64:
            if lines.contains("PASS platform"), lines.contains(where: { $0.hasPrefix("PLATFORM bits=\(bits) page=") }) {
                return result(.passed, "Memory protection and four Windows threads completed.")
            }
        case .modules, .modules32:
            if lines.contains(Substring("PASS metal modules " + bits)) {
                return result(.passed, "The graphics libraries and required functions loaded.")
            }
        case .dx10, .dx10x86:
            if lines.contains("PASS dx10 device") { return result(.passed, "A hardware render target is supported.") }
        case .readback11, .readback11x86, .readback12:
            let api = self == .readback12 ? "dx12" : "dx11"
            let prefix = "PASS readback \(api) bits=\(bits) pixels=153 feature="
            if let line = lines.first(where: { $0.hasPrefix(prefix) }) {
                let levels = ["0xb000": "11_0", "0xb100": "11_1", "0xc000": "12_0", "0xc100": "12_1", "0xc200": "12_2"]
                let level = levels[String(line.dropFirst(prefix.count))]
                return result(.passed, "All 153 pixels matched." + (level.map { " Feature level \($0)." } ?? ""))
            }
        }
        return result(.failed, "The program exited without the expected result.")
    }

    static func resources(in folder: URL, selected: [Self]) throws -> [Self: URL] {
        let bytes = try EngineProviderManifest.boundedData(at: folder.appendingPathComponent("probes.json"), maxBytes: 8192)
        let inventory = try JSONDecoder().decode([String: String].self, from: bytes)
        guard Set(inventory.keys) == Set(allCases.map(\.filename)) else {
            throw BridgeError("Unexpected engine diagnostic inventory. Use a fresh experimental build.")
        }
        var result = [Self: URL]()
        for probe in selected {
            let file = folder.appendingPathComponent(probe.filename)
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  try Download.sha256(file, maxBytes: 2_000_000) == inventory[probe.filename],
                  try WindowsExecutable.inspect(file).architecture == (probe.is32 ? .x86 : .x64) else {
                throw BridgeError("A Windows diagnostic failed verification. Download a fresh experimental build.")
            }
            result[probe] = file
        }
        return result
    }
}

extension BridgeService {
    /// Run only after an explicit request. A new, private prefix prevents
    /// interaction with any existing Steam installation or game's registry.
    public func checkEngine(progress: @escaping @Sendable (RuntimeInstallProgress) -> Void = { _ in }) async throws -> EngineCheckReport {
        try policy.requireExecutionPermission()
        let manifest = try requireReadyRuntime()
        let probes = EngineCheckProbe.selected(for: manifest.id)
        guard policy.allowExperimentalProviders, manifest.experimental, !probes.isEmpty,
              let resources = ExperimentalEngine.hostFiles?.deletingLastPathComponent().appendingPathComponent("Diagnostics") else {
            throw BridgeError("Choose an installed experimental engine in the packaged app to run this check.")
        }
        let programs = try EngineCheckProbe.resources(in: resources, selected: probes)
        let metal = MTLCreateSystemDefaultDevice() != nil
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("GameBridgeCheck-\(UUID().uuidString)")
        let scratch = BridgePaths(root: root, providerRoot: paths.runtime)
        let isolated = BridgeService(paths: scratch, policy: policy)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var entries = [EngineCheckReport.Entry]()
        do {
            try fm.createDirectory(at: scratch.logs, withIntermediateDirectories: false)
            progress(.init(phase: "Preparing a temporary Windows environment…"))
            try await isolated.preparePrefix(using: manifest, stopExistingServer: false)
            try isolated.verifyPreparedPrefix()
            for probe in probes {
                try Task.checkCancellation()
                if probe.requiresGPU && !metal {
                    entries.append(probe.result(.skipped, "macOS reports no Metal device."))
                    continue
                }
                guard let program = programs[probe] else { throw BridgeError("A diagnostic file is missing.") }
                progress(.init(phase: "Checking " + probe.title + "…"))
                let wine = CommandPlan.wine(scratch, arguments: [program.path])
                let command = CommandPlan(executable: wine.executable, arguments: wine.arguments, environment: wine.environment,
                                          activity: .runtime, workingDirectory: root)
                do {
                    let output = try await ProcessRunner.run(command, log: isolated.log(probe.rawValue), timeout: 60)
                    entries.append(probe.evaluate(output))
                } catch is CancellationError { throw CancellationError() }
                catch let error as LoggedProcessError {
                    let detail: String
                    if error.message.contains("PIXEL_MISMATCH") { detail = "The rendered pixels did not match." }
                    else if let code = error.exitCode { detail = "The Windows check exited with code \(code)." }
                    else { detail = "The Windows check did not finish normally." }
                    entries.append(probe.result(.failed, detail))
                }
            }
        } catch {
            await isolated.finishDiagnostic()
            throw error
        }
        await isolated.finishDiagnostic()
        try Task.checkCancellation()
        return EngineCheckReport(schemaVersion: 1, provider: manifest.id, version: manifest.version,
            macOS: EngineHost.current.osVersion, metalDeviceAvailable: metal, gameplayVerified: false, checks: entries)
    }

    /// Never remove an environment still in use. Let macOS reclaim a busy
    /// temporary directory if Wine takes longer than the bounded wait.
    private func finishDiagnostic() async {
        await Task.detached(priority: .utility) { [self] in
            if FileManager.default.fileExists(atPath: paths.prefix.path) {
                let environment = CommandPlan.wine(paths, arguments: []).environment
                do { try await waitForPrefixServer(environment: environment, timeout: 25) }
                catch { return }
            }
            try? FileManager.default.removeItem(at: paths.root)
        }.value
    }
}

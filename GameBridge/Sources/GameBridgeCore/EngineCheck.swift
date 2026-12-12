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
    /// A synthetic check is evidence for the exact engine, API and bitness
    /// tested. It must never mark a game as working or take away Launch.
    public func warning(for plan: GameCompatibilityPlan, alternatives: [EngineCheckReport] = []) -> String? {
        guard provider == plan.providerID, version == plan.providerVersion else { return nil }
        guard let issue = warning(renderer: plan.renderer, architecture: plan.executable?.architecture) else { return nil }
        if let other = testedAlternative(renderer: plan.renderer, architecture: plan.executable?.architecture,
                                         among: alternatives) {
            return issue + " \(ExperimentalEngine.name(other)) passed the matching checks on this Mac. It has its own Windows installation."
        }
        return issue
    }

    // Only suggest an engine tested with the same guest bitness. An offscreen
    // texture, a device query or a DLL load alone cannot establish presentation.
    func testedAlternative(renderer: GameRenderer, architecture: WindowsExecutable.Architecture?,
                           among reports: [EngineCheckReport]) -> String? {
        guard architecture == .x86 || architecture == .x64 else { return nil }
        let graphics = EngineCheckProbe.graphics(renderer, architecture: architecture)
        guard let final = graphics.last, final.isDirectDraw || final.pixelPrerequisite != nil else { return nil }
        let required: [EngineCheckProbe] = [architecture == .x86 ? .wow64 : .platform] + graphics
        return reports.first { other in
            guard other.provider != provider, other.macOS == macOS, other.schemaVersion == schemaVersion,
                  !other.gameplayVerified, final.isDirectDraw || other.metalDeviceAvailable else { return false }
            let selected = EngineCheckProbe.selected(for: other.provider)
            return required.allSatisfy { probe in
                selected.contains(probe) && other.checks.first { $0.id == probe.rawValue }?.state == .passed
            }
        }?.provider
    }

    func warning(renderer: GameRenderer, architecture: WindowsExecutable.Architecture?) -> String? {
        guard architecture != .arm64, architecture != .arm64ec else { return nil }
        func check(_ probe: EngineCheckProbe) -> Entry? { checks.first { $0.id == probe.rawValue } }
        if let architecture, let cpu = check(architecture == .x86 ? .wow64 : .platform), cpu.state != .passed {
            return "\(cpu.title) did not pass the engine check. \(cpu.detail)"
        }
        let probes = EngineCheckProbe.graphics(renderer, architecture: architecture)
        guard let result = probes.compactMap(check).first(where: { $0.state != .passed }) else { return nil }
        let status = result.state == .skipped ? "was skipped" : "failed"
        var message = "\(result.title) \(status) in the last engine check. \(result.detail)"
        if renderer == .dx12, check(.readback11)?.state == .passed, check(.present11)?.state == .passed, !message.contains("DirectX 11") {
            message += " DirectX 11 passed. If supported, select it in the game and in GameBridge."
        }
        return message
    }

    public func text() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}

enum EngineCheckProbe: String, CaseIterable {
    case platform, wow64, vectors, modules, modules32 = "modules-x86"
    case ddraw, ddrawx86 = "ddraw-x86"
    case vulkan = "wine-vulkan", vulkanx86 = "wine-vulkan-x86"
    case dx8, present8x86 = "present8-x86"
    case dx9, present9x86 = "present9-x86", dx9x64 = "dx9-x64", present9
    case dx10, dx10x86 = "dx10-x86"
    case readback11, readback11x86 = "readback11-x86", present11, present11x86 = "present11-x86"
    case readback12, present12

    var filename: String { rawValue + ".exe" }
    var isDirectDraw: Bool { self == .ddraw || self == .ddrawx86 }
    var isLegacy3DWindow: Bool { self == .present8x86 || self == .present9x86 || self == .present9 }
    var pixelPrerequisite: Self? {
        switch self {
        case .present8x86: return .dx8
        case .present9x86: return .dx9
        case .present9: return .dx9x64
        case .present11x86: return .readback11x86
        case .present11: return .readback11
        case .present12: return .readback12
        default: return nil
        }
    }

    static func graphics(_ renderer: GameRenderer, architecture: WindowsExecutable.Architecture?) -> [Self] {
        let x86 = architecture == .x86
        let last: Self
        switch renderer {
        case .ddraw where architecture != nil: last = x86 ? .ddrawx86 : .ddraw
        case .dx8 where x86: last = .present8x86
        case .dx9 where architecture != nil: last = x86 ? .present9x86 : .present9
        case .vulkan where architecture != nil: last = x86 ? .vulkanx86 : .vulkan
        case .dx10 where architecture != nil: last = x86 ? .dx10x86 : .dx10
        case .dx11 where architecture != nil: last = x86 ? .present11x86 : .present11
        case .dx12 where !x86: last = .present12
        default: return []
        }
        if let first = last.pixelPrerequisite { return [first, last] }
        return [last]
    }

    var is32: Bool { self == .wow64 || self == .dx8 || self == .dx9 || rawValue.hasSuffix("-x86") }
    var requiresGPU: Bool {
        switch self {
        case .platform, .wow64, .vectors, .modules, .modules32, .ddraw, .ddrawx86: return false
        default: return true
        }
    }

    var title: String {
        let bits = is32 ? "32-bit" : "64-bit"
        switch self {
        case .platform, .wow64: return "Windows \(bits)"
        case .vectors: return "AVX / AVX2 · 64-bit"
        case .modules, .modules32: return "Metal libraries · \(bits)"
        case .ddraw, .ddrawx86: return "DirectDraw 2D · \(bits)"
        case .vulkan, .vulkanx86: return "Vulkan device · \(bits)"
        case .dx8: return "DirectX 8 pixels · \(bits)"
        case .present8x86: return "DirectX 8 window · \(bits)"
        case .dx9, .dx9x64: return "DirectX 9 pixels · \(bits)"
        case .present9, .present9x86: return "DirectX 9 window · \(bits)"
        case .dx10, .dx10x86: return "DirectX 10 device · \(bits)"
        case .readback11, .readback11x86: return "DirectX 11 pixels · \(bits)"
        case .present11, .present11x86: return "DirectX 11 window · \(bits)"
        case .readback12: return "DirectX 12 pixels · 64-bit"
        case .present12: return "DirectX 12 window · 64-bit"
        }
    }

    static func selected(for provider: String) -> [Self] {
        switch provider {
        case ExperimentalEngine.legacyID: return allCases
        case ExperimentalEngine.metalID: return [.platform, .vectors, .modules, .ddraw, .dx10, .readback11, .present11, .readback12, .present12]
        case ExperimentalEngine.compatID: return [.platform, .vectors, .ddraw, .dx10, .readback11, .present11]
        default: return []
        }
    }

    func result(_ state: EngineCheckReport.Entry.State, _ detail: String) -> EngineCheckReport.Entry {
        .init(id: rawValue, title: title, state: state, detail: detail)
    }

    func diagnosticArguments(provider: String, host: EngineHost) -> [String] {
        guard self == .vectors, provider == ExperimentalEngine.legacyID,
              host.architecture == "arm64", host.rosettaInstalled,
              EngineProviderManifest.osParts(host.osVersion)?.first == 15 else { return [] }
        return ["--rosetta-15"]
    }

    func evaluate(_ output: String) -> EngineCheckReport.Entry {
        let lines = output.split(whereSeparator: \.isNewline)
        let bits = is32 ? "32" : "64"
        switch self {
        case .platform, .wow64:
            if lines.contains("PASS platform"), lines.contains(where: { $0.hasPrefix("PLATFORM bits=\(bits) page=") }) {
                return result(.passed, "Memory protection and four Windows threads completed.")
            }
        case .vectors:
            let records = lines.filter { $0.hasPrefix("VECTORS ") }
            guard lines.contains("PASS vectors"), records.count == 1 else { break }
            switch records[0] {
            case "VECTORS bits=64 avx=1 avx2=1 win_avx2=1":
                return result(.passed, "AVX and AVX2 calculations matched. Windows reports AVX2.")
            case "VECTORS bits=64 avx=1 avx2=1 win_avx2=1 xsave=0":
                return result(.passed, "AVX and AVX2 worked. Rosetta lacks XSAVE here. Try FEX for 64-bit games that require it.")
            case "VECTORS bits=64 avx=1 avx2=1 win_avx2=0":
                return result(.passed, "AVX and AVX2 worked. Windows does not advertise AVX2 to games.")
            case "VECTORS bits=64 avx=1 avx2=0 win_avx2=0":
                return result(.skipped, "AVX worked. This engine did not expose AVX2.")
            case "VECTORS bits=64 avx=0 avx2=0 win_avx2=0":
                return result(.skipped, "This engine did not expose usable AVX or AVX2 instructions.")
            case "VECTORS bits=64 avx=0 avx2=0 win_avx2=1", "VECTORS bits=64 avx=1 avx2=0 win_avx2=1":
                return result(.failed, "Windows reports AVX2, but the CPU feature checks disagree. AVX2 was not tested.")
            default: break
            }
        case .modules, .modules32:
            if lines.contains(Substring("PASS metal modules " + bits)) {
                return result(.passed, "The graphics libraries and required functions loaded.")
            }
        case .vulkan, .vulkanx86:
            let prefix = "PASS vulkan bits=\(bits) devices="
            if let line = lines.first(where: { $0.hasPrefix(prefix) }),
               let count = UInt32(line.dropFirst(prefix.count)), count > 0 {
                return result(.passed, "Windows found a Vulkan device.")
            }
        case .dx8, .dx9, .dx9x64:
            let api = self == .dx8 ? "dx8" : "dx9"
            if lines.contains(Substring("PASS \(api) readback bits=\(bits) pixels=4096")) {
                return result(.passed, "All 4,096 pixels matched.")
            }
        case .ddraw, .ddrawx86, .present8x86, .present9x86, .present9:
            let api = isDirectDraw ? "ddraw" : (self == .present8x86 ? "dx8" : "dx9")
            if lines.contains(Substring("PASS present \(api) bits=\(bits) frames=4 pixels=24576")) {
                return result(.passed, "All 24,576 pixels matched across four presented frames.")
            }
        case .dx10, .dx10x86:
            if lines.contains("PASS dx10 device") { return result(.passed, "A hardware render target is supported.") }
        case .present11, .present11x86:
            if lines.contains(Substring("PASS present dx11 bits=\(bits) frames=4")) {
                return result(.passed, "Shaders drew four changing frames and presented them.")
            }
        case .present12:
            if lines.contains("PASS present dx12 bits=64 frames=4 pixels=61440") {
                return result(.passed, "All 61,440 pixels matched across four presented frames.")
            }
        case .readback11, .readback11x86, .readback12:
            let api = self == .readback12 ? "dx12" : "dx11"
            let prefix = "PASS readback \(api) bits=\(bits) pixels=153 feature="
            if let line = lines.first(where: { $0.hasPrefix(prefix) }) {
                let levels = ["0xb000": "11_0", "0xb100": "11_1", "0xc000": "12_0", "0xc100": "12_1", "0xc200": "12_2"]
                let level = levels[String(line.dropFirst(prefix.count))]
                if let level { return result(.passed, "All 153 pixels matched. Feature level \(level).") }
            }
        }
        return result(.failed, "The program exited without the expected result.")
    }

    /// Return fixed text or a validated Windows result code, never log fragments.
    func failure(_ log: String, exitCode: Int32?) -> EngineCheckReport.Entry {
        if self == .vectors {
            return result(.failed, "The 64-bit CPU test failed. Games that require AVX or AVX2 may stop at startup.")
        }
        if log.contains("setMeshBytes:length:atIndex:") && log.contains("unrecognized selector") {
            return result(.failed, "The Metal driver lacks mesh commands. " + (is32 ? "32-bit windowed rendering needs a supported GPU." : "Try FEX + DXMT."))
        }
        if (self == .readback12 || self == .present12) && log.contains("Failed to create MTLResidencySet") {
            return result(.failed, "Metal could not allocate a residency set. Try DirectX 11 if the game supports it.")
        }
        if log.contains("Failed to create metal view") {
            return result(.failed, "Wine could not attach a Metal view to the Windows window.")
        }
        if log.contains("GPU_TIMEOUT") { return result(.failed, "The GPU did not finish the test frame in time.") }
        if log.contains("Lost VkDevice") || log.contains("VK_ERROR_DEVICE_LOST") {
            return result(.failed, "The graphics driver lost the device while drawing.")
        }
        if log.contains("DISPLAY_FORMAT_UNSUPPORTED") {
            return result(.skipped, "This test requires a 32-bit display format.")
        }
        if log.contains("SCENE_MISMATCH") { return result(.failed, "The scene was blank or its geometry or colors stopped updating.") }
        if log.contains("PIXEL_MISMATCH") { return result(.failed, "The rendered pixels did not match.") }
        for line in log.split(whereSeparator: \.isNewline)
            where line.hasPrefix("CHECK_FAILED line=") || line.hasPrefix("D3D12_WINDOW_FAILED line=") {
            guard let field = line.split(separator: " ").last, field.hasPrefix("hr=0x"), field.count == 13,
                  let code = UInt32(field.dropFirst(5), radix: 16) else { continue }
            return result(.failed, String(format: "DirectX returned 0x%08X.", code))
        }
        if let exitCode { return result(.failed, "The Windows check exited with code \(exitCode).") }
        return result(.failed, "The Windows check did not finish normally.")
    }

    /// Mullion v0.5 sends mesh-stage data even for vertex-only shaders.
    /// Ask a real encoder about the selector before attempting this path.
    /// No GPU work is submitted.
    static func supportsMeshBytes(_ device: MTLDevice) -> Bool {
        // Some virtual drivers advertise the selector but fail during encoding.
        // Mullion targets the Apple 7 GPU family or later.
        guard device.supportsFamily(.apple7) else { return false }
        let texture = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        texture.usage = .renderTarget
        let pass = MTLRenderPassDescriptor()
        guard let target = device.makeTexture(descriptor: texture), let queue = device.makeCommandQueue(),
              let buffer = queue.makeCommandBuffer() else { return false }
        pass.colorAttachments[0].texture = target
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        defer { encoder.endEncoding() }
        return encoder.responds(to: NSSelectorFromString("setMeshBytes:length:atIndex:"))
    }

    /// The pinned DirectX 12 backend creates a Metal residency set before a device.
    /// Some virtual GPUs can render DirectX 11 but cannot allocate that set.
    @available(macOS 15, *)
    static func supportsResidencySets(_ device: MTLDevice) -> Bool {
        let descriptor = MTLResidencySetDescriptor()
        descriptor.initialCapacity = 1
        return (try? device.makeResidencySet(descriptor: descriptor)) != nil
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
              let resources = ExperimentalEngine.contents?.appendingPathComponent("Resources/Diagnostics") else {
            throw BridgeError("Choose an installed experimental engine in the packaged app to run this check.")
        }
        let programs = try EngineCheckProbe.resources(in: resources, selected: probes)
        let host = EngineHost.current
        let device = MTLCreateSystemDefaultDevice()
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
            for (index, probe) in probes.enumerated() {
                try Task.checkCancellation()
                if probe.requiresGPU && device == nil {
                    entries.append(probe.result(.skipped, "macOS reports no Metal device."))
                    continue
                }
                if probe.isLegacy3DWindow, let device, !device.supportsFamily(.apple7) {
                    entries.append(probe.result(.skipped, "Older 3D drawing stalled on this class of virtual GPU."))
                    continue
                }
                if manifest.usesMullion, !manifest.hasViewportDriver, probe == .present11 || probe == .present11x86,
                   let device, !EngineCheckProbe.supportsMeshBytes(device) {
                    let suggestion = probe.is32 ? "32-bit windowed rendering needs a supported GPU." : "Try FEX + DXMT."
                    entries.append(probe.result(.skipped, "Metal mesh support is limited. " + suggestion))
                    continue
                }
                if probe == .readback12, let device, #available(macOS 15, *),
                   !EngineCheckProbe.supportsResidencySets(device) {
                    entries.append(probe.result(.skipped, "Metal cannot allocate a residency set. Try DirectX 11 if available."))
                    continue
                }
                if let prerequisite = probe.pixelPrerequisite,
                   entries.last(where: { $0.id == prerequisite.rawValue })?.state != .passed {
                    entries.append(probe.result(.skipped, "The corresponding pixel check did not pass."))
                    continue
                }
                guard let program = programs[probe] else { throw BridgeError("A diagnostic file is missing.") }
                progress(.init(phase: "Check \(index + 1) of \(probes.count) · \(probe.title)…"))
                let arguments = [program.path] + probe.diagnosticArguments(provider: manifest.id, host: host)
                let wine = CommandPlan.wine(scratch, arguments: arguments, directDraw2D: probe.isDirectDraw)
                let command = CommandPlan(executable: wine.executable, arguments: wine.arguments, environment: wine.environment,
                                          activity: .runtime, workingDirectory: root)
                do {
                    let output = try await ProcessRunner.run(command, log: isolated.log(probe.rawValue), timeout: 60)
                    entries.append(probe.evaluate(output))
                } catch is CancellationError { throw CancellationError() }
                catch let error as LoggedProcessError {
                    let tail = ProcessRunner.logTail(error.log, maxBytes: 8192)
                    entries.append(probe.failure(tail, exitCode: error.exitCode))
                }
            }
        } catch {
            await isolated.finishDiagnostic()
            throw error
        }
        await isolated.finishDiagnostic()
        try Task.checkCancellation()
        progress(.init(phase: "Rechecking engine files…"))
        guard try requireReadyRuntime() == manifest else {
            throw BridgeError("The engine changed during the check. Inspect the engine before launching a game.")
        }
        return EngineCheckReport(schemaVersion: 1, provider: manifest.id,
            version: EngineProviderManifest.validIdentifier(manifest.version) ? manifest.version : "custom",
            macOS: host.osVersion, metalDeviceAvailable: device != nil, gameplayVerified: false, checks: entries)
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

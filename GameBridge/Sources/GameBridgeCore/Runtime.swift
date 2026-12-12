import Foundation
import CryptoKit
import Darwin

public struct BridgeError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

struct LoggedProcessError: LocalizedError {
    let message: String
    let log: URL
    var exitCode: Int32? = nil
    var errorDescription: String? { message }
}

public struct RuntimeSpec {
    public static let version = "Wine Staging 11.17"
    public static let archiveName = "wine-staging-11.17-macos-x64.tar.xz"
    public static let archiveURL = URL(string: "https://github.com/Gcenx/macOS_Wine_builds/releases/download/11.17/\(archiveName)")!
    public static let sha256 = "aff31fb4ce1a2d769d7c4525664331cad70a8c3a92b587a374f82517532069e2"
    public static let sourceURL = URL(string: "https://github.com/Gcenx/macOS_Wine_builds/releases/tag/11.17")!
    public static let bundleName = "Wine Staging.app"
}

public struct BridgePaths {
    public let root: URL
    public let wineOverride: URL?
    public let shaderCache: URL?
    public let prefixOverride: URL?
    public let providerRoot: URL?
    public init(root: URL, wineOverride: URL? = nil, shaderCache: URL? = nil,
                prefixOverride: URL? = nil, providerRoot: URL? = nil) {
        self.root = root.standardizedFileURL
        self.wineOverride = wineOverride?.standardizedFileURL
        self.shaderCache = shaderCache?.standardizedFileURL
        self.prefixOverride = prefixOverride?.standardizedFileURL
        self.providerRoot = providerRoot?.standardizedFileURL
    }
    public var runtime: URL { providerRoot ?? root.appendingPathComponent("runtimes/wine-staging-11.17") }
    public var providerManifest: EngineProviderManifest? {
        // Resolving a path is passive. Full integrity is checked at service gates.
        guard let manifest = try? EngineProviderManifest.load(at: runtime.appendingPathComponent(EngineProviderManifest.filename)),
              (try? manifest.validated()) != nil else { return nil }
        return manifest
    }
    public var wine: URL { wineOverride ?? runtime.appendingPathComponent(providerManifest?.wineRelativePath ?? "\(RuntimeSpec.bundleName)/Contents/Resources/wine/bin/wine") }
    public var wineserver: URL { runtime.appendingPathComponent(providerManifest?.wineserverRelativePath ?? "\(RuntimeSpec.bundleName)/Contents/Resources/wine/bin/wineserver") }
    public var prefix: URL {
        if let prefixOverride { return prefixOverride }
        let providerID = providerManifest?.id ?? "wine-staging-11.17"
        return root.appendingPathComponent(providerID == "wine-staging-11.17" ? "prefixes/steam" : "prefixes/\(providerID)")
    }
    public var downloads: URL { root.appendingPathComponent("downloads") }
    public var logs: URL { root.appendingPathComponent("logs") }
    public var steam: URL { prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe") }
    public var cs2: URL { prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamapps/common/Counter-Strike Global Offensive/game/bin/win64/cs2.exe") }
    public var prefixReceipt: PrefixReceipt? {
        let file = prefix.appendingPathComponent(".gamebridge-ready")
        guard let data = try? EngineProviderManifest.boundedData(at: file, maxBytes: 65_536),
              let receipt = try? JSONDecoder().decode(PrefixReceipt.self, from: data),
              receipt.schemaVersion == 1, EngineProviderManifest.validIdentifier(receipt.providerID), !receipt.providerVersion.isEmpty else { return nil }
        return receipt
    }
    public var prefixReady: Bool {
        guard let receipt = prefixReceipt,
              receipt.providerID == (providerManifest?.id ?? "wine-staging-11.17"),
              receipt.providerVersion == (providerManifest?.version ?? "11.17"),
              let registry = try? prefix.appendingPathComponent("system.reg").resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              registry.isRegularFile == true, registry.isSymbolicLink != true else { return false }
        return true
    }
    public var steamInstalled: Bool { (try? SteamInstallerPlan.validateExecutable(at: steam)) != nil }
    public var gameInstalled: Bool { FileManager.default.fileExists(atPath: cs2.path) }
    public func prepareDirectories() throws {
        for path in [root, runtime.deletingLastPathComponent(), prefix.deletingLastPathComponent(), downloads, logs] {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        }
    }
}

public enum SteamAction { case open, installCS2, playCS2 }

public enum CommandActivity: String, Codable, Sendable { case system, runtime, steam, game }

public struct RuntimePolicy: Sendable {
    public let safeMode: Bool
    public let allowExperimentalProviders: Bool
    public init(safeMode: Bool = true, allowExperimentalProviders: Bool = false) {
        self.safeMode = safeMode
        self.allowExperimentalProviders = allowExperimentalProviders
    }
    public static var environmentSafeMode: Bool {
        ["1", "true", "yes"].contains(ProcessInfo.processInfo.environment["GAMEBRIDGE_SAFE_MODE"]?.lowercased() ?? "")
    }
    static func isRuntimeExecutable(_ file: URL) -> Bool {
        let name = file.lastPathComponent.lowercased()
        return name == "wine" || name.hasPrefix("wine-") || name == "wine64" || name == "wineserver"
            || name == "steam" || name == "steam.exe" || name.hasSuffix(".exe")
    }
    public func requireExecutionPermission() throws {
        guard !safeMode, !Self.environmentSafeMode else {
            throw BridgeError("Safe mode blocks starting Wine, Steam, installers, and games. Passive inspection and library editing remain available.")
        }
    }
}

/// Configures Apple MetalFX spatial swapchain upscaling in DXMT.
public struct MetalFXUpscalingConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Spatial upscale factor passed to DXMT (`d3d11.metalSpatialUpscaleFactor`),
    /// e.g. `1.5` (2560x1440 -> 3840x2160) or `2.0` (1920x1080 -> 3840x2160).
    public var scaleFactor: Double

    public static let disabled = MetalFXUpscalingConfig(enabled: false, scaleFactor: 1.0)
    public static let quality = MetalFXUpscalingConfig(enabled: true, scaleFactor: 1.5)
    public static let performance = MetalFXUpscalingConfig(enabled: true, scaleFactor: 2.0)

    public init(enabled: Bool = false, scaleFactor: Double = 1.5) {
        self.enabled = enabled
        self.scaleFactor = scaleFactor
    }

    public func validated() throws -> MetalFXUpscalingConfig {
        guard scaleFactor.isFinite, scaleFactor >= 1.0, scaleFactor <= 4.0 else {
            throw BridgeError("MetalFX spatial upscale factor must be between 1.0 and 4.0.")
        }
        return self
    }

    /// Applies MetalFX spatial upscaling variables to a DXMT environment dictionary,
    /// preserving any unrelated `DXMT_CONFIG` entries.
    public func apply(to environment: inout [String: String]) {
        guard enabled else { return }
        let clamped = min(max(scaleFactor.isFinite ? scaleFactor : 1.0, 1.0), 4.0)
        environment["DXMT_METALFX_SPATIAL_SWAPCHAIN"] = "1"
        let formatted = Self.formatScaleFactor(clamped)
        let entry = "d3d11.metalSpatialUpscaleFactor=\(formatted)"
        let existing = environment["DXMT_CONFIG"] ?? ""
        let preserved = existing
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.lowercased().hasPrefix("d3d11.metalspatialupscalefactor=") }
        environment["DXMT_CONFIG"] = (preserved + [entry]).joined(separator: ";")
    }

    private static func formatScaleFactor(_ value: Double) -> String {
        let rounded = String(format: "%.2f", value)
        if rounded.hasSuffix("0") && !rounded.hasSuffix(".0") {
            return String(rounded.dropLast())
        }
        return rounded
    }
}

public struct CommandPlan {
    public let executable: URL
    public let arguments: [String]
    public let environment: [String: String]
    public let activity: CommandActivity
    public let workingDirectory: URL?
    public init(executable: URL, arguments: [String], environment: [String: String], activity: CommandActivity = .system, workingDirectory: URL? = nil) {
        self.workingDirectory = workingDirectory
        self.executable = executable; self.arguments = arguments; self.environment = environment
        self.activity = activity == .system && (environment["WINEPREFIX"] != nil || RuntimePolicy.isRuntimeExecutable(executable))
            ? .runtime : activity
    }
    private static let vulkanEnvironmentKeys = [
        "WINE_VULKAN_MASK_UNSUPPORTED_GEOMETRY_SHADER",
        "WINE_VULKAN_FORCE_FIFO",
        "WINE_VULKAN_FORCE_PRESENT_MODE",
        "WINE_MAC_RETINA_MODE",
        "MESA_VK_WSI_METAL_OPAQUE",
        "GAMEBRIDGE_METALFX_FRAME_GEN",
        "GAMEBRIDGE_PERF_TRACE",
        "GAMEBRIDGE_PERF_TRACE_QUIET",
        "KK_LIGHT_BARRIERS",
        "VKD3D_FEATURE_LEVEL",
        "VKD3D_CONFIG",
        "VKD3D_DISABLE_EXTENSIONS",
        "VKD3D_DEBUG",
    ]

    public static func wine(_ paths: BridgePaths, arguments: [String], metalFX: MetalFXUpscalingConfig? = nil) -> CommandPlan {
        var env = [String: String]()
        for key in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "DISPLAY",
                    "WINE_GAMEBRIDGE_VM_DIAGNOSTICS", "DXMT_FRAME_TELEMETRY_PATH",
                    "DXMT_METALFX_SPATIAL_SWAPCHAIN", "DXMT_CONFIG", "MTL_HUD_ENABLED",
                    "MESA_SHADER_CACHE_SHOW_STATS"] {
            env[key] = ProcessInfo.processInfo.environment[key]
        }
        env["PATH"] = paths.wine.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        env["WINEPREFIX"] = paths.prefix.path
        // Silence noisy Wine stderr logging during normal play; allow opt-in diagnostics.
        env["WINEDEBUG"] = ProcessInfo.processInfo.environment["GAMEBRIDGE_WINEDEBUG"] ?? "-all"
        // Recoverable descriptor warnings can flood disk during CS2 rendering.
        // Keep errors; an already-running Steam session must exit to inherit this.
        env["MVK_CONFIG_LOG_LEVEL"] = "1"
        // Rosetta translates AVX/AVX2 on macOS 15+, but only reports it to programs that ask
        // when this is set; games then take their faster AVX code paths.
        env["ROSETTA_ADVERTISE_AVX"] = "1"
        // Keep Steam's in-game overlay and NVIDIA-only libraries out of game processes: the
        // overlay hooks every frame (a known source of hitches) and there is no NVIDIA GPU.
        env["WINEDLLOVERRIDES"] = "sl.interposer=;gameoverlayrenderer,gameoverlayrenderer64=;nvapi,nvapi64,nvngx="
        // Keep normal rendering quiet even when no custom shader cache was selected.
        env["DXMT_LOG_LEVEL"] = "error"
        if let cache = paths.shaderCache {
            let mesaCache = cache.appendingPathComponent("mesa", isDirectory: true)
            let vkd3dCache = cache.appendingPathComponent("vkd3d", isDirectory: true)
            env["DXMT_SHADER_CACHE_PATH"] = cache.path
            env["MESA_SHADER_CACHE_DIR"] = mesaCache.path
            env["VKD3D_SHADER_CACHE_PATH"] = vkd3dCache.path
        }
        let provider = paths.providerManifest
        if let manifest = provider {
            for (key, value) in manifest.environment {
                env[key] = key == "WINEDLLOVERRIDES" ? mergeDLLOverrides(env[key] ?? "", with: value) : value
            }
            if manifest.dualDXGI {
                // Older native packages suppressed .NET and HTML globally. Only
                // suppress Wine's setup prompts during wineboot.
                if arguments.first != "wineboot" {
                    env["WINEDLLOVERRIDES"] = env["WINEDLLOVERRIDES"]?.split(separator: ";")
                        .filter { $0 != "mscoree,mshtml=" }.joined(separator: ";")
                }
                // A fully named environment override wins over every AppDefaults
                // entry. A wildcard is lower priority than an exact per-exe key.
                let settings = mergeDLLOverrides(env["WINEDLLOVERRIDES"] ?? "", with: "dxgi=;*dxgi=b,n")
                env["WINEDLLOVERRIDES"] = settings.split(separator: ";").filter { $0 != "dxgi=" }.joined(separator: ";")
            }
            for (key, relatives) in manifest.relativeEnvironment {
                env[key] = relatives.map { paths.runtime.appendingPathComponent($0).path }.joined(separator: ":")
            }
            // Rosetta advertising belongs only to a Rosetta provider. Native
            // translation advertises guest features through its own translator
            // and disables AFP/strict vector TSO to avoid Apple Silicon pipeline flushes.
            if !manifest.rosettaRequired {
                env.removeValue(forKey: "ROSETTA_ADVERTISE_AVX")
                env["FEX_HOSTFEATURES"] = "disableafp"
                env["FEX_VECTORTSOENABLED"] = "0"
                env["FEX_MEMCPYSETTSOENABLED"] = "0"
                env["FEX_HALFBARRIERTSOENABLED"] = "1"
                env["FEX_X87REDUCEDPRECISION"] = "1"
            }
        }
        if arguments.first == "wineboot" {
            env["WINEDLLOVERRIDES"] = mergeDLLOverrides(env["WINEDLLOVERRIDES"] ?? "", with: "mscoree,mshtml=")
        }
        if provider?.usesDirectMetal == true {
            // This provider supplies Wine builtins. A DXVK override or a DXMT
            // telemetry path would misrepresent which implementation ran.
            for key in Array(env.keys) where key.hasPrefix("DXMT_") || key.hasPrefix("MESA_")
                || key.hasPrefix("VKD3D_") || key.hasPrefix("MVK_") { env.removeValue(forKey: key) }
        } else {
            for key in vulkanEnvironmentKeys {
                if let value = ProcessInfo.processInfo.environment[key] { env[key] = value }
            }
            metalFX?.apply(to: &env)
        }
        return CommandPlan(executable: paths.wine, arguments: arguments, environment: env, activity: .runtime)
    }
    private static func mergeDLLOverrides(_ base: String, with provider: String) -> String {
        func clauses(_ value: String) -> [(names: [String], mode: String)] {
            value.split(separator: ";").compactMap { clause in
                let pair = clause.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else { return nil }
                let names = pair[0].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                return (names, String(pair[1]))
            }
        }
        func dllKey(_ name: String) -> String {
            let normalized = name.lowercased()
            return normalized.hasSuffix(".dll") ? String(normalized.dropLast(4)) : normalized
        }
        var merged: [(names: [String], mode: String)] = []
        for clause in clauses(base) + clauses(provider) {
            let replacing = Set(clause.names.map(dllKey))
            merged = merged.compactMap { earlier in
                let remaining = earlier.names.filter { !replacing.contains(dllKey($0)) }
                return remaining.isEmpty ? nil : (remaining, earlier.mode)
            }
            if !clause.names.isEmpty { merged.append(clause) }
        }
        return merged.map { $0.names.joined(separator: ",") + "=" + $0.mode }.joined(separator: ";")
    }

    /// Flags that trim idle Steam CEF/background overhead without affecting auth, updates, or game launches.
    public static let steamBaseFlags = ["-nochatui", "-nofriendsui", "-nobigpicture", "-skipstreamingdrivers"]
    /// Additional flag for direct game launches so Steam stays headless instead of rendering the Store/Library UI.
    public static let steamGameFlags = ["-silent"] + steamBaseFlags

    public static func game(_ paths: BridgePaths, profile: GameProfile, install: Bool = false,
                            metalFX: MetalFXUpscalingConfig? = nil) throws -> CommandPlan {
        guard paths.prefixReady, paths.steamInstalled else { throw BridgeError("Set up Steam before launching a game.") }
        let plan = try GameCompatibilityPlan.steam(profile, paths: paths, inspectFiles: !install)
        return plannedGame(paths, profile: profile, plan: plan, install: install, metalFX: metalFX)
    }

    /// Also used by the passive CLI. No cache or prefix is created here.
    public static func plannedGame(_ paths: BridgePaths, profile: GameProfile, plan: GameCompatibilityPlan,
                                   install: Bool = false, metalFX: MetalFXUpscalingConfig? = nil,
                                   log: URL? = nil) -> CommandPlan {
        if install {
            let args = [paths.steam.path] + steamBaseFlags + ["steam://install/\(profile.steamID)"]
            let command = wine(paths, arguments: args)
            return CommandPlan(executable: command.executable, arguments: args, environment: command.environment, activity: .steam)
        }
        let args = [paths.steam.path] + steamGameFlags + ["-applaunch", profile.steamID] + plan.arguments
        let command = configured(paths, arguments: args, plan: plan, metalFX: metalFX)
        var env = command.environment
        if profile.conservativeCPU && env["FEX_VECTORTSOENABLED"] != nil {
            // Keep full guest precision and ordering for games sensitive to the
            // faster native provider defaults. Do not change the game's quality.
            env["FEX_TSOENABLED"] = "1"
            env["FEX_VECTORTSOENABLED"] = "1"
            env["FEX_MEMCPYSETTSOENABLED"] = "1"
            env["FEX_HALFBARRIERTSOENABLED"] = "0"
            env["FEX_X87REDUCEDPRECISION"] = "0"
            env.removeValue(forKey: "FEX_HOSTFEATURES")
        }
        if let log, profile.recordFrames, plan.backend.hasPrefix("dxmt-"), [GameRenderer.dx10, .dx11].contains(plan.renderer) {
            env["DXMT_FRAME_TELEMETRY_PATH"] = log.appendingPathExtension("csv").path
        }
        return CommandPlan(executable: command.executable, arguments: args, environment: env, activity: .game)
    }

    static func configured(_ paths: BridgePaths, arguments: [String], plan: GameCompatibilityPlan,
                           metalFX: MetalFXUpscalingConfig? = nil, directory: URL? = nil) -> CommandPlan {
        let base = wine(paths, arguments: arguments)
        var env = base.environment
        if plan.rule.keepAFP == true && env["FEX_HOSTFEATURES"] == "disableafp" {
            env.removeValue(forKey: "FEX_HOSTFEATURES")
        }
        if paths.providerManifest?.usesDirectMetal == true {
            return CommandPlan(executable: base.executable, arguments: arguments, environment: env,
                               activity: .game, workingDirectory: directory)
        }
        if plan.rule.maskGeometryShader == true && env["WINE_VULKAN_MASK_UNSUPPORTED_GEOMETRY_SHADER"] == nil {
            env["WINE_VULKAN_MASK_UNSUPPORTED_GEOMETRY_SHADER"] = "1"
        }
        // A standalone launch owns the entire process tree. Select its DXGI
        // directly, including for filenames that cannot be registry keys.
        if plan.standaloneProgram && plan.renderer == .dx12 && paths.providerManifest?.dualDXGI == true {
            env["WINEDLLOVERRIDES"] = mergeDLLOverrides(env["WINEDLLOVERRIDES"] ?? "", with: "dxgi=n")
        }
        if [GameRenderer.dx10, .dx11, .automatic].contains(plan.renderer) { metalFX?.apply(to: &env) }
        let root = paths.shaderCache ?? paths.root.appendingPathComponent("shader-cache")
        let cache = root.appendingPathComponent(plan.cacheKey)
        env["DXMT_SHADER_CACHE_PATH"] = cache.appendingPathComponent("dxmt").path
        env["MESA_SHADER_CACHE_DIR"] = cache.appendingPathComponent("mesa").path
        env["VKD3D_SHADER_CACHE_PATH"] = cache.appendingPathComponent("vkd3d").path
        return CommandPlan(executable: base.executable, arguments: arguments, environment: env,
                           activity: .game, workingDirectory: directory)
    }

    public static func steam(_ paths: BridgePaths, action: SteamAction) throws -> CommandPlan {
        guard paths.prefixReady, paths.steamInstalled else { throw BridgeError("Set up Steam before launching a game.") }
        switch action {
        case .open:
            let plan = wine(paths, arguments: [paths.steam.path] + steamBaseFlags)
            return CommandPlan(executable: plan.executable, arguments: plan.arguments, environment: plan.environment, activity: .steam)
        case .installCS2: return try game(paths, profile: .cs2, install: true)
        case .playCS2: return try game(paths, profile: .cs2)
        }
    }
}

public enum ProcessRunner {
    public static let didExitNotification = Notification.Name("GameBridge.ProcessRunner.didExit")
    /// Runs a short system tool and returns its standard output.
    public static func capture(_ path: String, _ arguments: [String], timeout: TimeInterval = 10,
                               maxBytes: Int = 1_048_576) throws -> String {
        guard timeout > 0, maxBytes > 0 else { throw BridgeError("System command limits must be positive.") }
        guard !RuntimePolicy.isRuntimeExecutable(URL(fileURLWithPath: path)) else {
            throw BridgeError("Passive system capture cannot start Wine, Steam, or Windows executables.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C"]
        try process.run()
        let buffer = CaptureBuffer(limit: maxBytes)
        let reader = DispatchGroup()
        reader.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { reader.leave() }
            while let data = try? pipe.fileHandleForReading.read(upToCount: 65_536), !data.isEmpty {
                buffer.append(data)
                if buffer.exceeded { break }
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline, !buffer.exceeded, !Task.isCancelled {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let timedOut = process.isRunning && Date() >= deadline
        if process.isRunning {
            process.terminate()
            let terminationDeadline = Date().addingTimeInterval(0.5)
            while process.isRunning, Date() < terminationDeadline { Thread.sleep(forTimeInterval: 0.01) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        process.waitUntilExit()
        if reader.wait(timeout: .now() + 0.5) != .success { try? pipe.fileHandleForReading.close() }
        try Task.checkCancellation()
        guard !timedOut else { throw BridgeError("The system command exceeded its time limit: \(path).") }
        guard !buffer.exceeded else { throw BridgeError("The system command exceeded its output limit: \(path).") }
        guard process.terminationStatus == 0 else { throw BridgeError("The system command failed with code \(process.terminationStatus): \(path).") }
        return String(decoding: buffer.snapshot(), as: UTF8.self)
    }
    public static func start(_ command: CommandPlan, log: URL) throws -> Process {
        try Task.checkCancellation()
        guard command.activity == .system || !RuntimePolicy.environmentSafeMode else {
            throw BridgeError("GAMEBRIDGE_SAFE_MODE blocks runtime, Steam, and game execution.")
        }
        if command.activity != .system {
            for key in ["DXMT_SHADER_CACHE_PATH", "MESA_SHADER_CACHE_DIR", "VKD3D_SHADER_CACHE_PATH"] {
                if let path = command.environment[key] {
                    try FileManager.default.createDirectory(at: URL(fileURLWithPath: path), withIntermediateDirectories: true)
                }
            }
        }
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle: FileHandle
        do { handle = try FileHandle(forWritingTo: log) }
        catch { throw LoggedProcessError(message: error.localizedDescription, log: log) }
        let process = Process()
        process.executableURL = command.executable
        process.currentDirectoryURL = command.workingDirectory
        process.arguments = command.arguments
        process.environment = command.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle
        process.terminationHandler = { child in
            try? handle.close()
            NotificationCenter.default.post(name: didExitNotification, object: child)
        }
        do {
            try Task.checkCancellation()
            try process.run()
        } catch {
            try? handle.close()
            if error is CancellationError { throw error }
            throw LoggedProcessError(message: "Could not start \(command.executable.lastPathComponent): \(error.localizedDescription)", log: log)
        }
        return process
    }
    public static func run(_ command: CommandPlan, log: URL, timeout: TimeInterval = 60) async throws -> String {
        try Task.checkCancellation()
        let process = try start(command, log: log)
        let deadline = Date().addingTimeInterval(timeout)
        do {
            while process.isRunning {
                try Task.checkCancellation()
                if Date() > deadline {
                    throw LoggedProcessError(message: "The operation did not finish in time. See \(log.lastPathComponent).", log: log)
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        } catch {
            // Cleanup must finish even when the caller's task has been cancelled.
            await Task.detached {
                if process.isRunning {
                    process.terminate()
                    for _ in 0..<20 where process.isRunning { try? await Task.sleep(nanoseconds: 50_000_000) }
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    process.waitUntilExit()
                }
            }.value
            throw error
        }
        try Task.checkCancellation()
        let output = logTail(log, maxBytes: process.terminationStatus == 0 ? 1_048_576 : 8192)
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let reason = process.terminationReason == .exit
                ? "exited with code \(process.terminationStatus)" : "was terminated by signal \(process.terminationStatus)"
            throw LoggedProcessError(message: "The operation \(reason). \(output.suffix(1600))", log: log,
                                     exitCode: process.terminationReason == .exit ? process.terminationStatus : nil)
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// Read the end of a potentially large rendering log with bounded memory and I/O.
    static func logTail(_ file: URL, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return "" }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, (attributes.st_mode & S_IFMT) == S_IFREG,
              attributes.st_size >= 0 else { return "" }
        do {
            let size = UInt64(attributes.st_size)
            try handle.seek(toOffset: size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0)
            let data = try handle.read(upToCount: maxBytes) ?? Data()
            return (size > UInt64(maxBytes) ? "[Earlier log output omitted]\n" : "") + String(decoding: data, as: UTF8.self)
        } catch { return "" }
    }
}

public struct ManagedLaunch {
    public let process: Process
    public let log: URL
    public var failure: String? {
        guard !process.isRunning, process.terminationStatus != 0 else { return nil }
        let output = ProcessRunner.logTail(log, maxBytes: 8192)
        let reason = process.terminationReason == .exit
            ? "exited with code \(process.terminationStatus)" : "was terminated by signal \(process.terminationStatus)"
        let hint = LaunchDiagnosis.hint(for: output).map { " " + $0 } ?? ""
        return "The launcher \(reason).\(hint) Log: \(log.lastPathComponent)\n\(output.suffix(1600))"
    }
    public init(process: Process, log: URL) { self.process = process; self.log = log }
}

private final class CaptureBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var overflow = false
    let limit: Int
    init(limit: Int) { self.limit = limit }
    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        let available = max(0, limit - data.count)
        data.append(chunk.prefix(available))
        if chunk.count > available { overflow = true }
    }
    var exceeded: Bool { lock.lock(); defer { lock.unlock() }; return overflow }
    func snapshot() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}

public enum Download {
    public static func sha256(_ file: URL, maxBytes: Int64 = 4 * 1024 * 1024 * 1024) throws -> String {
        try Task.checkCancellation()
        guard maxBytes > 0 else { throw BridgeError("The checksum size limit must be positive.") }
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw BridgeError("The checksum input could not be opened as a regular file.") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, (attributes.st_mode & S_IFMT) == S_IFREG,
              attributes.st_size >= 0, attributes.st_size <= maxBytes else {
            throw BridgeError("The checksum input is not a bounded regular file.")
        }
        var hash = SHA256()
        var bytes: Int64 = 0
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            bytes += Int64(chunk.count)
            guard bytes <= attributes.st_size, bytes <= maxBytes else {
                throw BridgeError("The checksum input grew while it was being read.")
            }
            hash.update(data: chunk)
        }
        var after = stat()
        guard fstat(descriptor, &after) == 0, bytes == attributes.st_size,
              after.st_size == attributes.st_size,
              after.st_mtimespec.tv_sec == attributes.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == attributes.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == attributes.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == attributes.st_ctimespec.tv_nsec else {
            throw BridgeError("The checksum input changed while it was being read.")
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    public static func fetch(_ source: URL, to destination: URL, expectedHash: String? = nil,
                             allowedHostSuffixes: [String] = [],
                             progress: @escaping @Sendable (RuntimeInstallProgress) -> Void = { _ in }) async throws {
        guard source.scheme == "https", source.host != nil, source.user == nil, source.password == nil,
              DownloadTransfer.allowed(source, suffixes: allowedHostSuffixes) else { throw BridgeError("Downloads must use an approved HTTPS source.") }
        if let expectedHash, !EngineProviderManifest.validSHA256(expectedHash) { throw BridgeError("The download checksum is invalid.") }
        try Task.checkCancellation()
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? destination.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
            throw BridgeError("The download destination must not be a symlink.")
        }
        if let hash = expectedHash, FileManager.default.fileExists(atPath: destination.path),
           try sha256(destination) == hash { return }
        var request = URLRequest(url: source)
        request.timeoutInterval = 300
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".download-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temporary) }
        let transfer = DownloadTransfer(destination: temporary, allowedHostSuffixes: allowedHostSuffixes, progress: progress)
        try await transfer.run(request)
        try Task.checkCancellation()
        if let hash = expectedHash, try sha256(temporary) != hash {
            throw BridgeError("The runtime download did not match its checksum. It has not been installed.")
        }
        try Task.checkCancellation()
        // The temporary is on the destination filesystem. rename preserves the
        // previous download until the complete replacement is ready.
        guard rename(temporary.path, destination.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }
}

private final class DownloadTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let destination: URL
    private let allowedHostSuffixes: [String]
    private let progress: @Sendable (RuntimeInstallProgress) -> Void
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<Void, Error>?
    private var result: Result<Void, Error>?
    private var cancelled = false
    init(destination: URL, allowedHostSuffixes: [String], progress: @escaping @Sendable (RuntimeInstallProgress) -> Void) {
        self.destination = destination; self.allowedHostSuffixes = allowedHostSuffixes; self.progress = progress
    }
    func run(_ request: URLRequest) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                self.continuation = continuation
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForResource = 600
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                self.session = session
                let task = session.downloadTask(with: request)
                self.task = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            self.lock.lock(); self.cancelled = true; let task = self.task; self.lock.unlock()
            task?.cancel()
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map { Self.allowed($0, suffixes: allowedHostSuffixes) } == true ? request : nil)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(.init(phase: "Downloading runtime", completedBytes: totalBytesWritten,
                       totalBytes: totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil))
        if totalBytesWritten > 8_000_000_000 { downloadTask.cancel() }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200,
                  response.url.map({ Self.allowed($0, suffixes: allowedHostSuffixes) }) == true else {
                throw BridgeError("The download failed or redirected outside its approved source. Please try again.")
            }
            try FileManager.default.copyItem(at: location, to: destination)
            lock.lock(); result = .success(()); lock.unlock()
        } catch { lock.lock(); result = .failure(error); lock.unlock() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let completion = continuation
        continuation = nil
        let result = cancelled ? Result<Void, Error>.failure(CancellationError())
            : error.map { Result<Void, Error>.failure($0) } ?? self.result ?? .failure(BridgeError("The download did not produce a file."))
        self.task = nil; self.session = nil
        lock.unlock()
        session.finishTasksAndInvalidate()
        completion?.resume(with: result)
    }
    static func allowed(_ url: URL, suffixes: [String]) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(), url.user == nil, url.password == nil else { return false }
        return suffixes.isEmpty || suffixes.contains { host == $0.lowercased() || host.hasSuffix("." + $0.lowercased()) }
    }
}

public struct BridgeService {
    public let paths: BridgePaths
    public let policy: RuntimePolicy
    public init(paths: BridgePaths, policy: RuntimePolicy = .init()) { self.paths = paths; self.policy = policy }
    public func log(_ name: String) -> URL {
        paths.logs.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))-\(name)-\(UUID().uuidString.prefix(8)).log")
    }
    public func runtimeInspection() -> EngineInspection {
        if let override = paths.wineOverride {
            let inspection = EngineProvider(root: paths.runtime).inspect()
            guard let selected = inspection.wine, selected.standardizedFileURL == override.standardizedFileURL else {
                return EngineInspection(root: paths.runtime, manifest: inspection.manifest, state: .unmanaged,
                                        issues: ["The selected Wine executable is not identified by this provider manifest. Select a verified provider directory."])
            }
            return inspection
        }
        return EngineProvider(root: paths.runtime).inspect()
    }
    /// Deliberately passive: neither this API nor startup checks run --version.
    public func verifyRuntime() async throws -> String {
        try Task.checkCancellation()
        let inspection = runtimeInspection()
        guard let version = inspection.displayVersion else { throw BridgeError(inspection.issues.joined(separator: "\n")) }
        return version
    }
    private var installer: RuntimeInstaller {
        RuntimeInstaller(destination: paths.runtime, downloads: paths.downloads, logs: paths.logs)
    }
    private func validateManagedRuntimeDestination() throws {
        let runtime = try EngineProvider.canonicalPlannedPath(paths.runtime)
        let dataRoot = try EngineProvider.canonicalPlannedPath(paths.root)
        let prefix = try EngineProvider.canonicalPlannedPath(paths.prefix)
        guard runtime != dataRoot, !dataRoot.hasPrefix(runtime + "/"), runtime != prefix,
              !runtime.hasPrefix(prefix + "/"), !prefix.hasPrefix(runtime + "/") else {
            throw BridgeError("The provider directory must be separate from your application data and Steam environment.")
        }
    }
    public func installRuntime(progress: @escaping @Sendable (RuntimeInstallProgress) -> Void = { _ in }) async throws -> String {
        guard paths.wineOverride == nil else { throw BridgeError("Select a provider directory instead of replacing a development Wine executable.") }
        try validateManagedRuntimeDestination()
        _ = try await installer.install(progress: progress)
        return try await verifyRuntime()
    }
    public func repairRuntime(progress: @escaping @Sendable (RuntimeInstallProgress) -> Void = { _ in }) async throws -> String {
        guard paths.wineOverride == nil, runtimeInspection().manifest?.id == "wine-staging-11.17" || paths.providerRoot == nil else {
            throw BridgeError("Repair this provider using its verified package; the standalone Wine package cannot replace a different provider.")
        }
        try validateManagedRuntimeDestination()
        _ = try await installer.install(repair: true, progress: progress)
        return try await verifyRuntime()
    }
    public func rollbackRuntime() throws -> String {
        guard paths.wineOverride == nil else { throw BridgeError("Rollback requires a managed provider directory.") }
        try validateManagedRuntimeDestination()
        let manifest = try installer.rollback()
        return "\(manifest.name) \(manifest.version)"
    }
    public func installProvider(_ spec: RuntimeArchiveSpec, repair: Bool = false,
                                progress: @escaping @Sendable (RuntimeInstallProgress) -> Void = { _ in }) async throws -> String {
        guard paths.wineOverride == nil else { throw BridgeError("Provider installation requires a managed provider directory.") }
        try validateManagedRuntimeDestination()
        _ = try await installer.install(spec, repair: repair, progress: progress)
        return try await verifyRuntime()
    }
    public func installUpdate(_ data: Data, trustedPublicKeys: [Data],
                              progress: @escaping @Sendable (RuntimeInstallProgress) -> Void = { _ in }) async throws -> String {
        let spec = try RuntimeUpdate.verify(data, trustedPublicKeys: trustedPublicKeys)
        guard let current = runtimeInspection().manifest, let candidate = spec.manifest, current.id == candidate.id else {
            throw BridgeError("The signed update does not belong to the selected installed provider. Install a different provider in its own directory.")
        }
        return try await installProvider(spec, progress: progress)
    }
    func requireReadyRuntime() throws -> EngineProviderManifest {
        try policy.requireExecutionPermission()
        let inspection = runtimeInspection()
        guard inspection.canLaunch(allowExperimentalProviders: policy.allowExperimentalProviders), let manifest = inspection.manifest else {
            throw BridgeError(inspection.issues.joined(separator: "\n"))
        }
        return manifest
    }
    public func preparePrefix(stopExistingServer: Bool = true) async throws {
        try await preparePrefix(using: requireReadyRuntime(), stopExistingServer: stopExistingServer)
    }
    func preparePrefix(using manifest: EngineProviderManifest, stopExistingServer: Bool) async throws {
        try policy.requireExecutionPermission()
        try validatePrefixDirectories()
        if paths.prefixReady, (try? verifyPrefixComponents(manifest)) != nil { return }
        try Task.checkCancellation()
        try verifyPrefixOwnership(providerID: manifest.id)
        let environment = CommandPlan.wine(paths, arguments: []).environment
        if FileManager.default.fileExists(atPath: paths.prefix.appendingPathComponent("system.reg").path) {
            if stopExistingServer {
                try await stopPrefixServer(environment: environment)
            } else {
                do { try await waitForPrefixServer(environment: environment, timeout: 5) }
                catch is CancellationError { throw CancellationError() }
                catch { throw BridgeError("Close Steam and any games in this environment, then retry the engine update. \(error.localizedDescription)") }
            }
        }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: paths.prefix, withIntermediateDirectories: true)
        _ = try await ProcessRunner.run(.wine(paths, arguments: ["wineboot", "-u"]), log: log("wineboot"), timeout: 120)
        // Wine's registry files are flushed by wineserver after its clients exit.
        // A successful wineboot exit alone can race the first registry write.
        _ = try await ProcessRunner.run(CommandPlan(executable: paths.wineserver,
                                                   arguments: ["-w"], environment: environment, activity: .runtime), log: log("prefix-flush"), timeout: 120)
        guard FileManager.default.fileExists(atPath: paths.prefix.appendingPathComponent("system.reg").path) else {
            throw BridgeError("Wine did not finish creating the Steam environment.")
        }
        try provisionPrefixComponents(manifest)
        for entry in manifest.registryEntries {
            try Task.checkCancellation()
            var arguments = ["reg", "add", entry.key]
            if let name = entry.valueName, !name.isEmpty { arguments += ["/v", name] } else { arguments.append("/ve") }
            arguments += ["/t", entry.type, "/d", entry.value, "/f"]
            _ = try await ProcessRunner.run(.wine(paths, arguments: arguments), log: log("translator-registry"), timeout: 60)
        }
        // Never manufacture CommonRedist success markers. Only Steam or the
        // real redistributable installer can establish completion.
        if !manifest.registryEntries.isEmpty {
            _ = try await ProcessRunner.run(CommandPlan(executable: paths.wineserver, arguments: ["-w"], environment: environment,
                                                       activity: .runtime), log: log("translator-flush"), timeout: 120)
        }
        try verifyPrefixComponents(manifest)
        try Task.checkCancellation()
        let receipt = PrefixReceipt(schemaVersion: 1, providerID: manifest.id, providerVersion: manifest.version, createdAt: Date())
        try JSONEncoder().encode(receipt).write(to: paths.prefix.appendingPathComponent(".gamebridge-ready"), options: .atomic)
    }

    public func verifyPrefixOwnership(providerID: String) throws {
        let marker = paths.prefix.appendingPathComponent(".gamebridge-ready")
        if FileManager.default.fileExists(atPath: marker.path)
            || (try? marker.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            guard paths.prefixReceipt?.providerID == providerID else {
                throw BridgeError("This environment has an unknown, corrupt, or different-provider receipt. Preserve it and select a new prefix, or explicitly migrate a supported legacy receipt.")
            }
        }
    }
    /// Stops the prefix wineserver during exclusive prefix preparation/repair.
    /// Note: `wineserver -k` terminates Wine clients abruptly; callers must enforce
    /// `SessionManager.requireExclusivePrefix` first so interactive fullscreen games
    /// are not killed mid-Space (which can orphan a macOS `WindowManager Fullscreen Backdrop` Space).
    func stopPrefixServer(environment: [String: String]) async throws {
        let stopLog = log("prefix-stop")
        do {
            _ = try await ProcessRunner.run(CommandPlan(executable: paths.wineserver,
                                                        arguments: ["-k"], environment: environment, activity: .runtime),
                                            log: stopLog, timeout: 30)
        } catch let error as LoggedProcessError where error.exitCode == 1
            && ProcessRunner.logTail(stopLog, maxBytes: 8192).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Wine exits silently with status 1 when there is no server for this prefix.
        }
        // A server that did not stop must not race wineboot or DLL replacement.
        try await waitForPrefixServer(environment: environment, timeout: 30)
    }
    private func waitForPrefixServer(environment: [String: String], timeout: TimeInterval) async throws {
        _ = try await ProcessRunner.run(CommandPlan(executable: paths.wineserver,
                                                   arguments: ["-w"], environment: environment, activity: .runtime),
                                        log: log("prefix-wait"), timeout: timeout)
    }
    private func validatePrefixDirectories() throws {
        for relative in ["", "drive_c", "drive_c/windows", "drive_c/windows/system32", "drive_c/windows/syswow64"] {
            let directory = relative.isEmpty ? paths.prefix : paths.prefix.appendingPathComponent(relative)
            let values = try? directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard values?.isSymbolicLink != true, values?.isDirectory != false else {
                throw BridgeError("The prefix contains a redirected or invalid directory: \(directory.path).")
            }
        }
    }
    private func provisionPrefixComponents(_ manifest: EngineProviderManifest) throws {
        try validatePrefixDirectories()
        let provider = EngineProvider(root: paths.runtime)
        let fm = FileManager.default
        for component in manifest.installedComponents {
            try Task.checkCancellation()
            let source = try provider.containedFile(component.sourcePath)
            let target = paths.prefix.appendingPathComponent(component.targetPath)
            let expected = manifest.components.first { $0.path == component.sourcePath }!.sha256
            let targetValues = try? target.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            if targetValues?.isSymbolicLink != true, targetValues?.isRegularFile == true,
               (try? Download.sha256(target, maxBytes: 512 * 1024 * 1024)) == expected { continue }
            let temporary = target.deletingLastPathComponent().appendingPathComponent(".gamebridge-dll-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: temporary) }
            try fm.copyItem(at: source, to: temporary)
            guard try Download.sha256(temporary) == expected else { throw BridgeError("The translator DLL copy failed verification.") }
            try Task.checkCancellation()
            var originalBackup: URL?
            if fm.fileExists(atPath: target.path) || (try? target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                let backup = paths.prefix.appendingPathComponent(".gamebridge-original-dlls/\(UUID().uuidString)/\(target.lastPathComponent)")
                try fm.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: target, to: backup)
                originalBackup = backup
            }
            do { try fm.moveItem(at: temporary, to: target) }
            catch {
                if let originalBackup { try? fm.moveItem(at: originalBackup, to: target) }
                throw error
            }
        }
    }
    private func verifyPrefixComponents(_ manifest: EngineProviderManifest) throws {
        for component in manifest.installedComponents {
            let target = paths.prefix.appendingPathComponent(component.targetPath)
            let expected = manifest.components.first { $0.path == component.sourcePath }!.sha256
            guard (try? target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
                  (try? Download.sha256(target, maxBytes: 512 * 1024 * 1024)) == expected else {
                throw BridgeError("The prefix translator differs from its provider: \(component.targetPath). Prepare this environment to repair the translator.")
            }
        }
        if !manifest.registryEntries.isEmpty {
            let data = try EngineProviderManifest.boundedData(at: paths.prefix.appendingPathComponent("system.reg"), maxBytes: 32_000_000)
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            var section = ""
            var defaultValues: [String: String] = [:]
            for line in lines {
                if line.hasPrefix("["), let end = line.firstIndex(of: "]") {
                    section = String(line[line.index(after: line.startIndex)..<end])
                } else if line.hasPrefix("@=") {
                    defaultValues[section] = String(line.dropFirst(2))
                }
            }
            for entry in manifest.registryEntries {
                let section = entry.key.dropFirst(5).replacingOccurrences(of: "\\", with: "\\\\")
                guard defaultValues[section] == "\"\(entry.value)\"" else {
                    throw BridgeError("The prefix translator registry does not configure \(entry.value). Prepare this environment before launching.")
                }
            }
        }
    }
    public func installSteam(silent: Bool = false,
                             progress: @escaping @Sendable (RuntimeInstallProgress) -> Void = { _ in }) async throws -> ManagedLaunch {
        try policy.requireExecutionPermission()
        try await preparePrefix()
        guard !paths.steamInstalled else { throw BridgeError("Steam is already installed in this environment.") }
        let manifest = try requireReadyRuntime()
        if !manifest.rosettaRequired {
            return try await installSteamWin64Direct(progress: progress)
        }
        let installer = paths.downloads.appendingPathComponent("SteamSetup.exe")
        try await Download.fetch(SteamInstallerPlan.sourceURL, to: installer, allowedHostSuffixes: ["steamstatic.com"], progress: progress)
        try SteamInstallerPlan.validateExecutable(at: installer)
        try Task.checkCancellation()
        _ = try requireReadyRuntime()
        let output = log("steam-installer")
        let arguments = [installer.path] + (silent ? ["/S"] : [])
        return ManagedLaunch(process: try ProcessRunner.start(.wine(paths, arguments: arguments), log: output), log: output)
    }

    /// Native ARM64 providers cannot run 32-bit SteamSetup.exe on macOS (sub-4 GB address space is
    /// unavailable to ARM64 processes). Instead, download and SHA-256-verify Valve's official 64-bit
    /// Windows Steam client packages directly from steamstatic.com, extract them into the prefix,
    /// and launch 64-bit steam.exe.
    private func installSteamWin64Direct(progress: @escaping @Sendable (RuntimeInstallProgress) -> Void) async throws -> ManagedLaunch {
        let fm = FileManager.default
        let cacheDir = paths.downloads.appendingPathComponent("steam-win64", isDirectory: true)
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
            try await Download.fetch(pkg.url, to: destination, expectedHash: pkg.sha256, allowedHostSuffixes: ["steamstatic.com"]) { update in
                let current = baseCompleted + (update.completedBytes ?? 0)
                progress(.init(phase: phase, completedBytes: min(current, totalBytes), totalBytes: totalBytes))
            }
            completedBytes += pkg.size
            progress(.init(phase: phase, completedBytes: completedBytes, totalBytes: totalBytes))
            downloadedArchives.append((pkg, destination))
        }

        let steamDir = paths.steam.deletingLastPathComponent()
        let staging = steamDir.deletingLastPathComponent().appendingPathComponent(".steam-install-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        for (index, (pkg, archive)) in downloadedArchives.enumerated() {
            try Task.checkCancellation()
            progress(.init(phase: "Extracting Steam (\(index + 1)/\(downloadedArchives.count))",
                           completedBytes: Int64(index), totalBytes: Int64(downloadedArchives.count)))
            try SteamWin64Manifest.validateAndExtractZip(archive, to: staging)
            _ = pkg
        }

        let packageDir = staging.appendingPathComponent("package", isDirectory: true)
        try fm.createDirectory(at: packageDir, withIntermediateDirectories: true)
        try manifestData.write(to: packageDir.appendingPathComponent("steam_client_win64.manifest"), options: .atomic)

        let stagedSteamExe = staging.appendingPathComponent("steam.exe")
        try SteamInstallerPlan.validateExecutable(at: stagedSteamExe)

        try Self.publishSteamClient(from: staging, into: steamDir)

        try Task.checkCancellation()
        let providerManifest = try requireReadyRuntime()
        try requirePreparedPrefix(providerManifest)
        progress(.init(phase: "Launching Steam"))
        let output = log("steam")
        return ManagedLaunch(process: try ProcessRunner.start(CommandPlan.steam(paths, action: .open), log: output), log: output)
    }
    /// Publish the verified client into an empty or interrupted installation.
    /// Only package paths are visited. Publish steam.exe last so an interrupted merge is retryable.
    static func publishSteamClient(from staging: URL, into steamDir: URL) throws {
        let fm = FileManager.default
        let executable = steamDir.appendingPathComponent("steam.exe")
        guard (try? SteamInstallerPlan.validateExecutable(at: executable)) == nil else {
            throw BridgeError("Steam is already installed in this environment.")
        }
        let values = try? steamDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isSymbolicLink != true, values?.isDirectory != false else {
            throw BridgeError("The Steam installation path must be a regular directory.")
        }
        try fm.createDirectory(at: steamDir, withIntermediateDirectories: true)

        func install(_ source: URL, at target: URL) throws {
            try Task.checkCancellation()
            let sourceValues = try source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            let targetValues = try? target.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard sourceValues.isSymbolicLink != true, targetValues?.isSymbolicLink != true else {
                throw BridgeError("The Steam client package overlaps a redirected path: \(target.lastPathComponent).")
            }
            if sourceValues.isDirectory == true {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                    try install(child, at: target.appendingPathComponent(child.lastPathComponent))
                }
            } else if sourceValues.isRegularFile == true {
                if targetValues?.isRegularFile == true {
                    _ = try fm.replaceItemAt(target, withItemAt: source)
                } else {
                    try fm.moveItem(at: source, to: target)
                }
            } else {
                throw BridgeError("The Steam client package contains an unsupported file.")
            }
        }

        for item in try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil) {
            let name = item.lastPathComponent.lowercased()
            guard !["steam.exe", "steamapps", "config", "userdata"].contains(name), !name.hasPrefix("ssfn") else { continue }
            try install(item, at: steamDir.appendingPathComponent(item.lastPathComponent))
        }
        try install(staging.appendingPathComponent("steam.exe"), at: executable)
    }

    public func launch(_ action: SteamAction) async throws -> ManagedLaunch {
        switch action {
        case .installCS2: return try await launchGame(.cs2, install: true)
        case .playCS2: return try await launchGame(.cs2)
        case .open: break
        }
        let manifest = try requireReadyRuntime()
        try requirePreparedPrefix(manifest)
        let output = log("steam")
        return ManagedLaunch(process: try ProcessRunner.start(CommandPlan.steam(paths, action: action), log: output), log: output)
    }
    public static func gameLaunchIssue(_ profile: GameProfile, install: Bool = false, providerID: String?,
                                       graphicsCapabilities: [String]?) -> String? {
        if profile.compatibility.status == .unsupported {
            return "\(profile.title) is marked unsupported by this profile. \(profile.compatibility.evidence)"
        }
        if let selected = profile.engineID, let providerID, selected != providerID {
            return "\(profile.title) requests provider \(selected). Select that provider before launching."
        }
        if !install, let graphicsCapabilities {
            return GameCompatibilityPlan.requirementIssue(profile, capabilities: graphicsCapabilities)
        }
        return nil
    }

    public func launchGame(_ profile: GameProfile, install: Bool = false,
                           metalFX: MetalFXUpscalingConfig? = nil, directory: URL? = nil) async throws -> ManagedLaunch {
        if let issue = Self.gameLaunchIssue(profile, install: install, providerID: nil, graphicsCapabilities: nil) {
            throw BridgeError(issue)
        }
        let manifest = try requireReadyRuntime()
        try requirePreparedPrefix(manifest)
        guard paths.steamInstalled else { throw BridgeError("Set up Steam before launching a game.") }
        if let issue = Self.gameLaunchIssue(profile, install: install, providerID: manifest.id, graphicsCapabilities: manifest.graphicsCapabilities) {
            throw BridgeError(issue)
        }
        let plan = try GameCompatibilityPlan.steam(profile, paths: paths, directory: directory, inspectFiles: !install)
        let output = log("game-\(profile.steamID)")
        let command = CommandPlan.plannedGame(paths, profile: profile, plan: plan, install: install,
                                              metalFX: try metalFX?.validated(), log: output)
        if !install { try await prepareGame(plan, provider: manifest) }
        return ManagedLaunch(process: try ProcessRunner.start(command, log: output), log: output)
    }

    /// Passive receipt, directory, translator-file and registry validation.
    /// This does not create or repair a prefix, or start external processes.
    public func verifyPreparedPrefix() throws {
        guard let manifest = paths.providerManifest else {
            throw BridgeError("Select an identified provider before checking its prepared environment.")
        }
        try requirePreparedPrefix(manifest)
    }
    private func requirePreparedPrefix(_ manifest: EngineProviderManifest) throws {
        guard paths.prefixReady, let receipt = paths.prefixReceipt,
              receipt.providerID == manifest.id, receipt.providerVersion == manifest.version else {
            throw BridgeError("Prepare this provider's own environment before opening Steam or a game. Unknown or outdated prefix receipts cannot authorize a launch.")
        }
        try validatePrefixDirectories()
        try verifyPrefixComponents(manifest)
    }
    /// Explicit, passive conversion for the exact legacy marker this application
    /// wrote. It never infers ownership for a native or unknown environment.
    public func migrateLegacyPrefixReceipt() throws {
        let inspection = runtimeInspection()
        guard let manifest = inspection.manifest, manifest.id == "wine-staging-11.17", manifest.version == "11.17",
              inspection.state == .ready || inspection.state == .incompatible else {
            throw BridgeError("Legacy receipt migration requires the verified Wine Staging 11.17 provider.")
        }
        try validatePrefixDirectories()
        let marker = paths.prefix.appendingPathComponent(".gamebridge-ready")
        let data = try EngineProviderManifest.boundedData(at: marker, maxBytes: 128)
        let registry = try? paths.prefix.appendingPathComponent("system.reg").resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "Wine Staging 11.17",
              registry?.isRegularFile == true, registry?.isSymbolicLink != true else {
            throw BridgeError("The prefix does not have a recognized legacy receipt. Its contents have been preserved.")
        }
        let backup = paths.prefix.appendingPathComponent(".gamebridge-ready.legacy-\(UUID().uuidString)")
        try Task.checkCancellation()
        try FileManager.default.copyItem(at: marker, to: backup)
        let receipt = PrefixReceipt(schemaVersion: 1, providerID: manifest.id, providerVersion: manifest.version, createdAt: Date())
        try Task.checkCancellation()
        try JSONEncoder().encode(receipt).write(to: marker, options: .atomic)
    }
}

public struct PrefixReceipt: Codable, Equatable {
    public let schemaVersion: Int
    public let providerID: String
    public let providerVersion: String
    public let createdAt: Date
}

public enum SteamInstallerPlan {
    public static let sourceURL = URL(string: "https://cdn.akamai.steamstatic.com/client/installer/SteamSetup.exe")!
    public static func command(paths: BridgePaths, silent: Bool = false) -> CommandPlan {
        CommandPlan.wine(paths, arguments: [paths.downloads.appendingPathComponent("SteamSetup.exe").path] + (silent ? ["/S"] : []))
    }
    /// This checks transport/layout only. Valve's installer remains responsible
    /// for installation and authentication; no credentials are read by the app.
    public static func validateExecutable(at file: URL) throws {
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (512...1_000_000_000).contains(size) else {
            throw BridgeError("The Steam download is not a bounded regular Windows installer.")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 64), header.count == 64, header.prefix(2) == Data([0x4d, 0x5a]) else {
            throw BridgeError("The Steam download is not a Windows installer.")
        }
        let offset = UInt64(header[60]) | UInt64(header[61]) << 8 | UInt64(header[62]) << 16 | UInt64(header[63]) << 24
        guard offset >= 64, offset + 4 <= UInt64(size) else { throw BridgeError("The Steam installer has an invalid executable header.") }
        try handle.seek(toOffset: offset)
        guard try handle.read(upToCount: 4) == Data([0x50, 0x45, 0, 0]) else { throw BridgeError("The Steam installer executable header is invalid.") }
    }
}

/// Parses Valve's official 64-bit Windows Steam client manifest (`steam_client_win64`)
/// so native ARM64 providers can install 64-bit Steam without executing 32-bit SteamSetup.exe.
public struct SteamWin64Manifest: Equatable, Sendable {
    public static let baseURL = URL(string: "https://client-update.fastly.steamstatic.com/")!
    public static let manifestURL = URL(string: "https://client-update.fastly.steamstatic.com/steam_client_win64")!

    public struct Package: Equatable, Sendable {
        public let name: String
        public let file: String
        public let size: Int64
        public let sha256: String
        public var url: URL { SteamWin64Manifest.baseURL.appendingPathComponent(file) }
    }

    public let version: String
    public let packages: [Package]

    public static func parse(_ text: String) throws -> SteamWin64Manifest {
        var version = ""
        var packages: [Package] = []
        var currentSection: String?
        var fields: [String: String] = [:]
        var depth = 0

        func flushSection() throws {
            guard let section = currentSection else { return }
            defer { currentSection = nil; fields = [:] }
            guard section != "steamchina" else { return }
            guard let file = fields["file"], let sizeText = fields["size"], let sha2 = fields["sha2"] else { return }
            guard let size = Int64(sizeText), size > 0, size <= 1_000_000_000 else {
                throw BridgeError("The Steam manifest package \(section) has an invalid size.")
            }
            guard EngineProviderManifest.validSHA256(sha2.lowercased()) else {
                throw BridgeError("The Steam manifest package \(section) has an invalid SHA-256 checksum.")
            }
            guard !file.isEmpty, !file.contains("/"), !file.contains("\\"), file != ".", file != "..",
                  file.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }) else {
                throw BridgeError("The Steam manifest package \(section) has an unsafe filename.")
            }
            packages.append(Package(name: section, file: file, size: size, sha256: sha2.lowercased()))
        }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("//") { continue }
            if line == "{" { depth += 1; continue }
            if line == "}" {
                if depth == 2 { try flushSection() }
                depth = max(0, depth - 1)
                continue
            }
            let quoted = quotedTokens(in: line)
            if depth == 1 && quoted.count == 2 {
                if quoted[0] == "version" { version = quoted[1] }
            } else if depth == 1 && quoted.count == 1 {
                currentSection = quoted[0]
                fields = [:]
            } else if depth == 2 && quoted.count == 2 && currentSection != nil {
                fields[quoted[0]] = quoted[1]
            }
        }
        guard !version.isEmpty, !packages.isEmpty else {
            throw BridgeError("The 64-bit Steam client manifest is incomplete.")
        }
        return SteamWin64Manifest(version: version, packages: packages)
    }

    private static func quotedTokens(in line: String) -> [String] {
        var tokens: [String] = []
        var index = line.startIndex
        while index < line.endIndex {
            if line[index] == "\"" {
                let start = line.index(after: index)
                var end = start
                while end < line.endIndex && line[end] != "\"" { end = line.index(after: end) }
                guard end < line.endIndex else { break }
                tokens.append(String(line[start..<end]))
                index = line.index(after: end)
            } else {
                index = line.index(after: index)
            }
        }
        return tokens
    }

    public static func validateAndExtractZip(_ archive: URL, to destination: URL) throws {
        // Valve's Windows Steam ZIPs use backslashes ('\') as path separators.
        // Normalize '\' -> '/', reject traversal/drive/symlink entries, and extract safely.
        let script = """
        import os, stat, sys, zipfile
        archive_path, dest_root = sys.argv[1], os.path.realpath(sys.argv[2])
        with zipfile.ZipFile(archive_path, 'r') as zf:
            for info in zf.infolist():
                raw = info.filename
                mode = info.external_attr >> 16
                if stat.S_ISLNK(mode):
                    raise SystemExit(f"The Steam archive contains an unsupported symlink: {raw}")
                norm = raw.replace('\\\\', '/')
                if norm.startswith('/') or ':' in norm:
                    raise SystemExit(f"The Steam archive contains an unsafe path: {raw}")
                parts = [p for p in norm.split('/') if p and p != '.']
                if any(p == '..' for p in parts):
                    raise SystemExit(f"The Steam archive contains a traversal path: {raw}")
                if not parts:
                    continue
                target = os.path.realpath(os.path.join(dest_root, *parts))
                if target != dest_root and not target.startswith(dest_root + os.sep):
                    raise SystemExit(f"The Steam archive escapes its destination: {raw}")
                if norm.endswith('/') or info.is_dir():
                    os.makedirs(target, exist_ok=True)
                else:
                    os.makedirs(os.path.dirname(target), exist_ok=True)
                    with zf.open(info, 'r') as src, open(target, 'wb') as dst:
                        while True:
                            chunk = src.read(1024 * 1024)
                            if not chunk:
                                break
                            dst.write(chunk)
        """
        _ = try ProcessRunner.capture("/usr/bin/python3", ["-c", script, archive.path, destination.path], timeout: 120, maxBytes: 1_048_576)
    }
}

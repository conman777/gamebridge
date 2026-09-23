import Foundation
import CryptoKit

public struct BridgeError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct RuntimeSpec {
    public static let version = "Wine Staging 11.17"
    public static let archiveName = "wine-staging-11.17-osx64.tar.xz"
    public static let archiveURL = URL(string: "https://github.com/Gcenx/macOS_Wine_builds/releases/download/11.17/\(archiveName)")!
    public static let sha256 = "aff31fb4ce1a2d769d7c4525664331cad70a8c3a92b587a374f82517532069e2"
    public static let sourceURL = URL(string: "https://github.com/Gcenx/macOS_Wine_builds/releases/tag/11.17")!
    public static let bundleName = "Wine Staging.app"
}

public struct BridgePaths {
    public let root: URL
    public let wineOverride: URL?
    public let shaderCache: URL?
    public init(root: URL, wineOverride: URL? = nil, shaderCache: URL? = nil) {
        self.root = root.standardizedFileURL
        self.wineOverride = wineOverride?.standardizedFileURL
        self.shaderCache = shaderCache?.standardizedFileURL
    }
    public var runtime: URL { root.appendingPathComponent("runtimes/wine-staging-11.17") }
    public var wine: URL { wineOverride ?? runtime.appendingPathComponent("\(RuntimeSpec.bundleName)/Contents/Resources/wine/bin/wine") }
    public var prefix: URL { root.appendingPathComponent("prefixes/steam") }
    public var downloads: URL { root.appendingPathComponent("downloads") }
    public var logs: URL { root.appendingPathComponent("logs") }
    public var steam: URL { prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe") }
    public var cs2: URL { prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamapps/common/Counter-Strike Global Offensive/game/bin/win64/cs2.exe") }
    public var prefixReady: Bool { FileManager.default.fileExists(atPath: prefix.appendingPathComponent(".gamebridge-ready").path) }
    public var steamInstalled: Bool { FileManager.default.fileExists(atPath: steam.path) }
    public var gameInstalled: Bool { FileManager.default.fileExists(atPath: cs2.path) }
    public func prepareDirectories() throws {
        for path in [root, runtime.deletingLastPathComponent(), prefix.deletingLastPathComponent(), downloads, logs] {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        }
    }
}

public enum SteamAction { case open, installCS2, playCS2 }

public struct CommandPlan {
    public let executable: URL
    public let arguments: [String]
    public let environment: [String: String]
    public init(executable: URL, arguments: [String], environment: [String: String]) {
        self.executable = executable; self.arguments = arguments; self.environment = environment
    }
    public static func wine(_ paths: BridgePaths, arguments: [String]) -> CommandPlan {
        var env = [String: String]()
        for key in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "DISPLAY"] {
            env[key] = ProcessInfo.processInfo.environment[key]
        }
        env["PATH"] = paths.wine.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        env["WINEPREFIX"] = paths.prefix.path
        env["WINEDEBUG"] = "-all,err+all"
        // Recoverable descriptor warnings can flood disk during CS2 rendering.
        // Keep errors; an already-running Steam session must exit to inherit this.
        env["MVK_CONFIG_LOG_LEVEL"] = "1"
        if let cache = paths.shaderCache {
            env["DXMT_SHADER_CACHE_PATH"] = cache.path
            env["DXMT_LOG_LEVEL"] = "error"
        }
        return CommandPlan(executable: paths.wine, arguments: arguments, environment: env)
    }
    public static func game(_ paths: BridgePaths, profile: GameProfile, install: Bool = false) throws -> CommandPlan {
        guard paths.prefixReady, paths.steamInstalled else { throw BridgeError("Set up Steam before launching a game.") }
        var args = [paths.steam.path]
        if install {
            args.append("steam://install/\(profile.steamID)")
        } else {
            args += ["-applaunch", profile.steamID]
            if profile.id == GameProfile.cs2.id { args += ["+fps_max", "120"] }
        }
        return wine(paths, arguments: args)
    }
    public static func steam(_ paths: BridgePaths, action: SteamAction) throws -> CommandPlan {
        guard paths.prefixReady, paths.steamInstalled else { throw BridgeError("Set up Steam before launching a game.") }
        var args = [paths.steam.path]
        switch action {
        case .open: break
        case .installCS2: args.append("steam://install/730")
        case .playCS2: args += ["-applaunch", "730"]
        }
        return wine(paths, arguments: args)
    }
}

public enum ProcessRunner {
    public static func start(_ command: CommandPlan, log: URL) throws -> Process {
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        let process = Process()
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = command.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle
        process.terminationHandler = { _ in try? handle.close() }
        do { try process.run() } catch { try? handle.close(); throw error }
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
                    throw BridgeError("The operation did not finish in time. See \(log.lastPathComponent).")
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
        let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        guard process.terminationStatus == 0 else {
            throw BridgeError("The operation exited with code \(process.terminationStatus). \(output.suffix(1600))")
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct ManagedLaunch {
    public let process: Process
    public let log: URL
    public var failure: String? {
        guard !process.isRunning, process.terminationStatus != 0 else { return nil }
        let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return "The launcher exited with code \(process.terminationStatus). Log: \(log.lastPathComponent)\n\(output.suffix(1600))"
    }
    public init(process: Process, log: URL) { self.process = process; self.log = log }
}

public enum Download {
    public static func sha256(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    public static func fetch(_ source: URL, to destination: URL, expectedHash: String? = nil) async throws {
        if let hash = expectedHash, FileManager.default.fileExists(atPath: destination.path),
           try sha256(destination) == hash { return }
        var request = URLRequest(url: source)
        request.timeoutInterval = 300
        let (temporary, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https" else { throw BridgeError("The download failed. Please try again.") }
        if let hash = expectedHash, try sha256(temporary) != hash {
            throw BridgeError("The runtime download did not match its checksum. It has not been installed.")
        }
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.moveItem(at: temporary, to: destination)
    }
}

public struct BridgeService {
    public let paths: BridgePaths
    public init(paths: BridgePaths) { self.paths = paths }
    public func log(_ name: String) -> URL {
        paths.logs.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))-\(name)-\(UUID().uuidString.prefix(8)).log")
    }
    public func verifyRuntime() async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: paths.wine.path) else { throw BridgeError("Install the Wine runtime first.") }
        return try await ProcessRunner.run(.wine(paths, arguments: ["--version"]), log: log("runtime"), timeout: 20)
    }
    public func installRuntime() async throws -> String {
        try paths.prepareDirectories()
        if FileManager.default.isExecutableFile(atPath: paths.wine.path) { return try await verifyRuntime() }
        let archive = paths.downloads.appendingPathComponent(RuntimeSpec.archiveName)
        try await Download.fetch(RuntimeSpec.archiveURL, to: archive, expectedHash: RuntimeSpec.sha256)
        let staging = paths.runtime.deletingLastPathComponent().appendingPathComponent(".install-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        _ = try await ProcessRunner.run(CommandPlan(executable: URL(fileURLWithPath: "/usr/bin/tar"),
                  arguments: ["-xf", archive.path, "-C", staging.path], environment: ["PATH": "/usr/bin:/bin"]), log: log("extract"))
        guard FileManager.default.isExecutableFile(atPath: staging.appendingPathComponent("\(RuntimeSpec.bundleName)/Contents/Resources/wine/bin/wine").path) else {
            throw BridgeError("The runtime archive has an unexpected layout.")
        }
        try FileManager.default.moveItem(at: staging, to: paths.runtime)
        return try await verifyRuntime()
    }
    public func preparePrefix() async throws {
        _ = try await verifyRuntime()
        if paths.prefixReady { return }
        try FileManager.default.createDirectory(at: paths.prefix, withIntermediateDirectories: true)
        _ = try await ProcessRunner.run(.wine(paths, arguments: ["wineboot", "-u"]), log: log("wineboot"), timeout: 120)
        // Wine's registry files are flushed by wineserver after its clients exit.
        // A successful wineboot exit alone can race the first registry write.
        let environment = CommandPlan.wine(paths, arguments: []).environment
        _ = try await ProcessRunner.run(CommandPlan(executable: paths.wine.deletingLastPathComponent().appendingPathComponent("wineserver"),
                                                   arguments: ["-w"], environment: environment), log: log("prefix-flush"), timeout: 120)
        guard FileManager.default.fileExists(atPath: paths.prefix.appendingPathComponent("system.reg").path) else {
            throw BridgeError("Wine did not finish creating the Steam environment.")
        }
        try Data("Wine Staging 11.17\n".utf8).write(to: paths.prefix.appendingPathComponent(".gamebridge-ready"), options: .atomic)
    }
    public func installSteam(silent: Bool = false) async throws -> ManagedLaunch {
        try await preparePrefix()
        let installer = paths.downloads.appendingPathComponent("SteamSetup.exe")
        try await Download.fetch(URL(string: "https://cdn.akamai.steamstatic.com/client/installer/SteamSetup.exe")!, to: installer)
        let handle = try FileHandle(forReadingFrom: installer)
        defer { try? handle.close() }
        guard try handle.read(upToCount: 2) == Data([0x4d, 0x5a]) else { throw BridgeError("The Steam download is not a Windows installer.") }
        let output = log("steam-installer")
        let arguments = [installer.path] + (silent ? ["/S"] : [])
        return ManagedLaunch(process: try ProcessRunner.start(.wine(paths, arguments: arguments), log: output), log: output)
    }
    public func launch(_ action: SteamAction) throws -> ManagedLaunch {
        let output = log("steam")
        return ManagedLaunch(process: try ProcessRunner.start(CommandPlan.steam(paths, action: action), log: output), log: output)
    }
    public func launchGame(_ profile: GameProfile, install: Bool = false) throws -> ManagedLaunch {
        let output = log("game-\(profile.steamID)")
        return ManagedLaunch(process: try ProcessRunner.start(CommandPlan.game(paths, profile: profile, install: install), log: output), log: output)
    }
}

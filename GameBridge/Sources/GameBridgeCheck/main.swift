import Foundation
import GameBridgeCore

@main struct Check {
    static let usage = """
    GameBridge diagnostics (passive unless --execute is supplied)
      gamebridge-check catalog
      gamebridge-check status <data-directory> [--provider-root PATH] [--prefix PATH]
      gamebridge-check library <data-directory>
      gamebridge-check plan <steam-id> <data-directory> [--install] [--provider-root PATH] [--prefix PATH] [--game-dir PATH]
      gamebridge-check inspect-exe <program.exe|goggame-ID.info|game.item> <data-directory> [--game-dir PATH] [--provider-root PATH] [--renderer dx11] [--share-with setup.exe]
      gamebridge-check run-exe <program.exe> <data-directory> --provider-root PATH --execute [--renderer dx11] [--share-with setup.exe]
      gamebridge-check telemetry <frames.csv>
      gamebridge-check update-plan <signed-update.json> <public-key-base64.txt>
      gamebridge-check check-engine <data-directory> --provider-root PATH --execute --allow-experimental
      gamebridge-check install-engine <provider-id> <data-directory> --execute --allow-experimental
      gamebridge-check install-provider <signed-update.json> <public-key-base64.txt> <data-directory> --execute
      gamebridge-check <install-runtime|prepare|install-steam|install-steam-silent|open-steam|play-cs2> <data-directory> --execute
      gamebridge-check network
    Use --report with plan or inspect-exe for a limited compatibility report without local paths or arguments.
    Experimental execution requires --allow-experimental alongside --execute.

    Status and plan never start Wine, Steam or a game and never create prefixes.
    GAMEBRIDGE_SAFE_MODE=1 overrides --execute. Network is an explicit advisory UDP test.
    """
    static func main() async {
        do { try await run(Array(CommandLine.arguments.dropFirst())) }
        catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }
    static func printJSON(_ object: Any) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
    static func option(_ name: String, in args: inout [String]) throws -> String? {
        guard let index = args.firstIndex(of: name) else { return nil }
        guard index + 1 < args.count, !args[index + 1].hasPrefix("--") else { throw BridgeError("\(name) requires a path.") }
        let value = args[index + 1]; args.removeSubrange(index...index + 1)
        guard !args.contains(name) else { throw BridgeError("\(name) may only be specified once.") }
        return value
    }
    static func sessionManager(_ paths: BridgePaths) throws -> SessionManager {
        let manager = SessionManager(url: paths.root.appendingPathComponent("sessions.json"))
        try manager.refresh()
        return manager
    }
    static func requireNoUnresolvedSessions(_ paths: BridgePaths) throws {
        guard try !sessionManager(paths).hasBlockingSession() else {
            throw BridgeError("Resolve active or unverified requests in the app before changing the environment or runtime.")
        }
    }
    static func requestAuxiliary(_ title: String, paths: BridgePaths,
                                 action: () async throws -> ManagedLaunch) async throws -> ManagedLaunch {
        let manager = try sessionManager(paths)
        let reservation = try manager.reserveAuxiliary(title: title, providerID: paths.providerManifest?.id, prefix: paths.prefix)
        do {
            let launch = try await action()
            _ = try manager.registerAuxiliary(launch: launch, reservationID: reservation.id)
            return launch
        } catch {
            try? manager.recordLaunchFailure(sessionID: reservation.id, error: error)
            throw error
        }
    }
    static func run(_ input: [String]) async throws {
        var args = input
        if args.isEmpty || args == ["--help"] || args == ["help"] { print(usage); return }
        let reportOnly = args.contains("--report"); args.removeAll { $0 == "--report" }
        let execute = args.contains("--execute"); args.removeAll { $0 == "--execute" }
        let experimental = args.contains("--allow-experimental")
        args.removeAll { $0 == "--allow-experimental" }
        let install = args.contains("--install"); args.removeAll { $0 == "--install" }
        let providerRoot = try option("--provider-root", in: &args).map { URL(fileURLWithPath: $0) }
        let prefix = try option("--prefix", in: &args).map { URL(fileURLWithPath: $0) }
        let folder = try option("--game-dir", in: &args).map { URL(fileURLWithPath: $0) }
        let shareWith = try option("--share-with", in: &args).map { URL(fileURLWithPath: $0) }
        let requestedRenderer = try option("--renderer", in: &args)
        guard !args.isEmpty else { throw BridgeError(usage) }
        let command = args.removeFirst()
        guard !args.contains(where: { $0.hasPrefix("--") }) else { throw BridgeError("Unknown option.\n\(usage)") }
        guard !reportOnly || (!execute && !install && ["plan", "inspect-exe"].contains(command)),
              folder == nil || ["plan", "inspect-exe"].contains(command),
              (shareWith == nil && requestedRenderer == nil) || ["inspect-exe", "run-exe"].contains(command) else { throw BridgeError(usage) }
        if command == "check-engine" {
            guard args.count == 1, execute, experimental, !install, let providerRoot, prefix == nil else {
                throw BridgeError(usage)
            }
            let policy = RuntimePolicy(safeMode: false, allowExperimentalProviders: true)
            try policy.requireExecutionPermission()
            let paths = BridgePaths(root: URL(fileURLWithPath: args[0]), providerRoot: providerRoot)
            let lock = try DataRootLock(root: paths.root)
            defer { withExtendedLifetime(lock) {} }
            try requireNoUnresolvedSessions(paths)
            let report = try await BridgeService(paths: paths, policy: policy).checkEngine()
            print(try report.text())
            if report.checks.contains(where: { $0.state == .failed }) { throw BridgeError("One or more engine checks failed.") }
            return
        }
        if command == "install-engine" {
            guard args.count == 2, experimental, execute, !install, prefix == nil, providerRoot == nil,
                  ExperimentalEngine.choices.contains(args[0]) else { throw BridgeError(usage) }
            try RuntimePolicy(safeMode: false, allowExperimentalProviders: experimental).requireExecutionPermission()
            let root = URL(fileURLWithPath: args[1]).standardizedFileURL
            let lock = try DataRootLock(root: root)
            defer { withExtendedLifetime(lock) {} }
            try requireNoUnresolvedSessions(BridgePaths(root: root))
            let version = try await ExperimentalEngine.install(in: root, providerID: args[0]) { _ in }
            try printJSON(["provider": args[0], "version": version, "gameplayVerified": false])
            return
        }
        if command == "telemetry" {
            guard args.count == 1 else { throw BridgeError(usage) }
            let report = try FrameTelemetryReport.parse(fileAt: URL(fileURLWithPath: args[0]))
            try printJSON(JSONSerialization.jsonObject(with: JSONEncoder().encode(report)))
            return
        }
        if command == "inspect-exe" || command == "run-exe" {
            guard args.count == 2, prefix == nil, !install,
                  let renderer = GameRenderer(rawValue: requestedRenderer ?? "automatic") else { throw BridgeError(usage) }
            let file = URL(fileURLWithPath: args[0]).standardizedFileURL
            guard command == "inspect-exe" || file.pathExtension.lowercased() == "exe",
                  folder == nil || file.pathExtension.lowercased() == "item" else { throw BridgeError(usage) }
            var program = try LocalGameImport.read(file, epicGameDirectory: folder)
            program.renderer = renderer
            if let shareWith { program.environmentAnchor = shareWith.standardizedFileURL }
            let paths = BridgePaths(root: URL(fileURLWithPath: args[1]), providerRoot: providerRoot).standalone(program.environmentAnchor)
            if command == "inspect-exe" {
                let plan = try program.preview(paths: paths)
                if reportOnly { print(try plan.communityReport()); return }
                try printJSON(["passive": true, "executed": false, "prefix": paths.prefix.path,
                    "executable": program.executable.path, "workingDirectory": program.directory.path,
                    "source": program.source ?? "Local", "importNote": program.importNote ?? "",
                    "compatibilityPlan": try JSONSerialization.jsonObject(with: JSONEncoder().encode(plan))])
                return
            }
            guard providerRoot != nil else { throw BridgeError("Supply --provider-root to run an executable.") }
            let service = BridgeService(paths: paths, policy: RuntimePolicy(safeMode: !execute, allowExperimentalProviders: experimental))
            try service.policy.requireExecutionPermission()
            let lock = try DataRootLock(root: paths.root)
            defer { withExtendedLifetime(lock) {} }
            let manager = try sessionManager(paths)
            let reservation = try manager.reserveAuxiliary(title: SessionManager.programTitle,
                providerID: paths.providerManifest?.id, prefix: paths.prefix)
            let launch: ManagedLaunch
            do {
                launch = try await service.launchProgram(program)
                try manager.registerAuxiliary(launch: launch, reservationID: reservation.id)
            } catch {
                try? manager.recordLaunchFailure(sessionID: reservation.id, error: error)
                throw error
            }
            launch.process.waitUntilExit()
            try manager.refresh()
            guard launch.process.terminationReason == .exit && launch.process.terminationStatus == 0 else {
                throw BridgeError(launch.failure ?? "The standalone program terminated unexpectedly.")
            }
            try printJSON(["exited": true, "log": launch.log.path, "gameplayVerified": false])
            return
        }
        if command == "catalog" {
            guard args.isEmpty else { throw BridgeError(usage) }
            try printJSON(GameCatalog.starterGames.map {
                ["steamID": $0.id, "title": $0.profile.title, "genre": $0.profile.genre ?? "",
                 "compatibility": $0.profile.compatibility.status.rawValue, "storeURL": $0.storeURL.absoluteString,
                 "requirements": $0.installationNote, "requiredGraphicsCapabilities": $0.profile.requiredGraphicsCapabilities,
                 "nativeMacAvailable": $0.nativeMacAvailable, "tags": $0.tags] as [String: Any]
            }); return
        }
        if command == "network" {
            guard args.isEmpty else { throw BridgeError(usage) }
            let report = NetworkCheck.run()
            print(report.summary)
            print(String(format: "interface %@ (%@), MTU %d, test packet rejected: %@, median %.1f ms, p95 %.1f ms, worst %.1f ms, spikes %.1f%%, unanswered %.1f%%",
                         report.interface, report.kind, report.mtu, report.largePacketsBlocked ? "yes" : "no",
                         report.median ?? -1, report.percentile(95) ?? -1, report.worst ?? -1, report.spikePercent, report.lossPercent))
            exit(report.level == .unknown ? 2 : report.level == .blocking ? 1 : 0)
        }
        if command == "update-plan" || command == "install-provider" {
            guard args.count == (command == "update-plan" ? 2 : 3) else { throw BridgeError(usage) }
            let keyText = try String(contentsOfFile: args[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let key = Data(base64Encoded: keyText), key.count == 32 else { throw BridgeError("The trusted public key must be 32-byte Ed25519, encoded as base64.") }
            let update = try RuntimeUpdate.verify(Data(contentsOf: URL(fileURLWithPath: args[0])), trustedPublicKeys: [key])
            if command == "update-plan" {
                try printJSON(["passive": true, "archiveURL": update.archiveURL.absoluteString,
                               "sha256": update.sha256, "providerID": update.manifest?.id ?? "",
                               "version": update.manifest?.version ?? "", "installed": false]); return
            }
            let service = BridgeService(paths: BridgePaths(root: URL(fileURLWithPath: args[2]), prefixOverride: prefix,
                                                           providerRoot: providerRoot), policy: RuntimePolicy(safeMode: !execute, allowExperimentalProviders: experimental))
            try service.policy.requireExecutionPermission()
            let lock = try DataRootLock(root: service.paths.root)
            defer { withExtendedLifetime(lock) {} }
            try requireNoUnresolvedSessions(service.paths)
            print(try await service.installProvider(update)); return
        }
        let gameID: String?
        if command == "plan" {
            guard args.count == 2 else { throw BridgeError(usage) }
            gameID = args.removeFirst()
        } else { gameID = nil }
        guard args.count == 1 else { throw BridgeError(usage) }
        let paths = BridgePaths(root: URL(fileURLWithPath: args[0]), prefixOverride: prefix, providerRoot: providerRoot)
        let service = BridgeService(paths: paths, policy: RuntimePolicy(safeMode: !execute, allowExperimentalProviders: experimental))
        let writesState = ["install-runtime", "prepare", "install-steam", "install-steam-silent", "open-steam", "play-cs2"]
        var lock: DataRootLock?
        if writesState.contains(command) {
            try service.policy.requireExecutionPermission()
            lock = try DataRootLock(root: paths.root)
        }
        defer { withExtendedLifetime(lock) {} }
        switch command {
        case "status":
            let inspection = service.runtimeInspection()
            try printJSON(["passive": true, "provider": inspection.manifest?.id ?? "unmanaged",
                           "runtimeState": inspection.state.rawValue, "issues": inspection.issues,
                           "minimumOS": inspection.manifest?.effectiveMinimumOS ?? "unknown",
                           "graphics": inspection.manifest?.graphicsCapabilities ?? [],
                           "integrityChecked": inspection.state == .ready, "gameplayVerified": false, "executionEnabled": false,
                           "prefixMarkerPresent": paths.prefixReady, "steamExecutablePresent": paths.steamInstalled])
        case "library":
            let games = try GameLibraryStore(url: paths.root.appendingPathComponent("library.json")).load()
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(games), as: UTF8.self))
        case "plan":
            guard let gameID else { throw BridgeError(usage) }
            let fallback = try GameProfile(steamID: gameID, title: "Steam app \(gameID)")
            let library = try GameLibraryStore(url: paths.root.appendingPathComponent("library.json")).load()
            let profile = library.first { $0.id == fallback.id } ?? GameCatalog.entry(steamID: gameID)?.profile ?? fallback
            var directory = folder
            if !install && directory == nil {
                let settings = try BridgeSettingsStore(url: paths.root.appendingPathComponent("settings.json")).load()
                let roots = settings.libraryRoots.map { URL(fileURLWithPath: $0) } + [paths.steam.deletingLastPathComponent()]
                let game = GameInstallationDiscovery.inspectWindows(profile: profile, libraryRoots: roots)
                if game.isInstalled, let path = game.directory { directory = URL(fileURLWithPath: path) }
            }
            let compatibility = try GameCompatibilityPlan.steam(profile, paths: paths, directory: directory, inspectFiles: !install)
            if reportOnly { print(try compatibility.communityReport()); return }
            let plan = CommandPlan.plannedGame(paths, profile: profile, plan: compatibility, install: install)
            let inspection = service.runtimeInspection()
            var blockers = inspection.state == .ready ? [] : inspection.issues
            if inspection.state == .ready && !inspection.canLaunch(allowExperimentalProviders: experimental) {
                blockers.append("Experimental provider launches require --allow-experimental.")
            }
            if !paths.prefixReady { blockers.append("The selected engine has no matching prepared prefix receipt.") }
            else {
                do { try service.verifyPreparedPrefix() }
                catch { blockers.append(error.localizedDescription) }
            }
            if !paths.steamInstalled { blockers.append("Steam is not installed in the selected prefix.") }
            if let issue = BridgeService.gameLaunchIssue(profile, install: install, providerID: inspection.manifest?.id,
                                                       graphicsCapabilities: inspection.manifest?.graphicsCapabilities ?? []) {
                blockers.append(issue)
            }
            if !install {
                for blocker in compatibility.blockers where !blockers.contains(blocker) { blockers.append(blocker) }
            }
            let keys = Set(["WINEPREFIX", "WINEDEBUG", "WINEDLLPATH", "WINEDLLOVERRIDES", "WINELOADERNOEXEC", "DXMT_SHADER_CACHE_PATH", "MESA_SHADER_CACHE_DIR", "VKD3D_SHADER_CACHE_PATH", "DXMT_LOG_LEVEL", "ROSETTA_ADVERTISE_AVX"])
            try printJSON(["passive": true, "executable": plan.executable.path, "arguments": plan.arguments,
                           "environment": plan.environment.filter { keys.contains($0.key) },
                           "providerState": inspection.state.rawValue, "issues": inspection.issues, "launchBlockers": blockers,
                           "compatibilityPlan": try JSONSerialization.jsonObject(with: JSONEncoder().encode(compatibility)),
                           "requiredGraphicsCapabilities": profile.requiredGraphicsCapabilities,
                           "prefixMarkerPresent": paths.prefixReady, "steamExecutablePresent": paths.steamInstalled,
                           "compatibility": GameCatalog.compatibility(for: profile, providerID: inspection.manifest?.id).status.rawValue,
                           "executed": false])
        case "install-runtime":
            try service.policy.requireExecutionPermission(); try requireNoUnresolvedSessions(paths)
            print(try await service.installRuntime())
        case "prepare":
            try service.policy.requireExecutionPermission(); try requireNoUnresolvedSessions(paths)
            let manager = try sessionManager(paths)
            let reservation = try manager.reserveAuxiliary(title: "Prepare Steam environment", providerID: paths.providerManifest?.id, prefix: paths.prefix)
            do {
                try await service.preparePrefix(); try manager.finishTracking(sessionID: reservation.id)
                print("Steam environment created")
            } catch {
                try? manager.recordLaunchFailure(sessionID: reservation.id, error: error); throw error
            }
        case "install-steam", "install-steam-silent":
            try service.policy.requireExecutionPermission()
            let launch = try await requestAuxiliary("Install Steam", paths: paths) {
                try await service.installSteam(silent: command == "install-steam-silent")
            }
            print("Steam installer request PID: \(launch.process.processIdentifier). Completion remains unconfirmed.")
        case "open-steam":
            try service.policy.requireExecutionPermission()
            let launch = try await requestAuxiliary("Open Steam", paths: paths) { try await service.launch(.open) }
            print("Steam request PID: \(launch.process.processIdentifier). Steam state remains unconfirmed.")
        case "play-cs2":
            try service.policy.requireExecutionPermission()
            let manager = try sessionManager(paths), providerID = paths.providerManifest?.id, selectedPrefix = paths.prefix
            let reservation = try manager.reserve(profile: .cs2, providerID: providerID, prefix: selectedPrefix)
            do {
                let launch = try await service.launchGame(.cs2)
                _ = try manager.register(launch, profile: .cs2, providerID: providerID, prefix: selectedPrefix, reservationID: reservation.id)
                print("Steam game request PID: \(launch.process.processIdentifier). Gameplay remains unconfirmed.")
            } catch {
                try? manager.recordLaunchFailure(sessionID: reservation.id, error: error); throw error
            }
        case "stop-steam":
            throw BridgeError("Stop Steam through its own client or the app instance that owns the launcher. This diagnostic does not adopt another session.")
        case "open-steam-software":
            throw BridgeError("Browser experiments remain separate bounded development tools, not a release launch default.")
        default: throw BridgeError("Unknown command.\n\(usage)")
        }
    }
}

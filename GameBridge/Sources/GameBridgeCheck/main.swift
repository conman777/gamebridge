import Foundation
import GameBridgeCore

@main struct Check {
    static let usage = """
    GameBridge diagnostics (passive unless --execute is supplied)
      gamebridge-check catalog
      gamebridge-check status <data-directory> [--provider-root PATH] [--prefix PATH]
      gamebridge-check library <data-directory>
      gamebridge-check plan <steam-id> <data-directory> [--install] [--provider-root PATH] [--prefix PATH]
      gamebridge-check update-plan <signed-update.json> <public-key-base64.txt>
      gamebridge-check install-provider <signed-update.json> <public-key-base64.txt> <data-directory> --execute
      gamebridge-check <install-runtime|prepare|install-steam|install-steam-silent|open-steam|play-cs2> <data-directory> --execute
      gamebridge-check network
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
        let execute = args.contains("--execute"); args.removeAll { $0 == "--execute" }
        let experimental = args.contains("--allow-experimental")
        args.removeAll { $0 == "--allow-experimental" }
        let install = args.contains("--install"); args.removeAll { $0 == "--install" }
        let providerRoot = try option("--provider-root", in: &args).map { URL(fileURLWithPath: $0) }
        let prefix = try option("--prefix", in: &args).map { URL(fileURLWithPath: $0) }
        guard !args.isEmpty else { throw BridgeError(usage) }
        let command = args.removeFirst()
        guard !args.contains(where: { $0.hasPrefix("--") }) else { throw BridgeError("Unknown option.\n\(usage)") }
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
                           "integrityChecked": inspection.state == .ready, "gameplayVerified": false, "executionEnabled": false,
                           "prefixMarkerPresent": paths.prefixReady, "steamExecutablePresent": paths.steamInstalled])
        case "library":
            let games = try GameLibraryStore(url: paths.root.appendingPathComponent("library.json")).load()
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(games), as: UTF8.self))
        case "plan":
            guard let gameID else { throw BridgeError(usage) }
            let profile: GameProfile
            if let catalog = GameCatalog.entry(steamID: gameID) { profile = catalog.profile }
            else { profile = try GameProfile(steamID: gameID, title: "Steam app \(gameID)") }
            var arguments = [paths.steam.path]
            if install {
                arguments += CommandPlan.steamBaseFlags
                arguments.append("steam://install/\(profile.steamID)")
            } else {
                arguments += CommandPlan.steamGameFlags
                arguments += ["-applaunch", profile.steamID]
                arguments += profile.launchArguments
            }
            let plan = CommandPlan.wine(paths, arguments: arguments)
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
            if !install {
                let capabilities = inspection.manifest?.graphicsCapabilities ?? []
                if capabilities.isEmpty { blockers.append("No provisioned graphics backend is identified.") }
                else if !profile.requiredGraphicsCapabilities.isEmpty,
                        Set(profile.requiredGraphicsCapabilities).isDisjoint(with: capabilities) {
                    blockers.append("The profile requires a graphics API this provider does not provision.")
                }
            }
            let keys = Set(["WINEPREFIX", "WINEDEBUG", "WINEDLLPATH", "WINEDLLOVERRIDES", "WINELOADERNOEXEC", "DXMT_SHADER_CACHE_PATH", "DXMT_LOG_LEVEL", "ROSETTA_ADVERTISE_AVX"])
            try printJSON(["passive": true, "executable": plan.executable.path, "arguments": plan.arguments,
                           "environment": plan.environment.filter { keys.contains($0.key) },
                           "providerState": inspection.state.rawValue, "issues": inspection.issues, "launchBlockers": blockers,
                           "requiredGraphicsCapabilities": profile.requiredGraphicsCapabilities,
                           "prefixMarkerPresent": paths.prefixReady, "steamExecutablePresent": paths.steamInstalled,
                           "compatibility": profile.compatibility.status.rawValue, "executed": false])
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
            let launch = try await requestAuxiliary("Open Steam", paths: paths) { try service.launch(.open) }
            print("Steam request PID: \(launch.process.processIdentifier). Steam state remains unconfirmed.")
        case "play-cs2":
            try service.policy.requireExecutionPermission()
            let manager = try sessionManager(paths), providerID = paths.providerManifest?.id, selectedPrefix = paths.prefix
            let reservation = try manager.reserve(profile: .cs2, providerID: providerID, prefix: selectedPrefix)
            do {
                let launch = try service.launchGame(.cs2)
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

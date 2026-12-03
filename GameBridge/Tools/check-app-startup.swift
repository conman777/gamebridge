import Foundation
import GameBridgeCore

/// A data-only model check. It does not construct a SwiftUI App, view or window.
@main struct AppStartupCheck {
    @MainActor static func main() {
        do { try check() }
        catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }
    @MainActor static func check() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.contains("--demo"), arguments.contains("--safe-mode"),
              ProcessInfo.processInfo.environment["GAMEBRIDGE_SAFE_MODE"] == "1" else {
            throw BridgeError("This checker requires an isolated demo and forced safe mode.")
        }
        let allowed = ["Library", "Installed", "Setup", "Failure", "Offline"]
        guard let option = arguments.firstIndex(of: "--demo-scenario"), option + 1 < arguments.count,
              allowed.contains(arguments[option + 1]) else {
            throw BridgeError("Select one of the five synthetic demo scenarios.")
        }
        let expectedScenario = arguments[option + 1]
        let temporaryRoot = FileManager.default.temporaryDirectory.standardizedFileURL
        let artifacts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build-artifacts").standardizedFileURL
        guard let temporaryPath = ProcessInfo.processInfo.environment["TMPDIR"],
              temporaryRoot == URL(fileURLWithPath: temporaryPath).standardizedFileURL,
              temporaryRoot.path.hasPrefix(artifacts.path + "/"),
              temporaryRoot.resolvingSymlinksInPath() == temporaryRoot,
              (try? temporaryRoot.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw BridgeError("Before model startup, TMPDIR must select a real owned artifact directory.")
        }
        let model = BridgeModel()
        let data = model.dataRoot.standardizedFileURL
        guard data.deletingLastPathComponent() == temporaryRoot,
              data.lastPathComponent.hasPrefix("GameBridge-Preview-"),
              (try? data.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
            throw BridgeError("The demo did not select a new private temporary data directory.")
        }
        defer { try? FileManager.default.removeItem(at: data) }
        guard model.demoMode, model.safeMode, model.settings.safeMode,
              model.demoScenario == expectedScenario, !model.canLaunch, !model.canPrepareSteam,
              model.games.count == 4, model.sessions.isEmpty,
              !model.libraryLoadFailed, !model.settingsLoadFailed,
              model.games.allSatisfy({ $0.compatibility.status == .untested }),
              model.selectedGame?.id == model.games.first?.id,
              Set(model.installations.keys) == Set(model.games.map(\.id)) else {
            throw BridgeError("The app model did not preserve synthetic startup and launch-disabled invariants.")
        }
        guard model.runtimeDetected == (expectedScenario == "Installed"),
              model.prefixReady == (expectedScenario == "Installed"),
              model.steamInstalled == (expectedScenario == "Installed"),
              model.busy == (expectedScenario == "Setup"),
              (model.problem != nil) == (expectedScenario == "Failure") else {
            throw BridgeError("The synthetic scenario did not expose its expected model state.")
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: data.path)
        guard Set(names) == ["library.json"],
              try model.libraryStore.load() == model.games else {
            throw BridgeError("Demo startup wrote unexpected data or failed to preserve its profiles.")
        }
        if expectedScenario == "Offline" {
            guard model.installations.values.allSatisfy({ $0.state == .unavailable }) else {
                throw BridgeError("The offline scenario did not retain unavailable installation state.")
            }
        }
        let report: [String: Any] = ["result": "PASS", "scope": "Headless app-model startup only",
            "scenario": model.demoScenario, "syntheticProfiles": model.games.count,
            "safeMode": model.safeMode, "canLaunch": model.canLaunch,
            "appWindowCreated": false, "runtimeExecuted": false, "steamOrGameExecuted": false,
            "guiVerified": false, "priorApplicationRegistrationCrashResolved": false]
        let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: json, as: UTF8.self))
    }
}

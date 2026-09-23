import Foundation
import GameBridgeCore

@main struct Check {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.count == 2 else {
            print("Usage: gamebridge-check <status|install-runtime|prepare|install-steam|install-steam-silent|open-steam|open-steam-software|stop-steam|play-cs2> <data-directory>")
            exit(2)
        }
        let paths = BridgePaths(root: URL(fileURLWithPath: args[1]))
        let service = BridgeService(paths: paths)
        do {
            try paths.prepareDirectories()
            switch args[0] {
            case "status":
                print("Runtime: \(try await service.verifyRuntime())")
                print("Environment ready: \(paths.prefixReady); Steam installed: \(paths.steamInstalled); CS2 installed: \(paths.gameInstalled)")
            case "install-runtime": print(try await service.installRuntime())
            case "prepare": try await service.preparePrefix(); print("Steam environment created")
            case "install-steam": print("Steam installer PID: \(try await service.installSteam().process.processIdentifier)")
            case "install-steam-silent":
                let launch = try await service.installSteam(silent: true)
                print("Steam installer PID: \(launch.process.processIdentifier)")
                let deadline = Date().addingTimeInterval(120)
                while launch.process.isRunning && Date() < deadline { try await Task.sleep(nanoseconds: 250_000_000) }
                if let failure = launch.failure { throw BridgeError(failure) }
                guard paths.steamInstalled else { throw BridgeError("Steam installation has not completed. Log: \(launch.log.path)") }
                print("Steam executable installed: \(paths.steam.path)")
            case "open-steam": print("Steam PID: \(try service.launch(.open).process.processIdentifier)")
            case "stop-steam":
                let plan = try CommandPlan.steam(paths, action: .open)
                _ = try await ProcessRunner.run(CommandPlan(executable: plan.executable, arguments: plan.arguments + ["-shutdown"], environment: plan.environment), log: service.log("steam-shutdown"), timeout: 30)
                print("Steam shutdown requested")
            case "open-steam-software":
                let plan = try CommandPlan.steam(paths, action: .open)
                let process = try ProcessRunner.start(CommandPlan(executable: plan.executable, arguments: plan.arguments + ["-cef-disable-gpu", "-cef-disable-gpu-compositing"], environment: plan.environment), log: service.log("steam-software"))
                print("Steam software-browser request PID: \(process.processIdentifier)")
            case "play-cs2": print("Steam launch request PID: \(try service.launch(.playCS2).process.processIdentifier)")
            default: throw BridgeError("Unknown command")
            }
        } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }
}

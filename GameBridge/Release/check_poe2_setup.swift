import Foundation

/// Only tiny synthetic directories on the build host. Never starts an installed app.
@main enum SetupCheck {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let mac = root.appendingPathComponent("Mac/steamapps")
        let game = mac.appendingPathComponent("common/Path of Exile 2")
        let windows = root.appendingPathComponent("Windows/steamapps")
        let target = windows.appendingPathComponent("common/Path of Exile 2")
        let file = "Bundles2/Data/a.bundle.bin"
        let manifest = Data(#""AppState" { "appid" "2694490" "installdir" "Path of Exile 2" "StateFlags" "4" }"#.utf8)
        let original = Data("example".utf8)
        try fm.createDirectory(at: game.appendingPathComponent("Bundles2/Data"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: game.appendingPathComponent("PathOfExileClient.app"), withIntermediateDirectories: false)
        try manifest.write(to: mac.appendingPathComponent(PoE2Setup.manifest))
        try original.write(to: game.appendingPathComponent(file))
        try original.write(to: game.appendingPathComponent("Bundles2/Data/ignore.exe"))
        try fm.createSymbolicLink(at: game.appendingPathComponent("Bundles2/link.bundle.bin"), withDestinationURL: game.appendingPathComponent(file))
        precondition(PoE2Setup.windowsInstallation(roots: [mac, windows]).state == .notInstalled)
        try PoE2Setup.stage(source: game, apps: windows) { _ in }
        let cloned = try Data(contentsOf: target.appendingPathComponent(file))
        precondition(cloned == original)
        precondition(!fm.fileExists(atPath: windows.appendingPathComponent(PoE2Setup.manifest).path))
        for excluded in ["PathOfExileClient.app", "Bundles2/link.bundle.bin", "Bundles2/Data/ignore.exe"] {
            precondition(!fm.fileExists(atPath: target.appendingPathComponent(excluded).path))
        }
        try Data("changed".utf8).write(to: target.appendingPathComponent(file))
        let source = try Data(contentsOf: game.appendingPathComponent(file))
        precondition(source == original)
        do {
            try PoE2Setup.stage(source: game, apps: windows) { _ in }
            fatalError("Unexpected overwrite")
        } catch let error as BridgeError { precondition(error.message.contains("already has game files")) }
        try manifest.write(to: windows.appendingPathComponent(PoE2Setup.manifest))
        precondition(PoE2Setup.windowsInstallation(roots: [windows]).state == .unavailable)
        print("Shared data cloned independently. Mac-only, incomplete and existing installations were protected.")
    }
}

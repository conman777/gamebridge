import Foundation

/// Reuse the published alpha's provider, never its launcher or any installed user data.
public enum ExperimentalEngine {
    public static let id = "native-wine-fex-dxmt"
    private static let archive = URL(string: "https://github.com/conman777/gamebridge/releases/download/v0.3.0-alpha.1/GameBridge-0.3.0-alpha.1-arm64.zip")!
    private static let digest = "9f32e5021e1cfe1e2b468fbd1b2c0d5ef6e7793bc9e8899b9644d0f73544ddf3"

    public static func install(in root: URL, progress: @escaping @Sendable (RuntimeInstallProgress) -> Void) async throws -> String {
        let fm = FileManager.default
        let parent = root.appendingPathComponent("runtimes")
        let destination = parent.appendingPathComponent(id)
        let canonicalRoot = try EngineProvider.canonicalPath(root)
        guard try EngineProvider.canonicalPlannedPath(parent) == canonicalRoot + "/runtimes",
              !fm.fileExists(atPath: destination.path) else {
            throw BridgeError("The engine folder already exists or is redirected. Check the provider in Settings.")
        }
        let stage = parent.appendingPathComponent(".install-\(UUID().uuidString)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let zip = stage.appendingPathComponent("alpha.zip")
        try await Download.fetch(archive, to: zip, expectedHash: digest,
                                 allowedHostSuffixes: ["github.com", "githubusercontent.com"], progress: progress)
        try Task.checkCancellation()
        progress(.init(phase: "Extracting engine…"))
        let extracted = stage.appendingPathComponent("extracted")
        _ = try ProcessRunner.capture("/usr/bin/ditto", ["-x", "-k", zip.path, extracted.path], timeout: 300)
        let provider = extracted.appendingPathComponent("GameBridge.app/Contents/Resources/Providers/\(id)")
        progress(.init(phase: "Verifying engine files…"))
        let inspection = EngineProvider(root: provider).inspect()
        try Task.checkCancellation()
        guard inspection.manifest?.id == id, let version = inspection.displayVersion else {
            throw BridgeError(inspection.issues.first ?? "Unexpected engine in the alpha archive.")
        }
        try fm.moveItem(at: provider, to: destination)
        return version
    }
}

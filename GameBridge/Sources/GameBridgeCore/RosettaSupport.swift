import Foundation

/// The Rosetta engines run an Intel Wine host. WoW64 needs the Vulkan driver
/// to map GPU memory into the 32-bit guest's low address space.
struct RosettaSupport {
    static let archive = URL(string: "https://github.com/metalsharp/MetalVulkan/releases/download/v12.0/moltenvk-v12.0-universal.tar.zst")!
    static let compressedHash = "ff8e2de969df0afc5cc46c3052931f755db336e3eac549e1ba312aa6f69830c7"
    static let tarHash = "6f7a4bc861a4bfa39bc046c5d706ce49cd52555dddfdf2b11efe685ecb7529db"
    static let driver = "wine/lib/libMoltenVK.dylib"
    static let window = "wine/lib/wine/x86_64-unix/winemac.so"
    static let license = "notices/moltenvk/LICENSE.MoltenVK"
    static let capabilities = ["wined3d-d3d8-vulkan-metal-x86", "wined3d-d3d9-vulkan-metal",
                               "wined3d-d3d9-vulkan-metal-x86", "moltenvk-vulkan-metal", "moltenvk-vulkan-metal-x86"]
    static let requiredFiles = [driver, window, license, "wine/lib/wine/x86_64-unix/winevulkan.so",
                                "wine/lib/libvulkan.1.dylib", "wine/lib/wine/x86_64-unix/vulkan/icd.d/MoltenVK_icd.json"] +
        ["i386", "x86_64"].flatMap { arch in
            ["d3d9.dll", "wined3d.dll", "vulkan-1.dll", "winevulkan.dll"].map {
                DirectMetal.root + arch + "-windows/" + $0
            }
        } + [DirectMetal.root + "i386-windows/d3d8.dll"]

    private struct Inventory: Decodable {
        struct Tools: Decodable { let decoderSHA256: String; let windowSHA256: String }
        let rosettaTools: Tools
    }

    let decoder: URL
    let windowDriver: URL

    init(contents: URL?) throws {
        guard let contents else { throw BridgeError("Install the packaged experimental app to use this engine.") }
        let package = EngineProvider(root: contents)
        let receipt = try package.containedFile("Resources/distribution-inventory.json")
        let data = try EngineProviderManifest.boundedData(at: receipt, maxBytes: 2_000_000)
        let inventory = try JSONDecoder().decode(Inventory.self, from: data).rosettaTools
        func verified(_ path: String, _ hash: String) throws -> URL {
            let item = try package.containedFile(path)
            guard FileManager.default.isExecutableFile(atPath: item.path),
                  try Download.sha256(item, maxBytes: 64 * 1024 * 1024) == hash else {
                throw BridgeError("The Rosetta support files changed. Use a fresh experimental build.")
            }
            return item
        }
        decoder = try verified("MacOS/gamebridge-unpack", inventory.decoderSHA256)
        windowDriver = try verified("Resources/WineHost/winemac-x86_64.so", inventory.windowSHA256)
    }

    func install(at stage: URL, provider: URL, dxmt: Bool,
                 progress: @escaping @Sendable (RuntimeInstallProgress) -> Void) async throws {
        let archive = stage.appendingPathComponent("driver.tar.zst")
        let tar = stage.appendingPathComponent("driver.tar")
        progress(.init(phase: "Downloading MetalVulkan 12.0…"))
        try await Download.fetch(Self.archive, to: archive, expectedHash: Self.compressedHash,
                                 allowedHostSuffixes: ["github.com", "githubusercontent.com"], progress: progress)
        try Task.checkCancellation()
        progress(.init(phase: "Checking the Vulkan driver…"))
        _ = try ProcessRunner.capture(decoder.path, [archive.path, tar.path], timeout: 60)
        guard try Download.sha256(tar, maxBytes: 80_742_400) == Self.tarHash else {
            throw BridgeError("The Vulkan package failed verification.")
        }
        let source = "moltenvk-v12.0-universal/"
        let members = [
            (source + "libMoltenVK.dylib", Self.driver, "1282f6fd8566468fd7dd00fea104f5b4f27bc2355be2aecfd95a72b33ca92caf"),
            (source + "LICENSE.MoltenVK", Self.license, "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30")
        ]
        _ = try ProcessRunner.capture("/usr/bin/tar",
            ["-xf", tar.path, "-C", stage.path, "--no-same-owner"] + members.map { $0.0 }, timeout: 60)
        let incoming = EngineProvider(root: stage)
        for (file, path, digest) in members {
            try Task.checkCancellation()
            let item = try incoming.containedFile(file)
            guard try Download.sha256(item, maxBytes: 18_000_000) == digest else {
                throw BridgeError("A Vulkan component failed verification.")
            }
            try DirectMetal.stageFile(item, at: path, in: provider)
        }
        if dxmt { try DirectMetal.stageFile(windowDriver, at: Self.window, in: provider) }
    }
}

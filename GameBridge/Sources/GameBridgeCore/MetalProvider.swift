import Foundation

/// Only these files from the checksum-pinned upstream archive are installed.
/// No install scripts, alternate GPU vendor DLLs or global overrides are used.
enum DirectMetal {
    static let release = URL(string: "https://github.com/dttdrv/mullion/releases/download/v0.5/mullion-v0.5.tar.gz")!
    static let digest = "f37df3cbe4ad053ae5cb552faeec999d69b244f5d4123f3fafbe5768695e3175"
    static let licenses = ["LICENSE", "LICENSE-LLVM.txt", "licenses/dxmt.txt", "licenses/dxmt-mit.txt"]
    static let common = ["d3d10core.dll", "d3d11.dll", "dxgi.dll", "winemetal.dll"]
    static let modern = common + ["d3d12.dll", "d3d12core.dll"]
    static let root = "wine/lib/wine/"

    static func capabilities(rosetta: Bool) -> [String] {
        let older = rosetta ? RosettaSupport.capabilities : []
        return ["mullion-d3d10-metal", "mullion-d3d11-metal", "mullion-d3d12-metal", GameRenderer.ddraw.capability]
            + (rosetta ? ["mullion-d3d10-metal-x86", "mullion-d3d11-metal-x86", GameRenderer.ddraw.capability + "-x86"] : []) + older
    }

    static func libraries(rosetta: Bool) -> [EnginePrefixComponent] {
        let arch = rosetta ? "x86_64" : "aarch64"
        var entries = modern.map { EnginePrefixComponent(sourcePath: root + arch + "-windows/" + $0,
                                                         targetPath: "drive_c/windows/system32/" + $0) }
        if rosetta {
            entries += common.map { EnginePrefixComponent(sourcePath: root + "i386-windows/" + $0,
                                                          targetPath: "drive_c/windows/syswow64/" + $0) }
        }
        return entries
    }

    static func bridge(rosetta: Bool) -> String {
        root + (rosetta ? "x86_64" : "aarch64") + "-unix/winemetal.so"
    }

    static let compiler = root + "aarch64-unix/airconv.so"

    /// Only called in a fresh staging tree, after verifying the upstream release.
    /// The replacement encoder links to the original compiler and shader cache.
    static func installViewport(_ alternate: URL, at provider: URL) throws {
        let engine = EngineProvider(root: provider)
        let path = bridge(rosetta: false)
        let retained = compiler
        let original = try engine.containedFile(path)
        let originalHash = try Download.sha256(original)
        let alternateHash = try Download.sha256(alternate)
        guard !FileManager.default.fileExists(atPath: provider.appendingPathComponent(retained).path) else {
            throw BridgeError("The staged engine already contains a Metal shader compiler.")
        }
        try stageFile(original, at: retained, in: provider)
        try stageFile(alternate, at: path, in: provider)
        guard try Download.sha256(engine.containedFile(retained)) == originalHash,
              try Download.sha256(engine.containedFile(path)) == alternateHash else {
            throw BridgeError("The Metal encoder or shader compiler changed during installation.")
        }
    }

    /// Keys are archive members relative to the release folder. Values are
    /// destinations in a new, private staging directory.
    static func files(rosetta: Bool) -> [String: String] {
        let binaries = libraries(rosetta: rosetta).map(\.sourcePath) + [bridge(rosetta: rosetta)]
        var result = Dictionary(uniqueKeysWithValues: binaries.map { (String($0.dropFirst(root.count)), $0) })
        for file in licenses { result[file] = "notices/mullion/" + file }
        return result
    }

    static func install(at stage: URL, provider: URL, rosetta: Bool,
                        progress: @escaping @Sendable (RuntimeInstallProgress) -> Void) async throws {
        let fm = FileManager.default
        let archive = stage.appendingPathComponent("graphics.tar.gz")
        let directory = "v0.5/"
        let extraction = stage.appendingPathComponent("metal")
        progress(.init(phase: "Downloading Mullion 0.5…"))
        try await Download.fetch(release, to: archive, expectedHash: digest,
                                 allowedHostSuffixes: ["github.com", "githubusercontent.com"], progress: progress)
        try Task.checkCancellation()
        let entries = files(rosetta: rosetta)
        try fm.createDirectory(at: extraction, withIntermediateDirectories: false)
        let options = ["-xzf", archive.path, "-C", extraction.path, "--no-same-owner"]
        _ = try ProcessRunner.capture("/usr/bin/tar", options + entries.keys.sorted().map { directory + $0 }, timeout: 90)
        let incoming = EngineProvider(root: extraction)
        for (member, path) in entries {
            try Task.checkCancellation()
            try stageFile(incoming.containedFile(directory + member), at: path, in: provider)
        }
    }

    /// All destinations must be ordinary files inside the private staging tree.
    static func stageFile(_ source: URL, at path: String, in provider: URL) throws {
        try EngineProviderManifest.validateRelativePath(path)
        let fm = FileManager.default
        let root = try EngineProvider.canonicalPath(provider)
        let target = provider.appendingPathComponent(path)
        guard try EngineProvider.canonicalPlannedPath(target.deletingLastPathComponent()) ==
                root + "/" + path.split(separator: "/").dropLast().joined(separator: "/") else {
            throw BridgeError("An engine library directory is redirected.")
        }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: target.path) {
            guard try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                  (try target.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
                throw BridgeError("A library in the staged engine is not a regular file.")
            }
            try fm.removeItem(at: target)
        }
        try fm.copyItem(at: source, to: target)
    }
}

extension EngineProviderManifest {
    var usesMullion: Bool {
        id == ExperimentalEngine.metalID || id == ExperimentalEngine.legacyID
    }

    var hasViewportDriver: Bool { usesMullion && version.hasSuffix(".viewport") }

    func validateDirectMetal(paths: Set<String>) throws {
        let legacy = id == ExperimentalEngine.legacyID
        let minimum = Self.osParts(minOS) ?? []
        if legacy, !paths.isSuperset(of: RosettaSupport.requiredFiles) {
            throw BridgeError("The Rosetta engine is missing its Windows graphics libraries or Vulkan driver.")
        }
        guard usesMullion, experimental, rosettaRequired == legacy,
              architecture == (legacy ? "x86_64" : "arm64"), !minimum.lexicographicallyPrecedes([15, 0, 0]),
              Set(graphicsCapabilities) == Set(DirectMetal.capabilities(rosetta: legacy)),
              relativeEnvironment["WINEDLLPATH"] == ["wine/lib/wine"],
              relativeEnvironment["VK_DRIVER_FILES"] == nil, environment["WINEDLLOVERRIDES"] == nil,
              paths.contains(DirectMetal.bridge(rosetta: legacy)),
              !legacy || !hasViewportDriver,
              !paths.contains(DirectMetal.root + "x86_64-unix/airconv.so"),
              hasViewportDriver == paths.contains(DirectMetal.compiler),
              DirectMetal.libraries(rosetta: legacy).allSatisfy(prefixComponents.contains),
              legacy || registryEntries.contains(where: { $0.value == "libarm64ecfex.dll" }) else {
            throw BridgeError("The direct Metal provider lacks the required Wine, CPU or graphics components.")
        }
    }
}

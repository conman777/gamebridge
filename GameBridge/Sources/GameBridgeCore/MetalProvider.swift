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
        ["mullion-d3d10-metal", "mullion-d3d11-metal", "mullion-d3d12-metal"]
            + (rosetta ? ["mullion-d3d10-metal-x86", "mullion-d3d11-metal-x86"] : [])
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
        let archive = stage.appendingPathComponent("mullion.tar.gz")
        let extraction = stage.appendingPathComponent("metal")
        progress(.init(phase: "Downloading Mullion 0.5…"))
        try await Download.fetch(release, to: archive, expectedHash: digest,
                                 allowedHostSuffixes: ["github.com", "githubusercontent.com"], progress: progress)
        try Task.checkCancellation()
        let entries = files(rosetta: rosetta)
        try fm.createDirectory(at: extraction, withIntermediateDirectories: false)
        let options = ["-xzf", archive.path, "-C", extraction.path, "--no-same-owner"]
        _ = try ProcessRunner.capture("/usr/bin/tar", options + entries.keys.sorted().map { "v0.5/" + $0 }, timeout: 90)
        let incoming = EngineProvider(root: extraction)
        let root = try EngineProvider.canonicalPath(provider)
        for (member, path) in entries {
            try Task.checkCancellation()
            let source = try incoming.containedFile("v0.5/" + member)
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
}

extension EngineProviderManifest {
    var usesDirectMetal: Bool {
        id == ExperimentalEngine.metalID || id == ExperimentalEngine.legacyID
    }

    func validateDirectMetal(paths: Set<String>) throws {
        let legacy = id == ExperimentalEngine.legacyID
        let minimum = Self.osParts(minOS) ?? []
        guard usesDirectMetal, experimental, rosettaRequired == legacy,
              architecture == (legacy ? "x86_64" : "arm64"), !minimum.lexicographicallyPrecedes([15, 0, 0]),
              Set(graphicsCapabilities) == Set(DirectMetal.capabilities(rosetta: legacy)),
              relativeEnvironment["WINEDLLPATH"] == ["wine/lib/wine"],
              relativeEnvironment["VK_DRIVER_FILES"] == nil, environment["WINEDLLOVERRIDES"] == nil,
              paths.contains(DirectMetal.bridge(rosetta: legacy)),
              DirectMetal.libraries(rosetta: legacy).allSatisfy(prefixComponents.contains),
              legacy || registryEntries.contains(where: { $0.value == "libarm64ecfex.dll" }) else {
            throw BridgeError("The direct Metal provider lacks the required Wine, CPU or graphics components.")
        }
    }
}

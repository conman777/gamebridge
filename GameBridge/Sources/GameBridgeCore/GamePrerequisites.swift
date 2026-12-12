import Foundation

/// Only missing, directly imported runtime families are eligible. Steam remains
/// responsible for publisher scripts, license prompts, services and other installers.
enum GamePrerequisites {
    enum Package: String, Codable, CaseIterable {
        case vcX86, vcX64, directXJune2010
        var file: String {
            switch self {
            case .vcX86: return "VC_redist.x86.exe"
            case .vcX64: return "VC_redist.x64.exe"
            case .directXJune2010: return "DXSETUP.exe"
            }
        }
        var arguments: [String] {
            self == .directXJune2010 ? ["/silent"] : ["/install", "/passive", "/norestart"]
        }
    }

    static func package(for library: String, arch: WindowsExecutable.Architecture) -> Package? {
        guard library.hasSuffix(".dll"), !library.contains("/"), !library.contains("\\") else { return nil }
        if ["vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll", "msvcp140_1.dll", "msvcp140_2.dll",
            "msvcp140_atomic_wait.dll", "msvcp140_codecvt_ids.dll", "concrt140.dll", "vcomp140.dll",
            "vccorlib140.dll"].contains(library) {
            switch arch {
            case .x86: return .vcX86
            case .x64: return .vcX64
            default: return nil
            }
        }
        if ["xinput1_3.dll", "xaudio2_7.dll", "x3daudio1_7.dll", "xactengine3_7.dll",
            "d3dcompiler_43.dll"].contains(library) { return .directXJune2010 }
        for stem in ["d3dx9_", "d3dx10_", "d3dx11_"] where library.hasPrefix(stem) {
            if let number = Int(library.dropFirst(stem.count).dropLast(4)), (24...43).contains(number) {
                return .directXJune2010
            }
        }
        return nil
    }

    static func systemDirectory(_ architecture: WindowsExecutable.Architecture, prefix: URL) -> URL {
        let windows = prefix.appendingPathComponent("drive_c/windows")
        let wow = windows.appendingPathComponent("syswow64")
        return architecture == .x86 && FileManager.default.fileExists(atPath: wow.path)
            ? wow : windows.appendingPathComponent("system32")
    }

    static func missing(_ image: WindowsExecutable, beside file: URL, prefix: URL) -> [String] {
        let system = systemDirectory(image.architecture, prefix: prefix)
        let local = file.deletingLastPathComponent()
        return image.imports.filter { name in
            guard package(for: name, arch: image.architecture) != nil || ["mscoree.dll", "openal32.dll",
                "msvcp100.dll", "msvcr100.dll", "msvcp110.dll", "msvcr110.dll", "msvcp120.dll", "msvcr120.dll"].contains(name) else { return false }
            return ![local, system].contains { directory in
                let values = try? directory.appendingPathComponent(name).resourceValues(
                    forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                return values?.isRegularFile == true && values?.isSymbolicLink != true && (values?.fileSize ?? 0) > 0
            }
        }
    }

    /// Provisioning is explicitly opted into with a local, hash-pinned package inventory.
    /// A game's directory and installscript.vdf can never supply an installer or a command.
    private struct Inventory: Decodable {
        let version: Int
        let packages: [String: [String: String]]
    }

    static func installIfConfigured(_ plan: GameCompatibilityPlan, service: BridgeService) async throws {
        try service.policy.requireExecutionPermission()
        guard let image = plan.executable, !plan.missingLibraries.isEmpty else { return }
        let base = service.paths.root.appendingPathComponent("prerequisites")
        let json = base.appendingPathComponent("trusted.json")
        guard FileManager.default.fileExists(atPath: json.path) else { return }
        let inventory = try JSONDecoder().decode(Inventory.self,
            from: EngineProviderManifest.boundedData(at: json, maxBytes: 128 * 1024))
        guard inventory.version == 1 else { throw BridgeError("Unknown prerequisite inventory version.") }
        for package in Package.allCases {
            let needed = plan.missingLibraries.filter { self.package(for: $0, arch: image.architecture) == package }
            guard !needed.isEmpty, let files = inventory.packages[package.rawValue] else { continue }
            guard files[package.file] != nil, files.count <= 256 else { throw BridgeError("Incomplete prerequisite inventory.") }
            let source = base.appendingPathComponent(package.rawValue)
            let stage = base.appendingPathComponent("stage-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: stage) }
            var remaining: Int64 = 512 * 1024 * 1024
            for (name, digest) in files {
                try Task.checkCancellation()
                guard EngineProviderManifest.validIdentifier(name), EngineProviderManifest.validSHA256(digest),
                      name == package.file || (package == .directXJune2010 && ["cab", "dll"].contains((name as NSString).pathExtension.lowercased()))
                else { throw BridgeError("Unrecognized prerequisite payload.") }
                let original = source.appendingPathComponent(name)
                let values = try original.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
                guard values.isSymbolicLink != true, values.isRegularFile == true, let size = values.fileSize,
                      size > 0, Int64(size) <= remaining else { throw BridgeError("Invalid prerequisite file.") }
                let copy = stage.appendingPathComponent(name)
                try FileManager.default.copyItem(at: original, to: copy)
                guard try Download.sha256(copy, maxBytes: Int64(size)) == digest else {
                    throw BridgeError("The prerequisite file \(name) failed verification.")
                }
                remaining -= Int64(size)
            }
            let installer = stage.appendingPathComponent(package.file)
            let command = CommandPlan.wine(service.paths, arguments: [installer.path] + package.arguments)
            _ = try await ProcessRunner.run(command, log: service.log("prerequisite-\(package.rawValue)"), timeout: 300)
            let system = systemDirectory(image.architecture, prefix: service.paths.prefix)
            for name in needed {
                let values = try? system.appendingPathComponent(name).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                guard values?.isRegularFile == true, values?.isSymbolicLink != true, (values?.fileSize ?? 0) > 0 else {
                    throw BridgeError("The installer finished but \(name) is still missing. Review the prerequisite log.")
                }
            }
        }
    }
}

import Foundation
import CryptoKit

public enum GameRenderer: String, Codable, CaseIterable, Sendable {
    case automatic, dx8, dx9, dx10, dx11, dx12, vulkan, ddraw

    public var label: String {
        switch self {
        case .automatic: return "Automatic"
        case .vulkan: return "Vulkan"
        case .ddraw: return "DirectDraw 2D"
        default: return "DirectX " + String(rawValue.dropFirst(2))
        }
    }
    var capability: String {
        switch self {
        case .dx8: return "dxvk-d3d8-metal"
        case .dx9: return "dxvk-d3d9-metal"
        case .dx10: return "dxmt-d3d10-metal"
        case .dx11: return "dxmt-d3d11-metal"
        case .dx12: return "vkd3d-d3d12-metal"
        case .vulkan: return "vulkan-metal"
        case .ddraw: return "wined3d-ddraw-gdi"
        case .automatic: return ""
        }
    }
    static func normalized(_ name: String) -> String {
        // Catalog entries express a required API. Preserve the actual translator
        // in the plan and report, even when multiple engines implement that API.
        switch name {
        case "wined3d-d3d8-vulkan-metal-x86": return dx8.capability + "-x86"
        case "wined3d-d3d9-vulkan-metal-x86": return dx9.capability + "-x86"
        case "wined3d-d3d9-vulkan-metal": return dx9.capability
        case "moltenvk-vulkan-metal": return vulkan.capability
        case "moltenvk-vulkan-metal-x86": return vulkan.capability + "-x86"
        case "dxmt-d3d12-metal", "mullion-d3d12-metal": return dx12.capability
        case "mullion-d3d11-metal": return dx11.capability
        case "mullion-d3d10-metal": return dx10.capability
        case "mullion-d3d10-metal-x86": return dx10.capability + "-x86"
        case "mullion-d3d11-metal-x86": return dx11.capability + "-x86"
        default: return name
        }
    }
    static func detected(in imports: [String]) -> [Self] {
        let names: [String: Self] = ["d3d8.dll": .dx8, "d3d9.dll": .dx9, "d3d10.dll": .dx10,
            "d3d10_1.dll": .dx10, "d3d10core.dll": .dx10, "d3d11.dll": .dx11,
            "d3d12.dll": .dx12, "d3d12core.dll": .dx12, "vulkan-1.dll": .vulkan]
        let detected = Set(imports.compactMap { names[$0] })
        return [GameRenderer.dx11, .dx12, .vulkan, .dx10, .dx9, .dx8].filter { detected.contains($0) }
    }
    static func explicitArgument(_ arguments: [String]) -> Self? {
        for token in arguments.reversed() {
            switch token.lowercased() {
            case "-dx12", "-d3d12", "-force-d3d12": return .dx12
            case "-dx11", "-d3d11", "-force-d3d11": return .dx11
            case "-vulkan", "-force-vulkan": return .vulkan
            case "-dx9", "-d3d9", "-force-d3d9": return .dx9
            default: continue
            }
        }
        return nil
    }
}

/// Local rules are data, never command lines, file paths or executable hooks.
struct GameRule: Codable, Equatable, Sendable {
    var renderer: GameRenderer?
    var executables: [String]?
    var workerThreads: Int?
    var keepAFP: Bool?
    var pipelineCache: Bool?
    var maskGeometryShader: Bool?
    var defaultFPSLimit: Int?

    static let bundled: [String: Self] = [
        "730": Self(renderer: .dx11, executables: ["cs2.exe"], workerThreads: 3,
                    keepAFP: true, defaultFPSLimit: 120),
        "2694490": Self(renderer: .dx12,
            executables: ["PathOfExileSteam.exe", "PathOfExile_x64Steam.exe", "PathOfExileSteam_x64.exe", "PathOfExile.exe", "PathOfExile_x64.exe"],
            pipelineCache: true, maskGeometryShader: true)
    ]

    static func validExecutable(_ name: String) -> Bool {
        let stem = name.lowercased()
        return stem.hasSuffix(".exe") && stem.count > 4 && name.utf8.count <= 200
            && !["steam.exe", "steamwebhelper.exe", "steamservice.exe", "reg.exe", "wineboot.exe",
                "services.exe", "explorer.exe", "winedevice.exe", "rundll32.exe", "cmd.exe"].contains(stem)
            && !name.hasPrefix(" ") && !name.hasPrefix(".")
            && name.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
                || (97...122).contains($0) || [32, 40, 41, 45, 46, 95].contains($0) }
    }

    static func validStoreKey(_ key: String) -> Bool {
        if key.hasPrefix("epic-") { return EngineProviderManifest.validIdentifier(String(key.dropFirst(5))) }
        let id = key.dropFirst(4)
        return key.hasPrefix("gog-") && (1...20).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func resolve(key: String, paths: BridgePaths, enabled: Bool) throws -> Self {
        guard enabled else { return Self() }
        let url = paths.root.appendingPathComponent("compatibility.json")
        if FileManager.default.fileExists(atPath: url.path) {
            let local: File
            do { local = try File.load(url) }
            catch is CancellationError { throw CancellationError() }
            catch { throw BridgeError("Could not read compatibility.json. Check the file or disable game-specific rules for this title.") }
            if let entry = local.games[key] { return entry }
        }
        return bundled[key] ?? Self()
    }

    struct File: Decodable {
        let version: Int
        let games: [String: GameRule]
        static func load(_ url: URL) throws -> Self {
            let data = try EngineProviderManifest.boundedData(at: url, maxBytes: 512 * 1024)
            let file = try JSONDecoder().decode(Self.self, from: data)
            guard file.version == 1, file.games.count <= 2048 else { throw BridgeError("Unsupported compatibility rules file.") }
            for (id, rule) in file.games {
                let names = rule.executables ?? []
                guard GameRule.validStoreKey(id) || (try? GameProfile.normalizedSteamID(id)) == id, names.count <= 8,
                      names.allSatisfy(GameRule.validExecutable), (1...64).contains(rule.workerThreads ?? 1),
                      (15...1000).contains(rule.defaultFPSLimit ?? 120) else {
                    throw BridgeError("Invalid game rule in compatibility.json.")
                }
            }
            return file
        }
    }
}

extension EngineProviderManifest {
    func graphicsIssue(for renderer: GameRenderer, on host: EngineHost) -> String? {
        if relativeEnvironment["VK_DRIVER_FILES"]?.contains(where: { $0.hasSuffix("libkosmickrisp_icd.json") }) == true,
           (Self.osParts(host.osVersion)?.first ?? 0) < 26, [GameRenderer.dx8, .dx9, .dx12, .vulkan].contains(renderer) {
            return "This graphics route uses KosmicKrisp and requires Metal 4 on macOS 26 or newer."
        }
        return nil
    }

    /// DXMT is a Wine builtin in WINEDLLPATH. DXVK is a native PE and must be
    /// present in system32 to be reachable through an app-specific native override.
    /// Derive the same layout for alpha packages which shipped both files already.
    var dualDXGI: Bool {
        guard id == "native-wine-fex-dxmt", !rosettaRequired, graphicsCapabilities.contains("vkd3d-d3d12-metal"),
              relativeEnvironment["WINEDLLPATH"]?.contains("dxmt") == true else { return false }
        let inventory = Set(components.map(\.path))
        return ["dxmt/aarch64-windows/dxgi.dll", "vkd3d/aarch64-windows/dxgi.dll"].allSatisfy(inventory.contains)
            && prefixComponents.contains { $0.targetPath == "drive_c/windows/system32/dxgi.dll"
                && ["dxmt/aarch64-windows/dxgi.dll", "vkd3d/aarch64-windows/dxgi.dll"].contains($0.sourcePath) }
    }
    var installedComponents: [EnginePrefixComponent] {
        guard dualDXGI else { return prefixComponents }
        var result = prefixComponents.map {
            $0.targetPath == "drive_c/windows/system32/dxgi.dll"
                ? EnginePrefixComponent(sourcePath: "vkd3d/aarch64-windows/dxgi.dll", targetPath: $0.targetPath) : $0
        }
        let xess = "vkd3d/aarch64-windows/libxess.dll"
        let target = "drive_c/windows/system32/libxess.dll"
        if components.contains(where: { $0.path == xess }),
           !result.contains(where: { $0.targetPath.lowercased() == target }) {
            result.append(EnginePrefixComponent(sourcePath: xess, targetPath: target))
        }
        return result
    }
}

public struct GameCompatibilityPlan: Codable, Sendable {
    public let executable: WindowsExecutable?
    public let renderer: GameRenderer
    public let selection: String
    public let backend: String
    public let arguments: [String]
    public let missingLibraries: [String]
    public let steamInstallScript: Bool
    public let warnings: [String]
    public let blockers: [String]
    public let cacheKey: String
    public let gameKey: String?
    public let providerID: String?
    public let providerVersion: String?
    let standaloneProgram: Bool
    let rule: GameRule
    let targets: [String]

    /// Suggest a documented player option only upon explicit selection. The
    /// game build may omit the requested API, so users decide whether to add it.
    public var suggestedRendererArgument: String? {
        guard selection == "Saved preference", GameRenderer.explicitArgument(arguments) == nil,
              !arguments.contains(where: { ["-opengl", "-force-glcore", "-gl", "-nullrhi"].contains($0.lowercased()) }),
              blockers.isEmpty else { return nil }
        switch (executable?.engine, renderer) {
        case ("Unity", .dx11): return "-force-d3d11"
        case ("Unity", .dx12): return "-force-d3d12"
        case ("Unity", .vulkan): return "-force-vulkan"
        case ("Unreal Engine", .dx11): return "-dx11"
        case ("Unreal Engine", .dx12): return "-dx12"
        case ("Unreal Engine", .vulkan): return "-vulkan"
        default: return nil
        }
    }

    public var summary: String {
        var pieces = [executable?.name, executable?.architecture.rawValue, executable?.engine].compactMap { $0 }
        pieces.append(renderer.label)
        if !backend.isEmpty { pieces.append(backend) }
        return pieces.joined(separator: " · ")
    }

    public static func requirementIssue(_ profile: GameProfile, capabilities: [String]) -> String? {
        let available = Set(capabilities.map(GameRenderer.normalized))
        if available.isEmpty { return "The selected provider has no provisioned graphics translator. Select a verified graphics provider before launching a game." }
        let forced = GameRenderer.explicitArgument(profile.launchArguments) ?? profile.renderer
        if forced != .automatic {
            let supported = available.contains(forced.capability) || available.contains(forced.capability + "-x86")
            return supported ? nil : "This provider does not provision \(forced.label)."
        }
        let required = profile.requiredGraphicsCapabilities.isEmpty
            ? GameCatalog.entry(steamID: profile.id)?.profile.requiredGraphicsCapabilities ?? [] : profile.requiredGraphicsCapabilities
        let supported = required.map(GameRenderer.normalized).contains { available.contains($0) || available.contains($0 + "-x86") }
        return !required.isEmpty && !supported
            ? "\(profile.title) requires a graphics API this provider does not provision. Game compatibility remains untested." : nil
    }

    public static func steam(_ profile: GameProfile, paths: BridgePaths, directory: URL? = nil,
                             inspectFiles: Bool = true) throws -> Self {
        var rule = try GameRule.resolve(key: profile.id, paths: paths, enabled: inspectFiles && profile.useGameRules)
        // Bundled FPS defaults are already in new profiles. Respect a cleared argument list.
        if rule == GameRule.bundled[profile.id] { rule.defaultFPSLimit = nil }
        let arguments = profile.launchArguments
        let root = directory ?? profile.installDirectory.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
        let found = inspectFiles ? root.flatMap { WindowsExecutable.discover(in: $0, preferred: rule.executables ?? []) } : nil
        let requirements = profile.requiredGraphicsCapabilities.isEmpty
            ? GameCatalog.entry(steamID: profile.id)?.profile.requiredGraphicsCapabilities ?? [] : profile.requiredGraphicsCapabilities
        let script = inspectFiles ? root.flatMap { GameInstallationDiscovery.firstRunSummary(in: $0) } : nil
        let macOnly = inspectFiles && found == nil && (root.map(GameInstallationDiscovery.isMacOnly) ?? false)
        let usePoE2Settings = inspectFiles && profile.useGameRules && profile.id == "2694490" &&
            rule == GameRule.bundled[profile.id] && !macOnly
        let saved = usePoE2Settings ? PoE2Setup.windowsRenderer(in: paths.prefix) : nil
        return build(paths: paths, key: "steam-\(profile.id)", rule: rule, found: found, preference: profile.renderer,
                     requirements: requirements, arguments: arguments, script: script, macOnly: macOnly, savedRenderer: saved)
    }

    public static func standalone(_ file: URL, paths: BridgePaths, renderer: GameRenderer = .automatic,
                                  arguments: [String] = [], storeKey: String? = nil,
                                  useGameRules: Bool = true) throws -> Self {
        guard file.pathExtension.lowercased() == "exe", storeKey.map(GameRule.validStoreKey) ?? true else {
            throw BridgeError("Select a Windows .exe file and a valid store identifier.")
        }
        let image = try WindowsExecutable.inspect(file)
        var rule = GameRule()
        if let storeKey, useGameRules {
            let candidate = try GameRule.resolve(key: storeKey, paths: paths, enabled: true)
            let names = candidate.executables ?? []
            if names.isEmpty || names.contains(where: { $0.caseInsensitiveCompare(image.name) == .orderedSame }) {
                rule = candidate
            }
        }
        return build(paths: paths, key: standaloneKey(file), rule: rule,
            found: (file, image), preference: renderer, requirements: [], arguments: arguments, script: nil,
            standaloneProgram: true, storeKey: storeKey)
    }

    static func standaloneKey(_ url: URL) -> String {
        "exe-" + SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static func build(paths: BridgePaths, key: String, rule: GameRule, found: (URL, WindowsExecutable)?,
                              preference: GameRenderer, requirements: [String], arguments: [String], script: String?,
                              standaloneProgram: Bool = false, storeKey: String? = nil, macOnly: Bool = false,
                              savedRenderer: GameRenderer? = nil) -> Self {
        let provider = paths.providerManifest
        let image = found?.1
        let native = provider?.rosettaRequired == false
        let is32 = image?.architecture == .x86
        let host = EngineHost.current
        var capabilities = Set((provider?.graphicsCapabilities ?? []).map(GameRenderer.normalized))
        if is32 && (native || provider?.usesMullion == true) {
            var separate = [GameRenderer.ddraw, .dx8, .dx9, .dx10, .dx11]
            if provider?.usesMullion == true && !native { separate.append(.vulkan) }
            for renderer in separate {
                capabilities.remove(renderer.capability)
                if capabilities.contains(renderer.capability + "-x86") { capabilities.insert(renderer.capability) }
            }
        }
        func usable(_ renderer: GameRenderer) -> Bool {
            capabilities.contains(renderer.capability)
                && !(is32 && (native || provider?.usesMullion == true) && renderer == .dx12)
                && provider?.graphicsIssue(for: renderer, on: host) == nil
        }
        let imported = GameRenderer.detected(in: image?.imports ?? [])
        let allowed = requirements.map(GameRenderer.normalized)
        let known = allowed.compactMap { id in GameRenderer.allCases.first { $0.capability == id } }
        let forced = GameRenderer.explicitArgument(arguments)
        var warnings = [String](), blockers = [String]()
        var selected = GameRenderer.automatic, reason = "No reliable graphics hint"
        if let forced {
            selected = forced
            reason = "Launch argument"
            if preference != .automatic && preference != forced { warnings.append("A launch argument overrides the saved graphics preference.") }
        } else if preference != .automatic {
            selected = preference; reason = "Saved preference"
        } else {
            var choices: [(GameRenderer, String)] = [(rule.renderer ?? .automatic, "Game rule")]
            if let savedRenderer { choices.insert((savedRenderer, "Windows game settings"), at: 0) }
            for api in imported where known.isEmpty || known.contains(api) { choices.append((api, "Executable imports")) }
            for api in known { choices.append((api, "Catalog")) }
            let candidates = choices.filter { $0.0 != .automatic }
            if let match = candidates.first(where: { usable($0.0) }) ?? candidates.first {
                (selected, reason) = match
                if let first = candidates.first?.0, first != selected, savedRenderer == nil {
                    warnings.append("The first graphics choice (\(first.label)) is unavailable here. Select \(selected.label) in the game too.")
                }
            }
        }
        if let savedRenderer, selected != savedRenderer {
            warnings.append("Path of Exile 2 is set to \(savedRenderer.label) in Windows. Match the in-game renderer to \(selected.label). GameBridge leaves the game settings unchanged.")
        }
        if let provider {
            blockers += provider.compatibilityIssues(on: host)
            if let issue = provider.graphicsIssue(for: selected, on: host) { blockers.append(issue) }
            if provider.id == ExperimentalEngine.legacyID, host.appleFamily7 == false,
               selected == .dx8 || selected == .dx9 {
                warnings.append("Windowed \(selected.label) stalled on a similar virtual GPU. Use a Mac with Apple GPU family 7 or newer.")
            }
            if let warning = ExperimentalEngine.graphicsWarning(provider.id, on: host),
               [.dx10, .dx11, .dx12].contains(selected) {
                warnings.append(warning)
            }
            if provider.usesMullion, selected == .dx12,
               let os = EngineProviderManifest.osParts(host.osVersion), os.lexicographicallyPrecedes([26, 4, 0]) {
                warnings.append("Mullion exposes DirectX 12 feature level 11_1 on this Mac. Games requiring 12_0 or higher need macOS 26.4 or later.")
            }
        } else { warnings.append("No valid engine manifest is selected. The graphics route is provisional.") }
        if macOnly {
            blockers.append("Only a Mac app was found here. Install the Windows build in a separate Steam library.")
        } else if image == nil { warnings.append("No entry point identified. Steam controls executable selection.") }
        if selected == .ddraw {
            warnings.append("DirectDraw 2D uses software drawing and disables WineD3D 3D acceleration for this launch. Use Automatic for 3D games.")
            if !standaloneProgram { warnings.append("Exit Windows Steam before switching to or from DirectDraw 2D.") }
        }
        if let image, selected == .automatic, imported.isEmpty {
            if image.imports.contains("ddraw.dll") {
                // Direct3D 7 also uses ddraw.dll. Let the player opt into 2D.
                warnings.append(usable(.ddraw)
                    ? "DirectDraw detected. For a 2D game with display issues, try DirectDraw 2D."
                    : "DirectDraw detected. This engine has no dedicated 2D mode for this program.")
            }
            if image.imports.contains("opengl32.dll") {
                warnings.append("OpenGL detected. Windows OpenGL support depends on the selected engine and driver.")
            }
        }
        if let image, !Set(image.imports).isDisjoint(with: ["mf.dll", "mfplat.dll", "mfreadwrite.dll", "quartz.dll", "wmvcore.dll"]) {
            warnings.append("Windows media libraries detected. Check video playback if the game stops at its intro or shows a blank screen.")
        }
        if imported.count > 1 { warnings.append("Multiple graphics APIs detected. Match the game’s renderer in its settings.") }
        if provider != nil && selected != .automatic && !capabilities.contains(selected.capability) {
            if native && !is32 && [.dx9, .vulkan].contains(selected),
               let id = provider?.id, [ExperimentalEngine.compatID, ExperimentalEngine.metalID].contains(id) {
                warnings.append("\(selected.label) is available with Rosetta + Mullion on macOS 15–27.")
            }
            if preference == .automatic && forced == nil && (known.isEmpty || (is32 && native && selected != .dx12)) {
                warnings.append("No dedicated \(selected.label) backend. Wine will use its defaults.")
                selected = .automatic; reason = "Provider default"
            } else { blockers.append("The selected provider does not provision \(selected.label).") }
        }
        if is32 && native {
            if provider?.hasOriginalAlphaHost == true || provider?.id == ExperimentalEngine.metalID ||
                provider?.id == ExperimentalEngine.compatID {
                blockers.append("This 32-bit program needs low-address memory. Select Rosetta + Mullion in Settings on macOS 15–27.")
            } else if provider?.registryEntries.contains(where: { $0.value == "libwow64fex.dll" }) != true {
                blockers.append("The selected ARM64 provider lacks the x86 translator.")
            }
            if selected != .automatic && selected != .vulkan && provider?.architecture == "arm64" {
                warnings.append("32-bit rendering uses the provider’s separate WoW64 libraries.")
                if selected == .dx12 { blockers.append("The bundled DX12 route requires a 64-bit executable.") }
            }
        }
        if is32 && provider?.usesMullion == true && !native && selected == .dx12 {
            blockers.append("DirectX 12 requires a 64-bit executable.")
        }
        if let image, [.arm64, .arm64ec].contains(image.architecture), provider?.architecture == "x86_64" {
            blockers.append("This Windows ARM program needs an ARM64 Wine provider.")
        }
        var targets = rule.executables ?? []
        if let image, GameRule.validExecutable(image.name),
           targets.isEmpty || targets.contains(where: { $0.caseInsensitiveCompare(image.name) == .orderedSame }) {
            targets = [image.name]
        }
        if provider?.id == "native-wine-fex-dxmt" && selected == .dx12 && provider?.dualDXGI != true {
            blockers.append("DX12 requires the provider’s native DXVK and builtin DXMT libraries.")
        }
        if !standaloneProgram && provider?.dualDXGI == true && selected == .dx12 && targets.isEmpty {
            blockers.append("The DX12 backend needs a game executable name. Select the game folder or add a compatibility rule.")
        }
        if let script { warnings.append(script) }
        let missing = found.map { GamePrerequisites.missing($0.1, beside: $0.0, prefix: paths.prefix) } ?? []
        if !missing.isEmpty { warnings.append("Runtime files not found beside the game or in Wine: " + missing.joined(separator: ", ")) }
        var args = arguments
        if let limit = rule.defaultFPSLimit, !args.contains("+fps_max") {
            args += ["+fps_max", String(limit)]
        }
        if let threads = rule.workerThreads, native, !args.contains("-threads") { args += ["-threads", String(threads)] }
        if rule.pipelineCache == true && selected == .dx12 && !args.contains("--enable-dx12-pso-cache")
            && !args.contains("--disable-dx12-pso-cache") { args.append("--enable-dx12-pso-cache") }
        let version = provider.map { $0.id + "/" + $0.version } ?? "unmanaged"
        let tag = SHA256.hash(data: Data(version.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        var backend = provider != nil && capabilities.contains(selected.capability) ? selected.capability : ""
        if is32 && (native || provider?.usesMullion == true) && !backend.isEmpty {
            switch selected {
            case .ddraw, .dx8, .dx9, .dx10, .dx11: backend += "-x86"
            case .vulkan where provider?.usesMullion == true && !native: backend += "-x86"
            case .dx12: backend = ""
            default: break
            }
        }
        if !backend.isEmpty, provider?.usesMullion == true, let direct = provider?.graphicsCapabilities.first(where: {
            GameRenderer.normalized($0) == backend
        }) { backend = direct }
        return Self(executable: image, renderer: selected, selection: reason, backend: backend,
            arguments: args, missingLibraries: missing, steamInstallScript: script != nil, warnings: warnings,
            blockers: blockers, cacheKey: "\(key)/\(tag)/\(selected.rawValue)", gameKey: standaloneProgram ? storeKey : key,
            providerID: provider?.id, providerVersion: provider.flatMap { EngineProviderManifest.validIdentifier($0.version) ? $0.version : nil },
            standaloneProgram: standaloneProgram, rule: rule, targets: targets)
    }
}

/// Copy only fields chosen for a public compatibility issue. Never serialize the
/// full diagnostic plan, executable imports, paths, launch options or raw logs.
extension GameCompatibilityPlan {
    public func communityReport() throws -> String {
        struct Report: Encodable {
            let schemaVersion = 1
            let scope = "preflight"
            let gameplayVerified = false
            let macOS: String
            let gameKey: String?
            let provider: String?
            let providerVersion: String?
            let architecture: WindowsExecutable.Architecture?
            let engineHint: String?
            let selectedRenderer: GameRenderer
            let selection: String
            let plannedBackend: String
            let missingLibraries: [String]
            let planBlockerCount: Int
            let steamInstallScript: Bool
            let hasGameRule: Bool
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let report = Report(macOS: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                            gameKey: gameKey, provider: providerID, providerVersion: providerVersion,
                            architecture: executable?.architecture, engineHint: executable?.engine,
                            selectedRenderer: renderer, selection: selection, plannedBackend: backend,
                            missingLibraries: missingLibraries, planBlockerCount: blockers.count,
                            steamInstallScript: steamInstallScript, hasGameRule: rule != GameRule())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(report), as: UTF8.self)
    }
}

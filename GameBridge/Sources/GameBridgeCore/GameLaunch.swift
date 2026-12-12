import Foundation

extension BridgePaths {
    /// A directly selected program has no Steam identity. Keep its registry and
    /// saves separate from Steam, from other executables and from other providers.
    public func standalone(_ file: URL) -> BridgePaths {
        let provider = providerManifest?.id ?? "unmanaged"
        let folder = root.appendingPathComponent("prefixes/standalone/\(provider)")
            .appendingPathComponent(GameCompatibilityPlan.standaloneKey(file))
        return BridgePaths(root: root, wineOverride: wineOverride, shaderCache: shaderCache,
                           prefixOverride: folder, providerRoot: providerRoot)
    }
}

extension GameCompatibilityPlan {
    /// Exact entries in Wine AppDefaults beat the wildcard in the Steam parent.
    /// Reapply on renderer changes, including switching back from DX12 to DX11.
    func overrides(for manifest: EngineProviderManifest) -> [[String]] {
        guard !standaloneProgram, manifest.dualDXGI, executable?.architecture != .x86, renderer != .automatic else { return [] }
        let mode = renderer == .dx12 ? "native" : "builtin"
        return targets.filter(GameRule.validExecutable).map { name in
            ["reg", "add", "HKCU\\Software\\Wine\\AppDefaults\\\(name)\\DllOverrides",
             "/v", "dxgi", "/t", "REG_SZ", "/d", mode, "/f"]
        }
    }
}

extension BridgeService {
    func prepareGame(_ plan: GameCompatibilityPlan, provider: EngineProviderManifest) async throws {
        try policy.requireExecutionPermission()
        if let issue = plan.blockers.first { throw BridgeError(issue) }
        try await GamePrerequisites.installIfConfigured(plan, service: self)
        for arguments in plan.overrides(for: provider) {
            try Task.checkCancellation()
            _ = try await ProcessRunner.run(.wine(paths, arguments: arguments), log: log("graphics-route"), timeout: 30)
        }
    }

    /// The caller has selected the executable and owns a reservation in the
    /// isolated prefix. Never stop a different program to repair the environment.
    public func launchExecutable(_ file: URL, renderer: GameRenderer = .automatic,
                                 metalFX: MetalFXUpscalingConfig? = nil) async throws -> ManagedLaunch {
        try await launchProgram(WindowsProgram(file: file, renderer: renderer), metalFX: metalFX)
    }

    public func launchProgram(_ program: WindowsProgram,
                              metalFX: MetalFXUpscalingConfig? = nil) async throws -> ManagedLaunch {
        try policy.requireExecutionPermission()
        try program.validate()
        let expected = paths.standalone(program.environmentAnchor).prefix
        guard paths.prefix.standardizedFileURL.path == expected.standardizedFileURL.path else {
            throw BridgeError("Select the matching Windows environment for this program.")
        }
        let scaling = try metalFX?.validated()
        let initial = try program.preview(paths: paths)
        if let issue = initial.blockers.first { throw BridgeError(issue) }
        let provider = try requireReadyRuntime()
        try await preparePrefix(using: provider, stopExistingServer: false)
        try verifyPreparedPrefix()
        let plan = try program.preview(paths: paths)
        guard initial.executable == plan.executable else { throw BridgeError("The executable changed during setup. Select it again.") }
        try await prepareGame(plan, provider: provider)
        let command = CommandPlan.configured(paths, arguments: [program.executable.path] + plan.arguments,
                                             plan: plan, metalFX: scaling, directory: program.directory)
        let output = log("standalone")
        return ManagedLaunch(process: try ProcessRunner.start(command, log: output), log: output)
    }
}

/// Only report a hint when the diagnostic output contains a corresponding symptom.
public enum LaunchDiagnosis {
    public static func hint(for output: String) -> String? {
        let text = output.lowercased()
        if text.contains("illegal instruction") || text.contains("status_illegal_instruction") ||
           text.contains("0xc000001d") || text.contains("exception code c000001d") {
            return "The process reported an illegal CPU instruction. For a 64-bit game, choose Settings → Run engine check and compare the AVX and AVX2 results with the game’s requirements."
        }
        if text.contains("failed to create mtlresidencyset") {
            return "Metal could not allocate the resources needed by this DirectX 12 engine. If the game supports DirectX 11, choose it in the game and GameBridge."
        }
        if text.contains("vk_error_device_lost") || text.contains("lost vkdevice") {
            return "The Vulkan driver lost access to the GPU while drawing. Run the engine check in Settings. If the game supports DirectX 11, try that option."
        }
        if text.contains("runninginstallscript") || text.contains("steamservice.exe") {
            return "Steam’s first-run setup may be incomplete. Check the prerequisite inventory and restart Steam."
        }
        if text.contains("dxgi_error_unsupported") || text.contains("createswapchainforhwnd failed") {
            return "Check the game’s renderer and DXGI selection. Close Steam before changing graphics settings."
        }
        if text.contains("vk_error_feature_not_present") || text.contains("vk_error_extension_not_present") {
            return "The Vulkan driver lacks a requested feature. Check for another renderer supported by the game."
        }
        if text.contains("c0000135") || text.contains("err:module:import_dll") {
            return "A Windows dependency could not load. Check the executable’s architecture and missing runtime files."
        }
        if text.contains("c000007b") || text.contains("bad exe format") {
            return "Check that the program and its DLLs match the selected Windows architecture."
        }
        return nil
    }
}

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import GameBridgeCore

@MainActor final class BridgeModel: ObservableObject {
    static let experimentalBuild = Bundle.main.bundleIdentifier == "org.gamebridge.GameBridge.experimental"
    static let appName = experimentalBuild ? "GameBridge Experimental" : "GameBridge"
    let isExperimental: Bool
    var usesManagedEngine: Bool {
        isExperimental && ExperimentalEngine.choices.contains(settings.providerID) && settings.runtimeRootPath == nil
    }
    var engineInstallIssue: String? {
        usesManagedEngine ? ExperimentalEngine.installationIssue(settings.providerID) : nil
    }
    @Published var selection = "Library"
    @Published var selectedID = ""
    @Published var search = ""
    @Published var catalogSearch = ""
    @Published var installedOnly = false
    @Published var showAddGame = false
    @Published var selectedProgram: WindowsProgram?
    @Published private(set) var programs: [WindowsProgram] = []
    @Published private(set) var programLoadFailed = false
    @Published var editingGame: GameProfile?
    @Published var games: [GameProfile] = []
    @Published var busy = false
    @Published var status = "Library ready."
    @Published var problem: String?
    @Published var runtimeVersion: String?
    @Published var runtimeDetected = false
    @Published var providerName = "Game runtime"
    @Published var runtimeProviderID: String?
    @Published private(set) var usesRosetta = false
    @Published var runtimeGraphicsCapabilities: [String] = []
    @Published var runtimeState = "Not inspected"
    @Published var runtimeIssues: [String] = []
    @Published var runtimeInspectionDate: Date?
    @Published private(set) var engineCheck: EngineCheckReport?
    // Reports stay on this Mac and expire when the app closes. Only restore the
    // active report after the selected provider has passed integrity checks.
    private var sessionChecks: [String: EngineCheckReport] = [:]
    func lastCheck(for id: String) -> EngineCheckReport? { sessionChecks[id] }
    func checkWarning(for plan: GameCompatibilityPlan) -> String? {
        engineCheck?.warning(for: plan, alternatives: ExperimentalEngine.choices.compactMap { sessionChecks[$0] })
    }
    @Published var runtimeInspecting = false
    @Published var prefixReady = false
    @Published private(set) var prefixOwnershipIssue: String?
    @Published var steamInstalled = false
    @Published var events: [ActivityEvent] = []
    @Published var sessions: [GameSession] = []
    @Published var sessionRecoveryURL: URL?
    @Published var macPoE2: URL?
    @Published var poe2Staged = false
    @Published var poe2State: GameInstallationState = .unknown
    @Published var installations: [String: GameInstallation] = [:]
    @Published var network: NetworkReport?
    @Published var networkDate: Date?
    @Published var settings = BridgeSettings()
    @Published var libraryLoadFailed = false
    @Published var settingsLoadFailed = false
    @Published var operationPhase: String?
    @Published var operationFraction: Double?
    @Published var lastExport: URL?
    @Published var snapshotDate = Date()
    @Published var libraryRefreshing = false
    @Published private(set) var inspectedLibraryRoots: [URL] = []
    @Published var demoScenario = "Library"
    let demoMode: Bool
    let safeMode: Bool
    private let experimentalLaunchFlag: Bool
    let dataRoot: URL
    let dataAccessIssue: String?
    private let dataLock: DataRootLock?
    let settingsStore: BridgeSettingsStore
    let libraryStore: GameLibraryStore
    let activityStore: ActivityStore
    private var sessionManager: SessionManager
    private var operationTask: Task<Void, Never>?
    private var operationGeneration = UUID()
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration = UUID()
    private var sessionRefreshTask: Task<Void, Never>?
    private var sessionRefreshRequested = false
    private var inspectionTask: Task<Void, Never>?
    private var inspectionGeneration = UUID()
    private var networkTask: Task<Void, Never>?
    private var art: [String: NSImage] = [:]
    private let commandWine: URL?
    private let commandWineIsExplicit: Bool
    private let commandCache: URL?
    private var readiness = false

    init(arguments args: [String] = CommandLine.arguments, experimental: Bool? = nil) {
        isExperimental = experimental ?? Self.experimentalBuild
        func option(_ name: String) -> String? {
            guard let index = args.firstIndex(of: name), args.count > index + 1 else { return nil }
            return args[index + 1]
        }
        demoMode = args.contains("--demo") || ProcessInfo.processInfo.environment["GAMEBRIDGE_DEMO"] == "1"
        experimentalLaunchFlag = args.contains("--allow-experimental")
        safeMode = demoMode || args.contains("--safe-mode")
            || RuntimePolicy.environmentSafeMode
        let config = demoMode ? [:] : Bundle.main.url(forResource: "Development", withExtension: "plist")
            .flatMap { NSDictionary(contentsOf: $0) as? [String: String] } ?? [:]
        let requestedRoot = demoMode
            ? FileManager.default.temporaryDirectory.appendingPathComponent("GameBridge-Preview-\(UUID().uuidString)")
            : (option("--data-dir") ?? config["dataDirectory"]).map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(Self.appName)
        let lock: DataRootLock?
        do {
            lock = demoMode ? nil : try DataRootLock(root: requestedRoot)
            dataAccessIssue = nil
        } catch {
            lock = nil
            dataAccessIssue = error.localizedDescription
        }
        dataLock = lock
        dataRoot = lock?.root ?? requestedRoot
        commandWineIsExplicit = !demoMode && option("--runtime-wine") != nil
        commandWine = demoMode ? nil : (option("--runtime-wine") ?? config["wineExecutable"]).map { URL(fileURLWithPath: $0) }
        commandCache = demoMode ? nil : (option("--metal-cache-dir") ?? config["shaderCache"]).map { URL(fileURLWithPath: $0) }
        settingsStore = BridgeSettingsStore(url: dataRoot.appendingPathComponent("settings.json"))
        libraryStore = GameLibraryStore(url: dataRoot.appendingPathComponent("library.json"))
        activityStore = ActivityStore(url: dataRoot.appendingPathComponent("activity.json"))
        sessionManager = SessionManager(url: dataRoot.appendingPathComponent("sessions.json"))
        guard dataAccessIssue == nil else { return }
        var loadedSettings = BridgeSettings()
        var initialProblems: [String] = []
        do { loadedSettings = try settingsStore.load() }
        catch { initialProblems.append("Settings: \(error.localizedDescription)"); settingsLoadFailed = true }
        if !demoMode, loadedSettings.runtimeRootPath == nil,
           loadedSettings.providerID == "wine-staging-11.17",
           isExperimental || Self.bundledProviderRoot(id: ExperimentalEngine.id) != nil {
            loadedSettings.providerID = isExperimental ? ExperimentalEngine.recommended(on: .current) : ExperimentalEngine.id
            loadedSettings.allowExperimentalProviders = true
        }
        loadedSettings.safeMode = safeMode
        settings = loadedSettings
        do { games = try libraryStore.load() }
        catch { initialProblems.append("Library: \(error.localizedDescription)"); libraryLoadFailed = true }
        if !demoMode {
            do { programs = try WindowsProgramStore(root: dataRoot).load() }
            catch { initialProblems.append("Could not load Windows shortcuts. " + error.localizedDescription); programLoadFailed = true }
        }
        do { events = try activityStore.load() }
        catch { initialProblems.append("Activity: \(error.localizedDescription)") }
        selectedID = games.first(where: { $0.id == loadedSettings.selectedGameID })?.id ?? games.first?.id ?? ""
        if demoMode {
            if let scenario = option("--demo-scenario") { demoScenario = scenario.capitalized }
            games = Array(GameCatalog.starterGames.prefix(4).map(\.profile))
            selectedID = games.first?.id ?? ""
            do { try libraryStore.save(games) } catch { initialProblems.append(error.localizedDescription) }
            status = "Safe preview. All runtime, Steam and game launches are disabled."
        } else if safeMode {
            status = "Library ready. Steam and game launches are disabled for this session."
        }
        if !initialProblems.isEmpty { problem = initialProblems.joined(separator: "\n"); status = "Some local data needs attention." }
        // Startup reads local metadata and claims the data directory without starting the runtime.
        refresh()
        if !demoMode { requestRuntimeInspection() }
    }

    static func bundledProviderRoot(id: String) -> URL? {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("Providers/\(id)"),
              FileManager.default.fileExists(atPath: root.appendingPathComponent("provider.json").path) else {
            return nil
        }
        return root
    }

    func reusePoE2Files() {
        guard let source = macPoE2, canLaunch, !libraryRefreshing, !busy,
              poe2State == .notInstalled, !poe2Staged else { return }
        guard !sessionManager.hasBlockingSession() else {
            problem = "Exit Windows Steam from its Steam menu, wait for it to close, then retry."
            return
        }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.valvesoftware.steam").isEmpty else {
            problem = "Quit Mac Steam and the game before reusing files."
            return
        }
        let current = paths
        perform("Preparing Path of Exile 2…") {
            try self.requireLaunchPermission()
            let generation = self.operationGeneration
            let worker = Task.detached(priority: .utility) { [weak self] in
                return try PoE2Setup.prepare(paths: current, source: source) { [weak self] count in
                    Task { @MainActor [weak self] in
                        self?.updateProgress(.init(phase: "Cloned " + String(count) + " shared files…"), generation: generation)
                    }
                }
            }
            let staged = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            self.poe2Staged = true
            let size = ByteCountFormatter.string(fromByteCount: staged.bytes, countStyle: .file)
            self.record("Prepared \(staged.files) files (\(size)). Choose Install in Windows Steam and keep the default C: library. Steam will check what it can reuse.", operation: "Path of Exile 2")
        }
    }

    var paths: BridgePaths {
        let resolvedProviderRoot: URL?
        if let explicit = settings.runtimeRootPath {
            resolvedProviderRoot = URL(fileURLWithPath: explicit)
        } else if let bundled = Self.bundledProviderRoot(id: settings.providerID) {
            resolvedProviderRoot = bundled
        } else if settings.providerID == "wine-staging-11.17" {
            resolvedProviderRoot = nil
        } else {
            resolvedProviderRoot = dataRoot.appendingPathComponent("runtimes/\(settings.providerID)")
        }
        return BridgePaths(root: dataRoot, wineOverride: commandWineIsExplicit || (settings.runtimeRootPath == nil && settings.providerID == "wine-staging-11.17") ? commandWine : nil,
            shaderCache: settings.shaderCachePath.map { URL(fileURLWithPath: $0) } ?? commandCache,
            prefixOverride: settings.prefixPath.map { URL(fileURLWithPath: $0) },
            providerRoot: resolvedProviderRoot)
    }
    var service: BridgeService { BridgeService(paths: paths, policy: RuntimePolicy(safeMode: safeMode, allowExperimentalProviders: experimentalProvidersEnabled)) }
    var selectedGame: GameProfile? { games.first { $0.id == selectedID } }
    var visibleGames: [GameProfile] {
        games.filter { (!installedOnly || isInstalled($0)) && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)) }
            .sorted { lhs, rhs in
                let li = isInstalled(lhs), ri = isInstalled(rhs)
                if li != ri { return li }
                let lv = effectiveCompatibility(lhs).status == .verified, rv = effectiveCompatibility(rhs).status == .verified
                if lv != rv { return lv }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
    }
    var catalogGames: [GameCatalogEntry] {
        GameCatalog.starterGames.filter { entry in
            catalogSearch.isEmpty || entry.profile.title.localizedCaseInsensitiveContains(catalogSearch)
                || entry.tags.joined(separator: " ").localizedCaseInsensitiveContains(catalogSearch)
        }
    }
    var installedCount: Int { games.filter(isInstalled).count }
    var engineName: String { demoMode ? "Preview environment" : providerName }
    var experimentalProvidersEnabled: Bool {
        experimentalLaunchFlag || settings.allowExperimentalProviders || Self.bundledProviderRoot(id: settings.providerID) != nil
    }
    var canPrepareSteam: Bool { !safeMode && !demoMode && readiness && !busy }
    var canLaunch: Bool { canPrepareSteam && steamInstalled && prefixOwnershipIssue == nil }
    var canRunSteamAction: Bool { steamInstalled ? canLaunch : canPrepareSteam }
    var steamActionTitle: String {
        steamInstalled ? "Open Steam" : "Install Steam"
    }
    var steamActionBlocker: String? {
        if safeMode { return "Launches are disabled in safe preview mode." }
        if runtimeInspecting { return "Verifying engine files…" }
        if busy { return operationPhase ?? "Another operation is running." }
        if !readiness { return "Runtime needs setup. Open Settings to check requirements." }
        if steamInstalled, let issue = prefixOwnershipIssue { return issue }
        return nil
    }
    var readinessSummary: String {
        if safeMode { return "Safe preview · launches disabled" }
        if runtimeInspecting { return "Checking engine…" }
        if let issue = engineInstallIssue { return issue }
        if !runtimeDetected { return "Runtime needs setup" }
        if !readiness { return runtimeIssues.first ?? "Check the selected engine in Settings" }
        if !programs.isEmpty && readiness && (!steamInstalled || games.isEmpty) { return "Windows engine ready" }
        if !steamInstalled { return "Install Steam or open a program" }
        if !prefixReady { return "Steam needs setup" }
        if installedCount == 0 { return "Download a game in Steam" }
        return "Ready to play"
    }
    func effectiveCompatibility(_ game: GameProfile) -> GameCompatibility {
        GameCatalog.compatibility(for: game, providerID: usesManagedEngine ? settings.providerID : runtimeProviderID)
    }
    func runSteamAction() {
        if !steamInstalled { installSteam() }
        else { openSteam() }
    }
    var libraryRoots: [URL] { inspectedLibraryRoots }
    func isInstalled(_ game: GameProfile) -> Bool { installations[game.id]?.state == .installed }
    func installationText(_ game: GameProfile) -> String {
        switch installations[game.id]?.state {
        case .installed: return "Installed"
        case .installing: return "Installing"
        case .updating: return "Updating"
        case .notInstalled: return "Not installed"
        case .unavailable: return "Library unavailable"
        case .unknown, .none: return "Installation unknown"
        }
    }
    func installationReason(_ game: GameProfile) -> String { installations[game.id]?.reason ?? "Refresh or choose an installation folder to inspect local files." }
    func compatibilityText(_ game: GameProfile) -> String {
        switch effectiveCompatibility(game).status {
        case .verified: return "Verified"
        case .untested: return "Untested"
        case .experimental: return "Experimental"
        case .unsupported: return "Unsupported"
        }
    }
    func canLaunchGame(_ game: GameProfile, install: Bool = false) -> Bool {
        guard canLaunch, let runtimeProviderID,
              BridgeService.gameLaunchIssue(game, install: install, providerID: runtimeProviderID,
                                            graphicsCapabilities: runtimeGraphicsCapabilities) == nil else { return false }
        return install || (isInstalled(game) && !sessionManager.hasActiveSession(gameID: game.id))
    }
    func graphicsIssue(_ game: GameProfile) -> String? {
        guard runtimeDetected && !runtimeInspecting else { return nil }
        return GameCompatibilityPlan.requirementIssue(game, capabilities: runtimeGraphicsCapabilities)
    }
    /// Most recent game session for this title (stale history entries never win over newer ones).
    func session(for game: GameProfile) -> GameSession? {
        // Prefer the newest active session so an older live one is never masked by a newer ended record.
        let matching = sessions.filter { $0.gameID == game.id && $0.isGameSession }
        return matching.filter(\.isActive).max { $0.createdAt < $1.createdAt } ?? matching.max { $0.createdAt < $1.createdAt }
    }
    enum SessionDisplay: Equatable { case none, launching, running, stopping, unconfirmed }
    /// What the library should show for a game's session. Only a confirmed `.running` session on an
    /// installed game is "Running"; a stale unverified session on an uninstalled game shows nothing.
    func sessionDisplay(for game: GameProfile) -> SessionDisplay {
        guard let session = session(for: game), session.isActive else { return .none }
        switch session.state {
        case .running: return isInstalled(game) ? .running : .unconfirmed
        case .launchRequested, .launcherActive, .handoffPending: return .launching
        case .stopping: return .stopping
        case .unverified: return isInstalled(game) ? .unconfirmed : .none
        case .ended, .failed: return .none
        }
    }
    /// Runtime issues worth an orange warning: drops informational notes and the experimental
    /// warning once experimental launches are already allowed.
    var actionableRuntimeIssues: [String] {
        runtimeIssues.filter { issue in
            if issue.hasPrefix("File integrity was checked without starting Wine") { return false }
            if issue.hasPrefix("Experimental provider.") && experimentalProvidersEnabled { return false }
            return true
        }
    }
    @Published var searchFocusRequest = 0
    func sessionText(_ session: GameSession) -> String {
        switch session.state {
        case .launchRequested: return "Launch requested"
        case .launcherActive: return "Launcher active"
        case .handoffPending: return "Waiting for game confirmation. If startup pauses, check for a macOS Documents folder permission prompt."
        case .running: return "Running"
        case .stopping: return "Stopping"
        case .ended: return "Ended"
        case .failed: return "Failed"
        case .unverified: return "Session unverified"
        }
    }
    func artwork(_ game: GameProfile, hero: Bool) -> NSImage? {
        guard !demoMode else { return nil }
        let candidates = hero
            ? ["library_hero.jpg", "library_header.jpg", "header.jpg"]
            : ["library_header.jpg", "header.jpg", "library_hero.jpg", "library_capsule.jpg", "library_600x900.jpg"]
        let key = "\(game.id)/\(hero ? "hero" : "card")"
        if let image = art[key] { return image }
        let gameDir = paths.steam.deletingLastPathComponent().appendingPathComponent("appcache/librarycache/\(game.id)")
        let fm = FileManager.default
        let nestedDirs = ((try? fm.contentsOfDirectory(at: gameDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        for name in candidates {
            for dir in [gameDir] + nestedDirs {
                if let image = NSImage(contentsOf: dir.appendingPathComponent(name)) { art[key] = image; return image }
            }
        }
        return nil
    }
    func refresh(force: Bool = true) {
        guard dataAccessIssue == nil else { return }
        if !force && libraryRefreshing { return }
        snapshotDate = Date()
        if demoMode {
            runtimeDetected = demoScenario == "Installed"; runtimeVersion = runtimeDetected ? "Preview provider" : nil; runtimeState = "Preview only"
            runtimeIssues = ["This preview uses temporary app data and never starts external processes."]
            prefixReady = runtimeDetected; steamInstalled = runtimeDetected; readiness = false
            busy = demoScenario == "Setup"; operationPhase = busy ? "Preview download · 48%" : nil; operationFraction = busy ? 0.48 : nil
            if demoScenario == "Failure" { problem = "Preview: runtime component validation failed. The previous provider and all game files were preserved." }
            installations = Dictionary(uniqueKeysWithValues: games.enumerated().map { index, game in
                let state: GameInstallationState = demoScenario == "Offline" ? .unavailable : demoScenario == "Installed" ? (index == 0 ? .installed : .notInstalled) : .unknown
                return (game.id, GameInstallation(state: state, directory: nil,
                    reason: demoScenario == "Offline" ? "Preview: this selected library is temporarily unavailable." : "Preview profile. No real game files have been inspected."))
            })
            return
        }
        guard !busy else { return }
        refreshTask?.cancel()
        sessionRefreshTask?.cancel(); sessionRefreshTask = nil
        sessionRefreshRequested = false
        let generation = UUID(); refreshGeneration = generation
        let currentPaths = paths
        let profiles = games
        let chosenRoots = settings.libraryRoots.map { URL(fileURLWithPath: $0) }
        let macLibrary = (safeMode || !usesManagedEngine) ? nil :
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("Steam")
        let manager = sessionManager
        libraryRefreshing = true
        refreshTask = Task {
            let worker = Task.detached(priority: .utility) { () -> LibrarySnapshot? in
                let primary = currentPaths.steam.deletingLastPathComponent().appendingPathComponent("steamapps")
                let windowsRoots = (try? GameInstallationDiscovery.discoverLibraryRoots(selectedRoot: primary,
                    driveMappings: ["c": currentPaths.prefix.appendingPathComponent("drive_c"), "z": URL(fileURLWithPath: "/")])) ?? [primary]
                let roots = Array(Set((windowsRoots + chosenRoots).map(\.standardizedFileURL))).sorted { $0.path < $1.path }
                let native = macLibrary.flatMap { PoE2Setup.macGame(in: $0) }
                let windows = PoE2Setup.windowsInstallation(roots: roots)
                let autoDiscovered = GameInstallationDiscovery.discoverInstalledGames(libraryRoots: roots).filter {
                    $0.id != PoE2Setup.profile.id || windows.state != .notInstalled
                }
                let existingIDs = Set(profiles.map(\.id))
                let mergedProfiles = profiles + autoDiscovered.filter { !existingIDs.contains($0.id) }
                var installs: [String: GameInstallation] = [:]
                for game in mergedProfiles {
                    guard !Task.isCancelled else { return nil }
                    installs[game.id] = game.id == PoE2Setup.profile.id && game.installDirectory == nil ? windows :
                        GameInstallationDiscovery.inspectWindows(profile: game, libraryRoots: roots)
                }
                guard !Task.isCancelled else { return nil }
                var issue: String?
                do { try manager.refresh() } catch { issue = error.localizedDescription }
                let activeService = BridgeService(paths: currentPaths)
                var ownershipIssue: String?
                if let providerID = currentPaths.providerManifest?.id {
                    do { try activeService.verifyPrefixOwnership(providerID: providerID) }
                    catch { ownershipIssue = error.localizedDescription }
                }
                var prefixVerified = false
                if currentPaths.prefixReady {
                    do {
                        try activeService.verifyPreparedPrefix()
                        prefixVerified = true
                    } catch { issue = issue ?? error.localizedDescription }
                }
                return LibrarySnapshot(runtimeDetected: FileManager.default.isExecutableFile(atPath: currentPaths.wine.path),
                    prefixReady: prefixVerified, prefixOwnershipIssue: ownershipIssue, steamInstalled: currentPaths.steamInstalled,
                    discoveredProfiles: autoDiscovered,
                    macPoE2: native, poe2State: windows.state, poe2Staged: PoE2Setup.hasSharedData(steamApps: primary),
                    installations: installs, roots: roots, sessions: manager.sessions, issue: issue)
            }
            let snapshot = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, self.refreshGeneration == generation, let snapshot else { return }
            self.runtimeDetected = snapshot.runtimeDetected; self.prefixReady = snapshot.prefixReady; self.steamInstalled = snapshot.steamInstalled
            self.prefixOwnershipIssue = snapshot.prefixOwnershipIssue
            self.macPoE2 = snapshot.macPoE2
            self.poe2Staged = snapshot.poe2Staged
            self.poe2State = snapshot.poe2State
            if !self.libraryLoadFailed {
                let existingIDs = Set(self.games.map(\.id))
                if snapshot.discoveredProfiles.contains(where: { !existingIDs.contains($0.id) }) {
                    do {
                        self.games = try self.libraryStore.mergeDiscovered(snapshot.discoveredProfiles)
                        if self.selectedID.isEmpty { self.selectedID = self.games.first?.id ?? "" }
                    } catch { self.problem = error.localizedDescription }
                }
            }
            self.sessionRecoveryURL = manager.recoveredHistoryURL
            self.installations = snapshot.installations; self.inspectedLibraryRoots = snapshot.roots; self.sessions = snapshot.sessions
            self.libraryRefreshing = false; self.refreshTask = nil; self.snapshotDate = Date()
            if let issue = snapshot.issue { self.problem = issue }
            if self.sessionRefreshRequested { self.refreshSessions() }
        }
    }
    /// Observe Steam installation completion when its launcher exits.
    func refreshSessions() {
        guard !demoMode else { return }
        sessionRefreshRequested = true
        guard !busy, !libraryRefreshing, sessionRefreshTask == nil else { return }
        sessionRefreshRequested = false
        let generation = refreshGeneration
        let manager = sessionManager
        let currentPaths = paths
        sessionRefreshTask = Task {
            let worker = Task.detached(priority: .utility) { () -> (sessions: [GameSession], steamInstalled: Bool, issue: String?) in
                var issue: String?
                do { try manager.refresh() } catch { issue = error.localizedDescription }
                return (manager.sessions, currentPaths.steamInstalled, issue)
            }
            let snapshot = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, self.refreshGeneration == generation else { return }
            self.sessionRefreshTask = nil
            self.sessionRecoveryURL = manager.recoveredHistoryURL
            if self.sessions != snapshot.sessions { self.sessions = snapshot.sessions }
            if self.steamInstalled != snapshot.steamInstalled { self.steamInstalled = snapshot.steamInstalled }
            if let issue = snapshot.issue { self.problem = issue }
            if self.sessionRefreshRequested { self.refreshSessions() }
        }
    }
    func record(_ message: String, operation: String = "Library", severity: ActivitySeverity = .info,
                gameID: String? = nil, recovery: String? = nil) {
        status = message
        if let app = NSApp {
            NSAccessibility.post(element: app, notification: .announcementRequested,
                userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        let event = ActivityEvent(operation: operation, message: message, severity: severity,
            gameID: gameID, engineID: runtimeProviderID ?? settings.providerID, recovery: recovery)
        do { events = try activityStore.append(event) }
        catch { problem = "Activity could not be saved: \(error.localizedDescription)" }
    }
    func perform(_ title: String, action: @escaping () async throws -> Void) {
        guard !busy else { return }
        refreshTask?.cancel(); refreshGeneration = UUID(); libraryRefreshing = false
        sessionRefreshTask?.cancel(); sessionRefreshTask = nil
        let generation = UUID(); operationGeneration = generation
        busy = true; problem = nil; operationPhase = title; operationFraction = nil
        record(title, operation: title)
        operationTask = Task {
            defer { busy = false; operationPhase = nil; operationFraction = nil; operationTask = nil; refresh() }
            do { try Task.checkCancellation(); try await action() }
            catch is CancellationError { record("Operation cancelled.", operation: title, severity: .warning) }
            catch {
                problem = error.localizedDescription
                record(error.localizedDescription, operation: title, severity: .error, recovery: "Review the details, then retry this operation.")
            }
        }
    }
    func cancelOperation() {
        if demoMode { setDemoScenario("Library"); status = "Preview operation cancelled. No external process was started."; return }
        if operationTask != nil {
            operationGeneration = UUID(); operationPhase = "Cancelling…"; status = "Cancelling the current operation…"
        }
        operationTask?.cancel(); networkTask?.cancel()
    }
    func setDemoScenario(_ scenario: String) {
        demoScenario = scenario; problem = nil; refresh()
        status = "Safe preview: \(scenario.lowercased()) state."
    }
    func updateProgress(_ progress: RuntimeInstallProgress, generation: UUID) {
        guard busy && operationGeneration == generation else { return }
        operationPhase = progress.phase; operationFraction = progress.fraction
        if let completed = progress.completedBytes {
            let formatter = ByteCountFormatter()
            operationPhase = "\(progress.phase) · \(formatter.string(fromByteCount: completed))"
            if let total = progress.totalBytes { operationPhase! += " of \(formatter.string(fromByteCount: total))" }
        }
    }
    func requestRuntimeInspection(recordResult: Bool = false) {
        guard !demoMode else { return }
        inspectionTask?.cancel()
        let generation = UUID(); inspectionGeneration = generation
        let currentService = service
        engineCheck = nil
        readiness = false; runtimeVersion = nil; runtimeState = "Inspecting files"; runtimeInspecting = true
        inspectionTask = Task {
            let worker = Task.detached(priority: .utility) { currentService.runtimeInspection() }
            let inspection = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, self.inspectionGeneration == generation else { return }
            self.runtimeVersion = inspection.displayVersion
            self.providerName = inspection.manifest?.name ?? "Game runtime"
            self.runtimeProviderID = inspection.manifest?.id
            self.usesRosetta = inspection.manifest?.rosettaRequired == true
            self.runtimeGraphicsCapabilities = inspection.manifest?.graphicsCapabilities ?? []
            self.runtimeState = inspection.state.rawValue.capitalized
            self.runtimeIssues = inspection.issues
            self.readiness = inspection.canLaunch(allowExperimentalProviders: currentService.policy.allowExperimentalProviders)
            if self.usesManagedEngine, let previous = self.sessionChecks[self.settings.providerID] {
                if self.readiness, let manifest = inspection.manifest, previous.provider == manifest.id,
                   previous.version == manifest.version, previous.macOS == EngineHost.current.osVersion {
                    self.engineCheck = previous
                } else {
                    self.sessionChecks[self.settings.providerID] = nil
                }
            }
            self.runtimeInspectionDate = Date(); self.runtimeInspecting = false; self.inspectionTask = nil
            if recordResult { self.record("Runtime files inspected. No runtime was started.", operation: "Inspect runtime") }
        }
    }
    func checkRuntime() async {
        guard !busy && !runtimeInspecting else { return }
        refresh(); requestRuntimeInspection(recordResult: true)
        await inspectionTask?.value
    }
    func runEngineCheck() {
        guard canPrepareSteam, !libraryRefreshing, usesManagedEngine, settings.providerID != ExperimentalEngine.id else { return }
        guard !sessionManager.hasBlockingSession() else {
            problem = "Close running games and Windows Steam before checking the engine."
            return
        }
        let activeService = service
        engineCheck = nil
        sessionChecks[settings.providerID] = nil
        perform("Checking Windows support…") {
            try self.requireLaunchPermission()
            let generation = self.operationGeneration
            let result = try await activeService.checkEngine { [weak self] progress in
                Task { @MainActor [weak self] in self?.updateProgress(progress, generation: generation) }
            }
            try Task.checkCancellation()
            self.sessionChecks[result.provider] = result
            self.engineCheck = result
            self.record(result.summary, operation: "Windows support check",
                        severity: result.checks.allSatisfy { $0.state == .passed } ? .info : .warning)
        }
    }

    func installRuntime(repair: Bool = false) {
        guard !libraryRefreshing && !sessionManager.hasBlockingSession() else {
            problem = "Resolve active launchers in Activity before replacing runtime files."; return
        }
        guard !demoMode else { record("Runtime setup is disabled in safe preview.", severity: .warning); return }
        if let issue = engineInstallIssue { problem = issue; return }
        if usesManagedEngine && (safeMode || repair || runtimeDetected || runtimeInspecting) {
            problem = "This download only installs a missing engine outside safe mode."
            return
        }
        let activeService = service
        perform(repair ? "Repairing runtime…" : "Preparing runtime…") { [self] in
            let generation = self.operationGeneration
            let progress: @Sendable (RuntimeInstallProgress) -> Void = { [weak self] update in
                Task { @MainActor [weak self] in self?.updateProgress(update, generation: generation) }
            }
            if self.usesManagedEngine {
                self.runtimeVersion = try await ExperimentalEngine.install(in: self.dataRoot, providerID: self.settings.providerID, progress: progress)
            } else {
                self.runtimeVersion = try await (repair ? activeService.repairRuntime(progress: progress) : activeService.installRuntime(progress: progress))
            }
            self.requestRuntimeInspection()
            self.record("Runtime files are ready. Live runtime and gameplay checks remain pending.", operation: "Runtime setup")
        }
    }
    func rollbackRuntime() {
        guard !libraryRefreshing && !sessionManager.hasBlockingSession() else {
            problem = "Resolve active launchers in Activity before restoring runtime files."; return
        }
        guard !demoMode else { return }
        perform("Restoring previous runtime…") {
            let activeService = self.service
            let worker = Task.detached(priority: .utility) { try activeService.rollbackRuntime() }
            self.runtimeVersion = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            self.requestRuntimeInspection()
            self.record("Previous runtime restored.", operation: "Runtime rollback")
        }
    }
    func migrateLegacyEnvironment() {
        guard !demoMode && !busy && !libraryRefreshing && !sessionManager.hasBlockingSession() else { return }
        let activeService = service
        perform("Migrating legacy environment receipt…") {
            let worker = Task.detached(priority: .utility) { try activeService.migrateLegacyPrefixReceipt() }
            try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            self.record("Known legacy environment receipt migrated. Its original marker was preserved.", operation: "Environment recovery")
        }
    }
    private func requireLaunchPermission() throws {
        guard !safeMode && !demoMode else { throw BridgeError("Steam and game launches are disabled for this session. Final live testing needs explicit authorization.") }
    }
    func prepareSteamEnvironment() {
        perform("Preparing Steam environment…") {
            try self.requireLaunchPermission()
            let reservation = try self.sessionManager.reserveAuxiliary(title: "Prepare Steam environment",
                providerID: self.runtimeProviderID ?? self.settings.providerID, prefix: self.paths.prefix)
            do {
                try await self.service.preparePrefix()
                try self.sessionManager.finishTracking(sessionID: reservation.id)
                self.record("Steam environment prepared. No Steam client or game was opened.", operation: "Environment setup")
            } catch {
                try? self.sessionManager.recordLaunchFailure(sessionID: reservation.id, error: error)
                throw error
            }
        }
    }
    func installSteam() {
        perform("Installing Steam…") { [self] in
            try self.requireLaunchPermission()
            let generation = self.operationGeneration
            let progress: @Sendable (RuntimeInstallProgress) -> Void = { [weak self] update in
                Task { @MainActor [weak self] in self?.updateProgress(update, generation: generation) }
            }
            let reservation = try self.sessionManager.reserveAuxiliary(title: "Install Steam",
                providerID: self.runtimeProviderID ?? self.settings.providerID, prefix: self.paths.prefix)
            do {
                let launch = try await self.service.installSteam(progress: progress)
                _ = try self.sessionManager.registerAuxiliary(launch: launch, reservationID: reservation.id)
                self.sessions = self.sessionManager.sessions
                self.record("Steam is installed and starting — this can take a minute the first time. Sign in and download a game; it will appear here automatically.", operation: "Steam setup")
            } catch {
                try? self.sessionManager.recordLaunchFailure(sessionID: reservation.id, error: error)
                throw error
            }
        }
    }
    func openSteam() {
        perform("Opening Steam…") { [self] in
            try self.requireLaunchPermission()
            let activeService = self.service
            let providerID = activeService.paths.providerManifest?.id ?? self.settings.providerID
            try activeService.verifyPrefixOwnership(providerID: providerID)
            var reservation: GameSession?
            while reservation == nil {
                switch try self.sessionManager.requestOpenSteam(providerID: providerID, prefix: activeService.paths.prefix) {
                case .reserved(let request):
                    reservation = request
                case .activateLauncher(let process):
                    if let app = NSRunningApplication(processIdentifier: process.processIdentifier), process.isRunning {
                        if app.isHidden { _ = app.unhide() }
                        if app.isActive || app.activate(from: .current, options: [.activateAllWindows]) {
                            self.record("Brought the existing Steam client forward.", operation: "Open Steam")
                            return
                        }
                    }
                    if process.isRunning {
                        throw BridgeError("The owned Steam launcher is active, but its window could not be brought forward.")
                    }
                }
            }
            guard let reservation else { return }
            do {
                try await self.reconcilePrefixForLaunch(using: activeService, reservation: reservation)
                self.operationPhase = "Opening Steam…"
                let worker = Task.detached(priority: .utility) { try await activeService.launch(.open) }
                let launch = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                _ = try self.sessionManager.registerAuxiliary(launch: launch, reservationID: reservation.id)
                self.sessions = self.sessionManager.sessions
                self.record("Steam launch requested.", operation: "Open Steam")
            } catch {
                try? self.sessionManager.recordLaunchFailure(sessionID: reservation.id, error: error)
                throw error
            }
        }
    }
    private func reconcilePrefixForLaunch(using activeService: BridgeService, reservation: GameSession) async throws {
        let check = Task.detached(priority: .utility) {
            (try? activeService.verifyPreparedPrefix()) != nil
        }
        let prepared = await withTaskCancellationHandler { await check.value } onCancel: { check.cancel() }
        try Task.checkCancellation()
        guard !prepared else { return }
        guard activeService.paths.steamInstalled else { throw BridgeError("Set up Steam before launching.") }
        try sessionManager.requireExclusivePrefix(for: reservation)
        operationPhase = "Updating Steam engine…"
        try await activeService.preparePrefix(stopExistingServer: false)
        prefixReady = true
    }
    var visiblePrograms: [WindowsProgram] {
        programs.filter { program in
            search.isEmpty || program.title.localizedCaseInsensitiveContains(search)
                || program.executable.lastPathComponent.localizedCaseInsensitiveContains(search)
                || program.source?.localizedCaseInsensitiveContains(search) == true
        }
    }

    func chooseProgram(inEnvironmentOf related: WindowsProgram? = nil) {
        guard !demoMode, !busy, dataAccessIssue == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["exe", "info", "item"].compactMap { UTType(filenameExtension: $0) }
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Inspect"
        panel.message = "Choose a Windows .exe, GOG goggame-*.info or Epic .item file."
        if let related {
            let drive = paths.standalone(related.environmentAnchor).prefix.appendingPathComponent("drive_c")
            if FileManager.default.fileExists(atPath: drive.path) { panel.directoryURL = drive }
        }
        guard panel.runModal() == .OK, let file = panel.url else { return }
        var folder: URL?
        if file.pathExtension.lowercased() == "item" {
            let game = NSOpenPanel()
            game.canChooseDirectories = true
            game.canChooseFiles = false
            game.allowsMultipleSelection = false
            game.message = "Select the installed Epic game’s folder on this Mac."
            guard game.runModal() == .OK, let url = game.url else { return }
            folder = url
        }
        do {
            var program = try LocalGameImport.read(file, epicGameDirectory: folder)
            if let related { program.environmentAnchor = related.environmentAnchor }
            if let existing = programs.first(where: {
                $0.executable.path == program.executable.path && (related == nil || $0.environmentKey == program.environmentKey)
            }) { program = existing }
            selectedProgram = program
        } catch { problem = error.localizedDescription }
    }

    func saveProgram(_ program: WindowsProgram) throws {
        var next = programs.filter { $0.id != program.id }
        next.insert(program, at: 0)
        try replacePrograms(next)
        selection = "Library"
        search = ""
    }

    func forgetProgram(_ program: WindowsProgram) {
        do { try replacePrograms(programs.filter { $0.id != program.id }) }
        catch { problem = error.localizedDescription }
    }

    private func replacePrograms(_ next: [WindowsProgram]) throws {
        guard !demoMode, !programLoadFailed, !busy, dataAccessIssue == nil else {
            throw BridgeError("Windows shortcuts are currently read-only.")
        }
        try WindowsProgramStore(root: dataRoot).replace(programs, with: next)
        programs = next
    }

    func launchStandalone(_ program: WindowsProgram) {
        guard canPrepareSteam else { return }
        perform("Preparing Windows program…") {
            try self.requireLaunchPermission()
            let paths = self.paths.standalone(program.environmentAnchor)
            let service = BridgeService(paths: paths, policy: self.service.policy)
            let reservation = try self.sessionManager.reserveAuxiliary(title: SessionManager.programTitle,
                providerID: self.runtimeProviderID, prefix: paths.prefix)
            do {
                let scaling = self.settings.metalFXUpscaling
                let worker = Task.detached(priority: .utility) {
                    try await service.launchProgram(program, metalFX: scaling)
                }
                let launch = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try self.sessionManager.registerAuxiliary(launch: launch, reservationID: reservation.id)
                self.sessions = self.sessionManager.sessions
                self.record("Windows program launch requested.", operation: "Run program")
            } catch {
                try? self.sessionManager.recordLaunchFailure(sessionID: reservation.id, error: error)
                throw error
            }
        }
    }

    func launchGame(_ game: GameProfile, install: Bool = false) {
        let title = install ? "Opening installation in Steam…" : "Requesting \(game.title)…"
        perform(title) {
            try self.requireLaunchPermission()
            let activeService = self.service
            let manifest = activeService.paths.providerManifest
            let providerID = manifest?.id ?? self.settings.providerID
            if let issue = BridgeService.gameLaunchIssue(game, install: install, providerID: providerID,
                                                      graphicsCapabilities: manifest?.graphicsCapabilities) {
                throw BridgeError(issue)
            }
            try activeService.verifyPrefixOwnership(providerID: providerID)
            let prefix = activeService.paths.prefix
            let reservation = try install
                ? self.sessionManager.reserveAuxiliary(title: "Manage Steam installation (app \(game.steamID))", providerID: providerID, prefix: prefix)
                : self.sessionManager.reserve(profile: game, providerID: providerID, prefix: prefix)
            do {
                try await self.reconcilePrefixForLaunch(using: activeService, reservation: reservation)
                self.operationPhase = title
                let folder = self.installations[game.id]?.directory.map { URL(fileURLWithPath: $0) }
                let scaling = self.settings.metalFXUpscaling
                let worker = Task.detached(priority: .utility) {
                    try await activeService.launchGame(game, install: install, metalFX: scaling, directory: folder)
                }
                let launch = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                if install {
                    _ = try self.sessionManager.registerAuxiliary(launch: launch, reservationID: reservation.id)
                } else {
                    _ = try self.sessionManager.register(launch, profile: game, providerID: providerID,
                        prefix: prefix, reservationID: reservation.id)
                }
                self.sessions = self.sessionManager.sessions
            } catch {
                try? self.sessionManager.recordLaunchFailure(sessionID: reservation.id, error: error)
                throw error
            }
            self.record(install ? "Steam installation requested for \(game.title)." : "Launch requested through Steam. Gameplay has not yet been confirmed.",
                        operation: install ? "Install game" : "Launch game", gameID: game.id)
        }
    }
    func stopSession(_ session: GameSession) {
        guard !safeMode && !demoMode else { return }
        perform("Stopping owned session…") {
            let manager = self.sessionManager
            let worker = Task.detached(priority: .utility) { try manager.stop(sessionID: session.id) }
            try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            self.record("Owned session stop requested.", operation: "Stop session", gameID: session.gameID)
        }
    }
    func canStopSession(_ session: GameSession) -> Bool { sessionManager.canStop(sessionID: session.id) }
    func finishTracking(_ session: GameSession) {
        do {
            try sessionManager.finishTracking(sessionID: session.id)
            sessions = sessionManager.sessions
            record("Session tracking ended by the user. No game or Steam process was stopped.", operation: "Session tracking", gameID: session.gameID)
        } catch { problem = error.localizedDescription }
    }
    func checkNetwork() {
        guard !demoMode && !busy else { return }
        networkTask?.cancel(); network = nil
        perform("Checking connection to one test endpoint…") {
            let probe = Task.detached(priority: .utility) { NetworkCheck.run() }
            self.networkTask = Task {
                let report = await withTaskCancellationHandler { await probe.value } onCancel: { probe.cancel() }
                guard !Task.isCancelled else { return }
                self.network = report; self.networkDate = Date()
            }
            await withTaskCancellationHandler { await self.networkTask?.value } onCancel: { probe.cancel() }
            try Task.checkCancellation()
            if let network = self.network { self.record(network.summary, operation: "Network advisory") }
        }
    }
    func addGame(title: String, id: String) throws {
        let normalized = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let template = GameCatalog.entry(steamID: normalized)?.profile
        let profile = try GameProfile(steamID: normalized, title: title, launchArguments: template?.launchArguments,
            engineID: template?.engineID, genre: template?.genre, compatibility: template?.compatibility ?? .untested,
            requiredGraphicsCapabilities: template?.requiredGraphicsCapabilities ?? [])
        try addGame(profile)
    }
    func addGame(_ profile: GameProfile) throws {
        games = try libraryStore.add(profile); showInLibrary(profile.id)
        record("Added \(profile.title) to your library.", gameID: profile.id); refresh()
    }
    func updateGame(_ profile: GameProfile) throws {
        games = try libraryStore.update(profile)
        record("Saved \(profile.title)’s profile.", gameID: profile.id); refresh()
    }
    func removeGame(_ game: GameProfile) {
        do {
            games = try libraryStore.remove(steamID: game.id)
            if selectedID == game.id { selectGame(games.first?.id ?? "") }
            record("Removed \(game.title) from your library. Game files are unchanged.", gameID: game.id); refresh()
        } catch { problem = error.localizedDescription }
    }
    func showInLibrary(_ id: String) {
        search = ""
        installedOnly = false
        selectGame(id)
        selection = "Library"
    }
    func selectGame(_ id: String) {
        selectedID = id; settings.selectedGameID = id.isEmpty ? nil : id
        guard !settingsLoadFailed else { return }
        do { try settingsStore.save(settings) }
        catch { problem = error.localizedDescription }
    }
    func saveSettings(_ proposed: BridgeSettings) throws {
        guard !busy else { throw BridgeError("Wait for the current operation before changing settings.") }
        var proposed = try proposed.validated(); proposed.safeMode = safeMode
        if let selectedPackage = proposed.runtimeRootPath {
            let manifestURL = URL(fileURLWithPath: selectedPackage).appendingPathComponent(EngineProviderManifest.filename)
            let values = try manifestURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) <= 32_000_000 else {
                throw BridgeError("Select an engine package with a bounded, regular provider manifest.")
            }
            let manifest = try JSONDecoder().decode(EngineProviderManifest.self, from: Data(contentsOf: manifestURL)).validated()
            proposed.providerID = manifest.id
        }
        let providerChanged = providerSettingsChanged(from: settings, to: proposed)
        if providerChanged || settings.prefixPath != proposed.prefixPath {
            guard !sessionManager.hasBlockingSession() else {
                throw BridgeError("Wait for active launchers to finish before switching the runtime or prefix.")
            }
        }
        try settingsStore.save(proposed)
        settings = proposed; art.removeAll(); refresh()
        if providerChanged { requestRuntimeInspection() }
        record("Settings saved.", operation: "Settings")
    }
    private func providerSettingsChanged(from previous: BridgeSettings, to proposed: BridgeSettings) -> Bool {
        previous.providerID != proposed.providerID || previous.runtimeRootPath != proposed.runtimeRootPath
            || previous.allowExperimentalProviders != proposed.allowExperimentalProviders
    }
    func recoverLibrary(useBackup: Bool) {
        guard !busy else { problem = "Wait for the current operation before recovering your library."; return }
        do {
            if useBackup { games = try libraryStore.recoverFromBackup() }
            else { _ = try libraryStore.recoverAsEmpty(); games = [] }
            libraryLoadFailed = false; selectedID = games.first?.id ?? ""; problem = nil
            record("Library recovered. The previous file was preserved.", operation: "Library recovery"); refresh()
        } catch { problem = error.localizedDescription }
    }
    func recoverSettings(useBackup: Bool) {
        guard !busy && !sessionManager.hasBlockingSession() else {
            problem = "Resolve the current operation and active session tracking before recovering settings."; return
        }
        do {
            let previous = settings
            if useBackup { settings = try settingsStore.recoverFromBackup() }
            else { _ = try settingsStore.reset(); settings = BridgeSettings() }
            settings.safeMode = safeMode; settingsLoadFailed = false; problem = nil
            record("Settings recovered. The previous file was preserved.", operation: "Settings recovery")
            refresh()
            if providerSettingsChanged(from: previous, to: settings) { requestRuntimeInspection() }
        } catch { problem = error.localizedDescription }
    }
    func exportDiagnostics() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "GameBridge-diagnostics.json"; panel.allowedContentTypes = [.json]
        panel.message = "Export app activity and component metadata. Steam account data and game logs are excluded."
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            let resolved = destination.standardizedFileURL.resolvingSymlinksInPath()
            let protectedRoots = [dataRoot, paths.runtime, paths.prefix] + libraryRoots
            guard !protectedRoots.contains(where: { root in
                let path = root.standardizedFileURL.resolvingSymlinksInPath().path
                return resolved.path == path || resolved.path.hasPrefix(path.hasSuffix("/") ? path : path + "/")
            }) else { throw BridgeError("Save the report outside managed app, runtime and game-library directories to preserve their records and files.") }
            try activityStore.export(to: destination, context: ["engine": engineName, "runtimeState": runtimeState,
                "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3",
                "safeMode": String(safeMode), "architecture": EngineHost.current.architecture, "osVersion": ProcessInfo.processInfo.operatingSystemVersionString])
            lastExport = destination
            record("Diagnostic report exported.", operation: "Diagnostics")
        } catch { problem = error.localizedDescription }
    }
    func openSessionLog(_ session: GameSession) {
        guard let basename = session.logBasename.flatMap(SessionManager.safeLogBasename) else { return }
        let log = paths.logs.appendingPathComponent(basename)
        guard let values = try? log.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else {
            problem = "This session log is no longer available."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([log])
    }
    func openLogs() { guard !demoMode else { return }; NSWorkspace.shared.open(paths.logs) }
    func revealGame(_ game: GameProfile) {
        guard !demoMode, let directory = installations[game.id]?.directory else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: directory)])
    }
}

private struct LibrarySnapshot {
    let runtimeDetected: Bool
    let prefixReady: Bool
    let prefixOwnershipIssue: String?
    let steamInstalled: Bool
    let discoveredProfiles: [GameProfile]
    let macPoE2: URL?
    let poe2State: GameInstallationState
    let poe2Staged: Bool
    let installations: [String: GameInstallation]
    let roots: [URL]
    let sessions: [GameSession]
    let issue: String?
}

import SwiftUI
import AppKit
import GameBridgeCore

@MainActor final class BridgeModel: ObservableObject {
    @Published var selection = "Library"
    @Published var selectedID = "730"
    @Published var search = ""
    @Published var installedOnly = false
    @Published var showAddGame = false
    @Published var games: [GameProfile] = []
    @Published var busy = false
    @Published var status = "Library ready."
    @Published var problem: String?
    @Published var runtimeVersion: String?
    @Published var prefixReady = false
    @Published var steamInstalled = false
    @Published var events: [String] = []
    @Published var lastLaunch: String?
    let paths: BridgePaths
    let service: BridgeService
    let libraryStore: GameLibraryStore
    private var processes: [ManagedLaunch] = []
    private var art: [String: NSImage] = [:]

    init() {
        let args = CommandLine.arguments
        func option(_ name: String) -> String? {
            guard let index = args.firstIndex(of: name), args.count > index + 1 else { return nil }
            return args[index + 1]
        }
        let config = Bundle.main.url(forResource: "Development", withExtension: "plist")
            .flatMap { NSDictionary(contentsOf: $0) as? [String: String] } ?? [:]
        let root = (option("--data-dir") ?? config["dataDirectory"]).map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("GameBridge")
        let wine = (option("--runtime-wine") ?? config["wineExecutable"]).map { URL(fileURLWithPath: $0) }
        let cache = (option("--metal-cache-dir") ?? config["shaderCache"]).map { URL(fileURLWithPath: $0) }
        paths = BridgePaths(root: root, wineOverride: wine, shaderCache: cache)
        service = BridgeService(paths: paths)
        libraryStore = GameLibraryStore(url: root.appendingPathComponent("library.json"))
        do {
            try paths.prepareDirectories()
            games = try libraryStore.load()
            selectedID = games.first?.id ?? ""
        } catch { problem = error.localizedDescription; status = "Your library could not be loaded." }
        refresh()
        Task { await checkRuntime() }
    }
    var selectedGame: GameProfile? { games.first { $0.id == selectedID } }
    var visibleGames: [GameProfile] {
        games.filter { (!installedOnly || isInstalled($0)) && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)) }
    }
    var installedCount: Int { games.filter(isInstalled).count }
    var engineName: String { paths.shaderCache == nil ? "Wine runtime" : "GameBridge Metal" }
    var canLaunch: Bool { runtimeVersion != nil && steamInstalled && prefixReady && !busy }
    func isInstalled(_ game: GameProfile) -> Bool {
        if game.id == "730" { return paths.gameInstalled }
        // A folder is a user-provided location, not proof that Steam finished installing.
        return false
    }
    func artwork(_ game: GameProfile, hero: Bool) -> NSImage? {
        guard game.id == "730" else { return nil }
        let name = hero ? "library_hero.jpg" : "library_600x900.jpg"
        if let image = art[name] { return image }
        // Read only this game's cached artwork; no account, friends or entitlement data.
        let url = paths.steam.deletingLastPathComponent().appendingPathComponent("appcache/librarycache/730/" + name)
        if let image = NSImage(contentsOf: url) { art[name] = image; return image }
        return nil
    }
    func refresh() {
        prefixReady = paths.prefixReady; steamInstalled = paths.steamInstalled
        if !FileManager.default.isExecutableFile(atPath: paths.wine.path) { runtimeVersion = nil }
        var active: [ManagedLaunch] = []
        for launch in processes {
            if launch.process.isRunning { active.append(launch) }
            else if let failure = launch.failure { problem = failure; record("A launch request failed. Details are in Activity.") }
        }
        processes = active
    }
    func checkRuntime() async {
        runtimeVersion = nil
        guard FileManager.default.isExecutableFile(atPath: paths.wine.path) else { return }
        do { runtimeVersion = try await service.verifyRuntime() }
        catch { problem = error.localizedDescription }
    }
    func record(_ text: String) {
        status = text
        events.insert("\(Date().formatted(date: .omitted, time: .shortened))  \(text)", at: 0)
        if events.count > 100 { events.removeLast() }
    }
    func perform(_ title: String, action: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true; problem = nil; record(title)
        Task {
            defer { busy = false; refresh() }
            do { try await action() }
            catch { problem = error.localizedDescription; record("Operation failed. Details are in Activity.") }
        }
    }
    func installRuntime() {
        perform("Preparing the runtime…") {
            guard self.paths.wineOverride == nil else { throw BridgeError("The configured development runtime is missing. Restore it before continuing.") }
            self.runtimeVersion = try await self.service.installRuntime()
            self.record("Runtime ready. Continue with Steam setup.")
        }
    }
    func installSteam() {
        perform("Preparing Steam…") {
            self.processes.append(try await self.service.installSteam())
            self.record("Continue installation and sign-in in Steam.")
        }
    }
    func openSteam() {
        perform("Opening Steam…") {
            self.processes.append(try self.service.launch(.open))
            self.record("Steam launch requested.")
        }
    }
    func launchGame(_ game: GameProfile, install: Bool = false) {
        perform(install ? "Opening installation in Steam…" : "Launching \(game.title)…") {
            self.processes.append(try self.service.launchGame(game, install: install))
            self.lastLaunch = game.id
            self.record(install ? "Steam will handle the installation of \(game.title)." : "\(game.title) launch requested through Steam.")
        }
    }
    func addGame(title: String, id: String) throws {
        let game = try GameProfile(steamID: id.trimmingCharacters(in: .whitespacesAndNewlines), title: title)
        games = try libraryStore.add(game)
        selectedID = game.id; search = ""; installedOnly = false; selection = "Library"
        record("Added \(game.title) to your library.")
    }
    func removeGame(_ game: GameProfile) {
        do {
            let remaining = games.filter { $0.id != game.id }
            try libraryStore.save(remaining); games = remaining
            if selectedID == game.id { selectedID = games.first?.id ?? "" }
            record("Removed \(game.title) from the library. Game files are unchanged.")
        } catch { problem = error.localizedDescription }
    }
    func openLogs() { NSWorkspace.shared.open(paths.logs) }
    func revealGame(_ game: GameProfile) {
        if game.id == "730", paths.gameInstalled { NSWorkspace.shared.activateFileViewerSelecting([paths.cs2]) }
    }
}

@main struct GameBridgeApp: App {
    @StateObject private var model = BridgeModel()
    var body: some Scene {
        WindowGroup("GameBridge") {
            BridgeView().environmentObject(model)
                .frame(minWidth: 1000, minHeight: 740).preferredColorScheme(.dark)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }
                .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in model.refresh() }
        }
        .defaultSize(width: 1240, height: 850)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Add Steam game…") { model.showAddGame = true }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Refresh library") { model.refresh() }.keyboardShortcut("r")
            }
        }
    }
}

extension Color {
    static let bridgeAccent = Color(red: 0.78, green: 0.94, blue: 0.49)
    static let bridgeBase = Color(red: 0.075, green: 0.084, blue: 0.085)
    static let bridgePanel = Color(red: 0.10, green: 0.11, blue: 0.11)
}

struct BridgeView: View {
    @EnvironmentObject var model: BridgeModel
    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(.white.opacity(0.06)).frame(width: 1)
            VStack(spacing: 0) {
                header.padding(.horizontal, 32).padding(.top, 30).padding(.bottom, 22)
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if model.selection == "Library" { LibraryView() }
                        else if model.selection == "Engine" { EngineView() }
                        else { ActivityView() }
                    }.padding(.horizontal, 32).padding(.bottom, 28)
                }
                footer
            }.background(Color.bridgeBase)
        }.tint(.bridgeAccent)
            .sheet(isPresented: $model.showAddGame) { AddGameSheet() }
    }
    var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up.fill").font(.system(size: 25, weight: .medium)).foregroundStyle(Color.bridgeAccent)
                Text("gamebridge").font(.system(size: 20, weight: .bold)).tracking(-0.8)
            }.padding(.top, 48).padding(.bottom, 40)
            Text("WORKSPACE").font(.system(size: 9, weight: .semibold)).tracking(2).foregroundStyle(.secondary).padding(.leading, 12).padding(.bottom, 12)
            nav("Library", icon: "square.grid.2x2.fill", count: model.games.count)
            nav("Engine", icon: "cpu")
            nav("Activity", icon: "waveform.path")
            Spacer(minLength: 20)
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 7) {
                    Circle().fill(model.runtimeVersion == nil ? Color.orange : .bridgeAccent).frame(width: 6, height: 6)
                    Text(model.runtimeVersion == nil ? "Runtime needs setup" : "Runtime detected").font(.system(size: 12, weight: .medium))
                }
                Text("\(model.engineName)\nDevelopment preview").font(.system(size: 11)).foregroundStyle(.secondary).lineSpacing(4)
                Button { model.selection = "Engine" } label: { HStack { Text("Engine details"); Spacer(); Image(systemName: "arrow.up.right") }.font(.system(size: 11)) }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.7))
            }.padding(15).background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
            HStack { Image(systemName: "apple.logo"); Text("Made for your Mac"); Spacer(); Text("0.2") }.font(.system(size: 10)).foregroundStyle(.secondary).padding(.top, 22).padding(.bottom, 20)
        }.padding(.horizontal, 18).frame(width: 206).background(Color(red: 0.055, green: 0.061, blue: 0.062))
    }
    func nav(_ name: String, icon: String, count: Int? = nil) -> some View {
        Button { model.selection = name } label: {
            HStack(spacing: 11) {
                Image(systemName: icon).frame(width: 18)
                Text(name); Spacer()
                if let count { Text("\(count)").font(.system(size: 11)).foregroundStyle(.secondary) }
            }.font(.system(size: 13, weight: .medium)).padding(.horizontal, 12).padding(.vertical, 13)
                .foregroundStyle(model.selection == name ? Color.bridgeAccent : .white.opacity(0.6))
                .background(model.selection == name ? .white.opacity(0.055) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).padding(.bottom, 4)
    }
    var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.selection == "Engine" ? "Your engine" : model.selection).font(.system(size: 28, weight: .semibold)).tracking(-0.7)
                Text(model.selection == "Library" ? "Your games. At home on Mac." : model.selection == "Engine" ? "One environment, ready for your games." : "Launch requests and local diagnostics.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if model.selection == "Library" {
                HStack(spacing: 8) { Image(systemName: "magnifyingglass").foregroundStyle(.secondary); TextField("Search games", text: $model.search).textFieldStyle(.plain).accessibilityLabel("Search games") }
                    .font(.system(size: 12)).padding(10).frame(width: 176).background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                Button { model.showAddGame = true } label: { Label("Add game", systemImage: "plus") }.buttonStyle(SecondaryButtonStyle()).padding(.leading, 8)
            }
        }
    }
    var footer: some View {
        HStack(spacing: 8) {
            if model.busy { ProgressView().controlSize(.mini) }
            else { Image(systemName: model.problem == nil ? "checkmark.circle" : "exclamationmark.circle").foregroundStyle(model.problem == nil ? Color.secondary : .orange) }
            Text(model.status).lineLimit(2)
            Spacer(minLength: 12)
            if model.problem != nil { Button("View details") { model.selection = "Activity" }.buttonStyle(.link) }
            Text("LOCAL PREVIEW").font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(1)
        }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 32).padding(.vertical, 14)
            .background(Color.bridgeBase).overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.05)).frame(height: 1) }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.black.opacity(0.9))
            .padding(.horizontal, 25).padding(.vertical, 13)
            .background(Color.bridgeAccent.opacity(!enabled ? 0.35 : configuration.isPressed ? 0.75 : 1), in: RoundedRectangle(cornerRadius: 8))
    }
}
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(enabled ? 0.85 : 0.3))
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(.white.opacity(configuration.isPressed ? 0.10 : 0.055), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.06), lineWidth: 1))
    }
}

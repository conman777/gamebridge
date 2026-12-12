import SwiftUI
import AppKit
import GameBridgeCore

struct LibraryView: View {
    @EnvironmentObject var model: BridgeModel
    private var displayedGame: GameProfile? {
        model.visibleGames.first(where: { $0.id == model.selectedID }) ?? model.visibleGames.first
    }
    @State private var pendingRemoval: GameProfile?
    @State private var hoveredID: String?
    private var isWelcome: Bool {
        model.search.isEmpty && !model.installedOnly && !model.steamInstalled && model.games.isEmpty && model.programs.isEmpty
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if model.libraryLoadFailed {
                LibraryRecoveryView()
            }
            if model.safeMode {
                Label("Safe preview — Steam and game launches are disabled.", systemImage: "lock.shield")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            if model.usesManagedEngine && !model.safeMode && (!model.runtimeDetected || model.engineInstallIssue != nil)
                && !model.runtimeInspecting && !model.busy {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(ExperimentalEngine.name(model.settings.providerID)).font(.headline)
                        Text(model.engineInstallIssue ?? ExperimentalEngine.details(model.settings.providerID))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Text("Experimental. Steam and games install separately.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Choose engine") { model.selection = "Preferences" }.buttonStyle(SecondaryButtonStyle())
                    if model.engineInstallIssue == nil {
                        Button("Install engine") { model.installRuntime() }
                            .buttonStyle(PrimaryButtonStyle()).disabled(model.libraryRefreshing)
                    }
                }.padding(18).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
            }
            if model.usesManagedEngine && !model.safeMode && !model.busy && !model.libraryRefreshing &&
                model.prefixOwnershipIssue == nil && model.settings.prefixPath == nil && model.runtimeDetected &&
                (model.macPoE2 != nil || model.poe2Staged) && model.poe2State != .installed {
                PoE2Panel()
            }
            if model.busy {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(model.operationPhase ?? "Working…").font(.system(size: 13, weight: .medium))
                        Spacer()
                        Button("Cancel") { model.cancelOperation() }.buttonStyle(SecondaryButtonStyle())
                    }
                    if let fraction = model.operationFraction { ProgressView(value: fraction).accessibilityLabel("Operation progress") }
                    else { ProgressView().controlSize(.small).accessibilityLabel("Operation in progress") }
                }.padding(18).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
            }
            if let game = displayedGame {
                hero(game)
                if let issue = model.graphicsIssue(game) {
                    Label(issue, systemImage: "display.trianglebadge.exclamationmark").font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !model.games.isEmpty {
                HStack(spacing: 8) {
                    filter(model.programs.isEmpty ? "All games" : "All Steam games", installed: false, count: model.games.count)
                    filter(model.programs.isEmpty ? "Installed" : "Installed in Steam", installed: true, count: model.installedCount)
                    if model.libraryRefreshing { ProgressView().controlSize(.small).scaleEffect(0.7).accessibilityLabel("Refreshing library") }
                    Spacer()
                }.padding(.top, 4)
            }
            if model.visibleGames.isEmpty && model.visiblePrograms.isEmpty {
                emptyState
            } else if !model.visibleGames.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 340), spacing: 16)], alignment: .leading, spacing: 18) {
                    ForEach(model.visibleGames) { game in gameCard(game) }
                }
            }
            if !model.visiblePrograms.isEmpty {
                WindowsProgramList(programs: model.visiblePrograms)
            }
        }
        .confirmationDialog("Remove \(pendingRemoval?.title ?? "game") from your library?", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), titleVisibility: .visible) {
            Button("Remove from library", role: .destructive) {
                if let game = pendingRemoval { DispatchQueue.main.async { model.removeGame(game) } }
                pendingRemoval = nil
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("Game files on disk are kept. You can add it again at any time.")
        }
    }
    @ViewBuilder private var emptyState: some View {
        if isWelcome {
            emptyContent.frame(maxWidth: .infinity).padding(.horizontal, 24)
        } else {
            emptyContent.frame(maxWidth: .infinity).padding(.vertical, 56).padding(.horizontal, 24)
                .background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 14))
        }
    }
    private var emptyContent: some View {
        VStack(spacing: isWelcome ? 16 : 14) {
            Image(systemName: isWelcome ? "square.stack.3d.up.fill" : model.search.isEmpty ? (model.steamInstalled ? "gamecontroller" : "arrow.down.app") : "magnifyingglass")
                .font(.system(size: isWelcome ? 44 : 30)).foregroundStyle(Color.bridgeAccent)
            Text(isWelcome ? "Welcome to GameBridge"
                 : model.search.isEmpty
                 ? (model.installedOnly ? "No installed games yet"
                    : !model.steamInstalled ? "Install Steam to get started"
                    : "Open Steam to download a game")
                 : "No games match “\(model.search)”")
                .font(.system(size: isWelcome ? 26 : 19, weight: .semibold)).tracking(isWelcome ? -0.6 : 0)
            Text(isWelcome ? "Install Steam or open an existing Windows game, installer or store manifest."
                 : model.search.isEmpty
                 ? (!model.steamInstalled
                    ? "Install Steam and sign in. Games you download appear here automatically."
                    : "Download a Windows game in Steam and it will show up here automatically.")
                 : "Try another title or show all your games.")
                .font(.system(size: isWelcome ? 13 : 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            if model.runtimeInspecting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Verifying engine files…").font(.system(size: 12)).foregroundStyle(.secondary)
                }.padding(.top, 4)
            } else if model.search.isEmpty && !model.installedOnly && !model.busy {
                VStack(spacing: 8) {
                    HStack(spacing: 12) {
                        Button { model.runSteamAction() } label: {
                            Label(model.steamActionTitle, systemImage: model.steamInstalled ? "arrow.up.forward.app" : "arrow.down.circle.fill")
                        }.buttonStyle(PrimaryButtonStyle()).disabled(!model.canRunSteamAction)
                        if !model.demoMode {
                            Button("Open Windows program…") { model.chooseProgram() }.buttonStyle(SecondaryButtonStyle())
                        }
                        if !model.canRunSteamAction {
                            Button("Open Settings") { model.selection = "Preferences" }.buttonStyle(SecondaryButtonStyle())
                        }
                    }
                    if isWelcome && model.usesManagedEngine && model.settings.providerID != ExperimentalEngine.id
                        && model.canPrepareSteam {
                        if let report = model.engineCheck {
                            Button("Windows support · \(report.summary)") { model.selection = "Preferences" }
                                .buttonStyle(.link).help("Show engine check results in Settings")
                        } else {
                            Button("Check Windows support without installing Steam") {
                                model.selection = "Preferences"
                                model.runEngineCheck()
                            }.buttonStyle(.link).disabled(model.libraryRefreshing)
                                .help("Run small Windows programs in a temporary environment. No game or account required.")
                        }
                    }
                    if let blocker = model.steamActionBlocker {
                        Text(blocker).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }.padding(.top, 4)
            } else if !model.busy {
                Button("Show all games") { model.search = ""; model.installedOnly = false }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }
    func filter(_ title: String, installed: Bool, count: Int) -> some View {
        let selected = model.installedOnly == installed
        return Button { model.installedOnly = installed } label: {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text("\(count)").font(.system(size: 11)).foregroundStyle(selected ? .white.opacity(0.7) : .white.opacity(0.35))
            }.foregroundStyle(selected ? .white : .white.opacity(0.5))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(selected ? Color.white.opacity(0.1) : .clear, in: Capsule())
        }.buttonStyle(FocusPlainButtonStyle())
            .accessibilityLabel(title)
            .accessibilityValue("\(count) games\(selected ? ", selected" : "")")
            .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
    func networkNote(_ report: NetworkReport) -> some View {
        let color: Color = report.level == .unknown ? .secondary : report.level == .good ? .green : report.level == .warning ? .orange : .red
        return Label(report.summary, systemImage: report.level == .unknown ? "questionmark.circle" : report.level == .good ? "wifi" : "exclamationmark.triangle.fill")
            .font(.system(size: 11)).foregroundStyle(color).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 460, alignment: .leading).accessibilityLabel("Connection check: \(report.summary)")
    }
    func hero(_ game: GameProfile) -> some View {
        let compat = model.effectiveCompatibility(game)
        let verified = compat.status == .verified
        return ZStack(alignment: .bottomLeading) {
            GameArtwork(image: model.artwork(game, hero: true), title: game.title, isCS2: game.id == "730")
            LinearGradient(stops: [.init(color: .black.opacity(0.85), location: 0), .init(color: .black.opacity(0.45), location: 0.45), .init(color: .clear, location: 1)], startPoint: .bottom, endPoint: .top)
            LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0), .init(color: .clear, location: 0.6)], startPoint: .leading, endPoint: .trailing)
            VStack(alignment: .leading, spacing: 10) {
                Text(verified ? "VERIFIED" : model.compatibilityText(game).uppercased())
                    .font(.system(size: 9, weight: .bold)).tracking(1.1).padding(.horizontal, 8).padding(.vertical, 4)
                    .foregroundStyle(verified ? Color.black.opacity(0.85) : .white.opacity(0.8))
                    .background(verified ? Color.bridgeAccent : Color.white.opacity(0.16), in: Capsule())
                Text(game.title).font(.system(size: 34, weight: .bold)).tracking(-1).lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 520, alignment: .leading)
                if let subtitle = heroSubtitle(game) {
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
                }
                HStack(spacing: 10) {
                    primaryAction(game)
                    Menu {
                        Button("Manage in Steam") { model.launchGame(game, install: true) }.disabled(!model.canLaunchGame(game, install: true))
                        Button("Game settings…") { model.editingGame = game }
                        Button("Show game files") { model.revealGame(game) }.disabled(model.installations[game.id]?.directory == nil)
                        if let session = model.session(for: game), session.isActive, model.sessionDisplay(for: game) == .none {
                            Button("End tracking") { model.finishTracking(session) }.disabled(model.busy)
                        }
                        Divider()
                        Button("Remove from library…", role: .destructive) { pendingRemoval = game }
                    } label: { Image(systemName: "ellipsis").frame(width: 20, height: 20) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .frame(width: Self.heroControlHeight, height: Self.heroControlHeight)
                        .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8)).accessibilityLabel("Game options")
                }.padding(.top, 6)
            }.padding(28)
        }.frame(maxWidth: .infinity).frame(height: 300).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.07), lineWidth: 1))
    }
    static let heroControlHeight: CGFloat = 40
    private func heroSubtitle(_ game: GameProfile) -> String? {
        if model.sessionDisplay(for: game) != .none, let session = model.session(for: game) { return model.sessionText(session) }
        guard let genre = game.genre, !genre.isEmpty else { return model.isInstalled(game) ? nil : model.installationText(game) }
        return "\(model.installationText(game)) · \(genre)"
    }
    @ViewBuilder func primaryAction(_ game: GameProfile) -> some View {
        let state = model.installations[game.id]?.state
        let display = model.sessionDisplay(for: game)
        let h = Self.heroControlHeight
        if display != .none, let session = model.session(for: game) {
            HStack(spacing: 10) {
                if display == .running {
                    Label("Running", systemImage: "circle.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.bridgeAccent)
                        .padding(.horizontal, 14).frame(height: h).background(Color.bridgeAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    HStack(spacing: 8) {
                        if display != .unconfirmed { ProgressView().controlSize(.small).scaleEffect(0.7) }
                        Text(display == .launching ? "Launching…" : display == .stopping ? "Stopping…" : "Not confirmed")
                    }.font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 14).frame(height: h).background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
                if model.canStopSession(session) {
                    Button { model.stopSession(session) } label: { Label("Stop", systemImage: "stop.fill") }
                        .buttonStyle(SecondaryButtonStyle(height: h)).disabled(model.safeMode || model.busy)
                } else {
                    Button("End tracking") { model.finishTracking(session) }.buttonStyle(SecondaryButtonStyle(height: h)).disabled(model.busy)
                        .help("Use after you’ve quit the game. This doesn’t stop Steam or the game.")
                }
            }
        } else if state == .unknown || state == .unavailable {
            Button { model.editingGame = game } label: { Label("Choose installation", systemImage: "folder") }.buttonStyle(PrimaryButtonStyle(height: h))
        } else if state == .installing || state == .updating {
            Button { model.launchGame(game, install: true) } label: { Label("Manage in Steam", systemImage: "arrow.down.circle") }
                .buttonStyle(PrimaryButtonStyle(height: h)).disabled(!model.canLaunchGame(game, install: true))
        } else if !model.isInstalled(game) {
            Button { model.launchGame(game, install: true) } label: { Label("Install in Steam", systemImage: "arrow.down") }
                .buttonStyle(PrimaryButtonStyle(height: h)).disabled(!model.canLaunchGame(game, install: true))
        } else if !model.runtimeDetected || !model.steamInstalled || model.prefixOwnershipIssue != nil || model.graphicsIssue(game) != nil {
            Button { model.selection = "Preferences" } label: { Label("Set up engine", systemImage: "arrow.right") }.buttonStyle(PrimaryButtonStyle(height: h))
        } else {
            Button { model.launchGame(game) } label: { Label(model.safeMode ? "Play disabled" : "Play", systemImage: model.safeMode ? "lock.fill" : "play.fill") }
                .buttonStyle(PrimaryButtonStyle(height: h)).disabled(!model.canLaunchGame(game))
        }
    }
    func gameCard(_ game: GameProfile) -> some View {
        let selected = displayedGame?.id == game.id
        let hovered = hoveredID == game.id
        let display = model.sessionDisplay(for: game)
        let running = display == .running
        return Button { model.selectGame(game.id) } label: {
            VStack(alignment: .leading, spacing: 9) {
                Color.clear.aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        GameArtwork(image: model.artwork(game, hero: false), title: game.title, isCS2: game.id == "730")
                            .scaleEffect(hovered ? 1.02 : 1)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.bridgeAccent : .white.opacity(hovered ? 0.2 : 0.07), lineWidth: selected ? 1.5 : 1))
                    .shadow(color: selected ? Color.bridgeAccent.opacity(0.28) : .clear, radius: 10)
                    .overlay(alignment: .topLeading) {
                        if running {
                            Text("Running").font(.system(size: 9, weight: .bold)).foregroundStyle(.black.opacity(0.85))
                                .padding(.horizontal, 7).padding(.vertical, 3).background(Color.bridgeAccent, in: Capsule()).padding(8)
                        } else if display == .launching || display == .stopping {
                            Text(display == .launching ? "Launching…" : "Stopping…").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 7).padding(.vertical, 3).background(.black.opacity(0.55), in: Capsule()).padding(8)
                        }
                    }
                    .animation(.easeOut(duration: 0.15), value: hovered)
                VStack(alignment: .leading, spacing: 3) {
                    Text(game.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text("\(model.installationText(game)) · \(model.compatibilityText(game))").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }.padding(.horizontal, 2)
            }.contentShape(Rectangle())
        }.buttonStyle(FocusPlainButtonStyle())
            .onHover { inside in
                if inside { if hoveredID != game.id { hoveredID = game.id; NSCursor.pointingHand.push() } }
                else if hoveredID == game.id { hoveredID = nil; NSCursor.pop() }
            }
            .onDisappear { if hoveredID == game.id { hoveredID = nil; NSCursor.pop() } }
            .accessibilityLabel("Select \(game.title)")
            .accessibilityValue("\(model.installationText(game)), \(model.compatibilityText(game))\(running ? ", running" : display == .launching ? ", launching" : "")\(selected ? ", selected" : "")")
            .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct GameArtwork: View {
    let image: NSImage?
    let title: String
    let isCS2: Bool
    var body: some View {
        GeometryReader { geometry in
            if let image {
                Image(nsImage: image).resizable().scaledToFill().frame(width: geometry.size.width, height: geometry.size.height).clipped()
            } else {
                ZStack(alignment: .trailing) {
                    LinearGradient(colors: isCS2 ? [Color(red: 0.41, green: 0.29, blue: 0.14), Color(red: 0.72, green: 0.42, blue: 0.10)] : [Color(red: 0.13, green: 0.24, blue: 0.24), Color(red: 0.23, green: 0.32, blue: 0.27)], startPoint: .leading, endPoint: .trailing)
                    Image(systemName: "gamecontroller.fill").font(.system(size: min(geometry.size.height * 0.8, 170))).rotationEffect(.degrees(-20)).foregroundStyle(.white.opacity(0.12)).offset(x: 25, y: 20)
                }
            }
        }.accessibilityHidden(true)
    }
}

struct AddGameSheet: View {
    @EnvironmentObject var model: BridgeModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var steamID = ""
    @State private var error: String?
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Image(systemName: "plus.square.on.square").font(.system(size: 23)).foregroundStyle(Color.bridgeAccent)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .medium)) }.buttonStyle(FocusPlainButtonStyle()).accessibilityLabel("Close add game")
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Add a Steam game").font(.system(size: 25, weight: .semibold)).tracking(-0.6)
                Text("Keep your games together and launch them with GameBridge.").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Game title").font(.system(size: 12, weight: .medium))
                TextField("e.g. My game", text: $title).textFieldStyle(.roundedBorder).controlSize(.large).focused($focused).accessibilityLabel("Game title")
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Steam app ID").font(.system(size: 12, weight: .medium))
                TextField("e.g. 730", text: $steamID).textFieldStyle(.roundedBorder).controlSize(.large).accessibilityLabel("Steam app ID")
                Text("The number after /app/ in the game’s Steam store address.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let error { Label(error, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            Text("Adding a game creates a launch profile. It doesn’t install the game or confirm compatibility.")
                .font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(3)
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Add to library") {
                    do { try model.addGame(title: title, id: steamID); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.buttonStyle(PrimaryButtonStyle()).disabled(model.libraryLoadFailed || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || steamID.isEmpty).keyboardShortcut(.defaultAction)
            }.padding(.top, 4)
        }.padding(30).frame(width: 430).background(Color.bridgeBase).onAppear { focused = true }
    }
}

struct LibraryRecoveryView: View {
    @EnvironmentObject private var model: BridgeModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Your saved library needs attention", systemImage: "exclamationmark.triangle").font(.system(size: 14, weight: .semibold)).foregroundStyle(.orange)
            Text("The original file has been preserved. Restore a valid backup, or start a new library while retaining the damaged file for recovery.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            HStack {
                Button("Restore backup") { model.recoverLibrary(useBackup: true) }.disabled(model.busy || !model.libraryStore.backupAvailable)
                Button("Preserve file and create new library") { model.recoverLibrary(useBackup: false) }.disabled(model.busy)
            }.buttonStyle(SecondaryButtonStyle())
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading).background(Color.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct PoE2Panel: View {
    @EnvironmentObject var model: BridgeModel
    @State private var confirm = false
    private var game: GameProfile {
        model.games.first { $0.id == PoE2Setup.profile.id } ?? PoE2Setup.profile
    }
    private var advice: String {
        if !model.steamInstalled { return "Your Mac game can stay in Mac Steam. To try the Windows build, install Windows Steam first. Sign in, then choose Steam → Exit before starting the game download." }
        switch model.poe2State {
        case .installed: return "Quit Windows Steam before choosing Play so the game inherits the selected engine settings."
        case .installing, .updating: return "Let Windows Steam finish the download or update. Refresh the library when it’s done."
        case .unavailable, .unknown: return "Check the installation in Windows Steam. Use Properties → Installed Files → Verify integrity of game files, then refresh here."
        case .notInstalled:
            if model.poe2Staged { return "Shared files found. Install into the default C: library. Steam will check the files and download the Windows parts and any updates." }
            return "Quit the game and both Steam clients first. Reuse shared files on the same APFS volume, then let Windows Steam finish installation."
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Path of Exile 2", systemImage: "gamecontroller.fill").font(.headline)
            Text(advice).font(.callout).fixedSize(horizontal: false, vertical: true)
            if model.steamInstalled && model.poe2State == .notInstalled {
                HStack(spacing: 12) {
                    if !model.poe2Staged && model.macPoE2 != nil {
                        Button("Reuse Mac files…") { confirm = true }
                            .buttonStyle(PrimaryButtonStyle()).disabled(!model.canLaunch || model.libraryRefreshing)
                    }
                    Button(model.poe2Staged ? "Finish install in Steam" : "Install normally in Steam") {
                        model.launchGame(game, install: true)
                    }.buttonStyle(SecondaryButtonStyle()).disabled(!model.canLaunchGame(game, install: true))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(18)
        .background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
        .alert("Prepare shared game files?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Reuse files") { model.reusePoE2Files() }
        } message: {
            Text("Close the game and both Steam clients. GameBridge will clone shared assets into a new Windows folder. Your Mac game stays separate. Steam may still need a large download and extra disk space.")
        }
    }
}

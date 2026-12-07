import SwiftUI
import AppKit
import GameBridgeCore

struct LibraryView: View {
    @EnvironmentObject var model: BridgeModel
    private var displayedGame: GameProfile? {
        model.visibleGames.first(where: { $0.id == model.selectedID }) ?? model.visibleGames.first
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if model.libraryLoadFailed {
                LibraryRecoveryView()
            }
            if let problem = model.problem {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(problem).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        Button("Dismiss") { model.problem = nil }.buttonStyle(.link).font(.system(size: 11))
                    }
                    Spacer()
                }.padding(16).background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            if model.safeMode {
                Label("Steam and game launches are disabled. You can organize your library and prepare the app safely.", systemImage: "lock.shield")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let game = displayedGame {
                hero(game)
                Text(model.installationReason(game)).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let session = model.session(for: game), session.isActive {
                    HStack {
                        Label(model.sessionText(session), systemImage: "clock").font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Session details") { model.selection = "Activity" }.buttonStyle(.link)
                    }
                }
                if let issue = model.graphicsIssue(game) {
                    Label(issue, systemImage: "display.trianglebadge.exclamationmark").font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                let compat = model.effectiveCompatibility(game)
                if compat.status != .verified {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: "flask").foregroundStyle(compat.status == .untested ? Color.secondary : Color.orange).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(model.compatibilityText(game)) compatibility").font(.system(size: 12, weight: .semibold))
                            Text(compat.evidence)
                                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 5)
                    }.padding(.horizontal, 2)
                }
            }
            if model.libraryRefreshing { Label("Refreshing local installation metadata…", systemImage: "arrow.triangle.2.circlepath").font(.system(size: 11)).foregroundStyle(.secondary) }
            HStack(spacing: 18) {
                filter("All games", installed: false, count: model.games.count)
                filter("Installed", installed: true, count: model.installedCount)
                Spacer()
            }.padding(.top, 5)
            if model.busy {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(model.operationPhase ?? "Working…").font(.system(size: 13, weight: .medium))
                        Spacer()
                        Button("Cancel") { model.cancelOperation() }.buttonStyle(SecondaryButtonStyle())
                    }
                    if let fraction = model.operationFraction { ProgressView(value: fraction) }
                    else { ProgressView().controlSize(.small) }
                }.padding(20).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
            }
            if model.visibleGames.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: model.search.isEmpty ? (model.steamInstalled ? "gamecontroller" : "arrow.down.app") : "magnifyingglass")
                        .font(.system(size: 30)).foregroundStyle(Color.bridgeAccent)
                    Text(model.search.isEmpty
                         ? (model.installedOnly ? "No confirmed installations"
                            : !model.steamInstalled ? "Install Steam to get started"
                            : "Open Steam to download a game")
                         : "No games match “\(model.search)”")
                        .font(.system(size: 19, weight: .semibold))
                    Text(model.search.isEmpty
                         ? (!model.steamInstalled
                            ? "GameBridge runs the 64-bit Windows Steam client natively on your Mac. Install Steam, sign in, and any games you download will appear here automatically."
                            : "Sign in and download any DirectX 11 Windows game inside Steam — it will show up right here automatically.")
                         : "Try another title or show all your games.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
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
                                if !model.canRunSteamAction {
                                    Button("Check engine setup") { model.selection = "Engine" }.buttonStyle(SecondaryButtonStyle())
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
                }.frame(maxWidth: .infinity).padding(.vertical, 48).padding(.horizontal, 24)
                    .background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 14))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 330), spacing: 16)], alignment: .leading, spacing: 16) {
                    ForEach(model.visibleGames) { game in gameCard(game) }
                    Button { model.showAddGame = true } label: {
                        VStack(spacing: 10) {
                            Image(systemName: "plus").font(.system(size: 22, weight: .light)).foregroundStyle(.white.opacity(0.65))
                            Text("Add a Steam game").font(.system(size: 12, weight: .medium))
                            Text("Build your library").font(.system(size: 11)).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).frame(height: 161)
                            .background(.white.opacity(0.015), in: RoundedRectangle(cornerRadius: 11))
                            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                    }.buttonStyle(FocusPlainButtonStyle())
                }
            }
        }
    }
    func filter(_ title: String, installed: Bool, count: Int) -> some View {
        Button { model.installedOnly = installed } label: {
            HStack(spacing: 7) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text("\(count)").font(.system(size: 10)).padding(.horizontal, 6).padding(.vertical, 3).background(.white.opacity(0.06), in: Capsule())
            }.foregroundStyle(model.installedOnly == installed ? .white : .white.opacity(0.4))
                .padding(.bottom, 8).overlay(alignment: .bottom) { Rectangle().fill(model.installedOnly == installed ? Color.bridgeAccent : .clear).frame(height: 2) }
        }.buttonStyle(FocusPlainButtonStyle())
            .accessibilityLabel(title)
            .accessibilityValue("\(count) games\(model.installedOnly == installed ? ", selected" : "")")
            .accessibilityAddTraits(model.installedOnly == installed ? [.isSelected] : [])
    }
    func networkNote(_ report: NetworkReport) -> some View {
        let color: Color = report.level == .unknown ? .secondary : report.level == .good ? .green : report.level == .warning ? .orange : .red
        return Label(report.summary, systemImage: report.level == .unknown ? "questionmark.circle" : report.level == .good ? "wifi" : "exclamationmark.triangle.fill")
            .font(.system(size: 11)).foregroundStyle(color).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 460, alignment: .leading).accessibilityLabel("Connection check: \(report.summary)")
    }
    func hero(_ game: GameProfile) -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                GameArtwork(image: model.artwork(game, hero: true), title: game.title, isCS2: game.id == "730")
                LinearGradient(stops: [.init(color: .black.opacity(0.87), location: 0), .init(color: .black.opacity(0.62), location: 0.44), .init(color: .black.opacity(0.02), location: 1)], startPoint: .leading, endPoint: .trailing)
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 9) {
                        let status = model.effectiveCompatibility(game).status
                        Text("STEAM").font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1.6).foregroundStyle(.white.opacity(0.75))
                        Text(model.compatibilityText(game).uppercased()).font(.system(size: 9, weight: .bold)).tracking(1).padding(.horizontal, 8).padding(.vertical, 4)
                            .foregroundStyle(status == .verified ? Color.bridgeAccent : status == .untested ? .white.opacity(0.75) : .orange)
                            .background(.black.opacity(0.35), in: Capsule())
                    }
                    Text(game.title).font(.system(size: 36, weight: .bold)).tracking(-1.1).lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 420, alignment: .leading)
                    Text(model.effectiveCompatibility(game).status == .verified ? model.effectiveCompatibility(game).evidence : (game.genre ?? "Windows game via Steam"))
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.72)).lineLimit(2).frame(maxWidth: 460, alignment: .leading)
                    HStack(spacing: 12) {
                        primaryAction(game)
                        Menu {
                            Button("Install or manage in Steam") { model.launchGame(game, install: true) }.disabled(!model.canLaunchGame(game, install: true))
                            Button("Edit profile…") { model.editingGame = game }
                            Button("Show game files") { model.revealGame(game) }.disabled(model.installations[game.id]?.directory == nil)
                            Divider()
                            Button("Remove from library") { DispatchQueue.main.async { model.removeGame(game) } }
                        } label: { Image(systemName: "ellipsis").frame(width: 21, height: 21) }
                            .menuStyle(.borderlessButton).fixedSize().padding(10).background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8)).accessibilityLabel("Game options")
                    }.padding(.top, 8)
                }.padding(28)
            }.frame(height: 290).clipped()
            HStack(spacing: 26) {
                Label(model.installationText(game), systemImage: model.isInstalled(game) ? "checkmark.circle.fill" : "externaldrive")
                Label(model.engineName, systemImage: "cpu")
                Spacer()
            }.font(.system(size: 10)).foregroundStyle(.white.opacity(0.55)).padding(.horizontal, 25).padding(.vertical, 14).background(Color.bridgePanel)
        }.clipShape(RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(0.07), lineWidth: 1))
    }
    @ViewBuilder func primaryAction(_ game: GameProfile) -> some View {
        if model.installations[game.id]?.state == .unknown || model.installations[game.id]?.state == .unavailable {
            Button { model.editingGame = game } label: { Label("Choose installation", systemImage: "folder") }.buttonStyle(PrimaryButtonStyle())
        } else if model.installations[game.id]?.state == .installing || model.installations[game.id]?.state == .updating {
            Button { model.launchGame(game, install: true) } label: { Label("Manage in Steam", systemImage: "arrow.down.circle") }
                .buttonStyle(PrimaryButtonStyle()).disabled(!model.canLaunchGame(game, install: true))
        } else if !model.isInstalled(game) {
            Button { model.launchGame(game, install: true) } label: { Label("Install in Steam", systemImage: "arrow.down") }
                .buttonStyle(PrimaryButtonStyle()).disabled(!model.canLaunchGame(game, install: true))
        } else if !model.runtimeDetected || !model.steamInstalled || model.prefixOwnershipIssue != nil || model.graphicsIssue(game) != nil {
            Button { model.selection = "Engine" } label: { Label("Set up engine", systemImage: "arrow.right") }.buttonStyle(PrimaryButtonStyle())
        } else {
            Button { model.launchGame(game) } label: { Label(model.safeMode ? "Play disabled" : "Play", systemImage: model.safeMode ? "lock.fill" : "play.fill") }
                .buttonStyle(PrimaryButtonStyle()).disabled(!model.canLaunchGame(game))
        }
    }
    func gameCard(_ game: GameProfile) -> some View {
        Button { model.selectGame(game.id) } label: {
            VStack(alignment: .leading, spacing: 0) {
                GameArtwork(image: model.artwork(game, hero: true), title: game.title, isCS2: game.id == "730")
                    .frame(height: 102).clipped().overlay(alignment: .topTrailing) {
                        if displayedGame?.id == game.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.bridgeAccent).background(.black, in: Circle()).padding(10) }
                    }
                VStack(alignment: .leading, spacing: 6) {
                    Text(game.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 5) {
                        Circle().fill(model.isInstalled(game) ? Color.bridgeAccent : .white.opacity(0.35)).frame(width: 4, height: 4)
                        Text("\(model.installationText(game)) · \(model.compatibilityText(game))").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.bridgePanel)
            }.clipShape(RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(displayedGame?.id == game.id ? Color.bridgeAccent.opacity(0.7) : .white.opacity(0.06), lineWidth: 1))
        }.buttonStyle(FocusPlainButtonStyle()).accessibilityLabel("Select \(game.title)")
            .accessibilityValue("\(model.installationText(game)), \(model.compatibilityText(game))\(displayedGame?.id == game.id ? ", selected" : "")")
            .accessibilityAddTraits(displayedGame?.id == game.id ? [.isSelected] : [])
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

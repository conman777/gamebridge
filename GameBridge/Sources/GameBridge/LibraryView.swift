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
            if let game = displayedGame {
                hero(game)
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: game.id == "730" ? "waveform.path" : "flask").foregroundStyle(game.id == "730" ? Color.bridgeAccent : .orange).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(game.id == "730" ? "Compatibility in development" : "Ready to test with GameBridge").font(.system(size: 12, weight: .semibold))
                        Text(game.id == "730" ? "Online play has been reached on this development setup. Frame pacing and network jitter are still being investigated." : "This game’s compatibility has not been tested. Steam manages its installation and updates.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 5)
                }.padding(.horizontal, 2)
            }
            HStack(spacing: 18) {
                filter("All games", installed: false, count: model.games.count)
                filter("Installed", installed: true, count: model.installedCount)
                Spacer()
                Text("SELECT A GAME").font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(1.4).foregroundStyle(.secondary)
            }.padding(.top, 5)
            if model.visibleGames.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: model.search.isEmpty ? "square.stack" : "magnifyingglass").font(.system(size: 25)).foregroundStyle(.secondary)
                    Text(model.search.isEmpty ? (model.installedOnly ? "No confirmed installations" : "Make room for your next game") : "No games match “\(model.search)”").font(.system(size: 17, weight: .medium))
                    Text(model.search.isEmpty ? "Add a Steam game to keep its launch profile here." : "Try another title or show all your games.").font(.system(size: 12)).foregroundStyle(.secondary)
                    Button(model.search.isEmpty && !model.installedOnly ? "Add game" : "Show all games") {
                        if model.search.isEmpty && !model.installedOnly { model.showAddGame = true }
                        else { model.search = ""; model.installedOnly = false }
                    }.buttonStyle(SecondaryButtonStyle())
                }.frame(maxWidth: .infinity).padding(.vertical, 40)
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
                    }.buttonStyle(.plain)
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
        }.buttonStyle(.plain)
    }
    func hero(_ game: GameProfile) -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                GameArtwork(image: model.artwork(game, hero: true), title: game.title, isCS2: game.id == "730")
                LinearGradient(stops: [.init(color: .black.opacity(0.87), location: 0), .init(color: .black.opacity(0.62), location: 0.44), .init(color: .black.opacity(0.02), location: 1)], startPoint: .leading, endPoint: .trailing)
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 9) {
                        Text("STEAM").font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1.6).foregroundStyle(.white.opacity(0.75))
                        Text(game.id == "730" ? "IN TESTING" : "UNTESTED").font(.system(size: 8, weight: .bold)).tracking(1).padding(.horizontal, 7).padding(.vertical, 5)
                            .foregroundStyle(game.id == "730" ? Color.bridgeAccent : .orange).background(.black.opacity(0.25), in: Capsule())
                    }
                    Text(game.title).font(.system(size: 36, weight: .bold)).tracking(-1.1).lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 420, alignment: .leading)
                    Text(game.id == "730" ? "Every round starts here." : "Your next session starts here.")
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.65))
                    HStack(spacing: 12) {
                        if !model.canLaunch {
                            Button { model.selection = "Engine" } label: { Label(model.busy ? "Please wait" : model.runtimeVersion == nil || !model.steamInstalled ? "Set up to play" : "Check setup", systemImage: "arrow.right") }.buttonStyle(PrimaryButtonStyle()).disabled(model.busy)
                        } else {
                            Button { model.launchGame(game, install: game.id == "730" && !model.isInstalled(game)) } label: {
                                Label(game.id == "730" && !model.isInstalled(game) ? "Install in Steam" : "Play", systemImage: game.id == "730" && !model.isInstalled(game) ? "arrow.down" : "play.fill")
                            }.buttonStyle(PrimaryButtonStyle())
                        }
                        Menu {
                            Button("Install or manage in Steam") { model.launchGame(game, install: true) }.disabled(!model.canLaunch)
                            if game.id == "730" { Button("Show game files") { model.revealGame(game) }.disabled(!model.isInstalled(game)) }
                            Divider()
                            Button("Remove from library") { model.removeGame(game) }
                        } label: { Image(systemName: "ellipsis").frame(width: 21, height: 21) }
                            .menuStyle(.borderlessButton).fixedSize().padding(10).background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8)).accessibilityLabel("Game options")
                    }.padding(.top, 8)
                }.padding(28)
            }.frame(height: 290).clipped()
            HStack(spacing: 26) {
                Label(model.isInstalled(game) ? "Installed" : "Managed by Steam", systemImage: model.isInstalled(game) ? "checkmark.circle.fill" : "externaldrive")
                Label(model.engineName, systemImage: "cpu")
                Spacer()
                Label("In-game graphics settings", systemImage: "slider.horizontal.3")
            }.font(.system(size: 10)).foregroundStyle(.white.opacity(0.55)).padding(.horizontal, 25).padding(.vertical, 14).background(Color.bridgePanel)
        }.clipShape(RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(0.07), lineWidth: 1))
    }
    func gameCard(_ game: GameProfile) -> some View {
        Button { model.selectedID = game.id } label: {
            VStack(alignment: .leading, spacing: 0) {
                GameArtwork(image: model.artwork(game, hero: true), title: game.title, isCS2: game.id == "730")
                    .frame(height: 102).clipped().overlay(alignment: .topTrailing) {
                        if displayedGame?.id == game.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.bridgeAccent).background(.black, in: Circle()).padding(10) }
                    }
                VStack(alignment: .leading, spacing: 6) {
                    Text(game.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 5) {
                        Circle().fill(model.isInstalled(game) ? Color.bridgeAccent : .white.opacity(0.35)).frame(width: 4, height: 4)
                        Text(model.isInstalled(game) ? "Installed · Steam" : "Steam · Untested").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.bridgePanel)
            }.clipShape(RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(displayedGame?.id == game.id ? Color.bridgeAccent.opacity(0.7) : .white.opacity(0.06), lineWidth: 1))
        }.buttonStyle(.plain).accessibilityLabel("Select \(game.title)")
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
                Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .medium)) }.buttonStyle(.plain).accessibilityLabel("Close add game")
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
                }.buttonStyle(PrimaryButtonStyle()).disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || steamID.isEmpty).keyboardShortcut(.defaultAction)
            }.padding(.top, 4)
        }.padding(30).frame(width: 430).background(Color.bridgeBase).onAppear { focused = true }
    }
}

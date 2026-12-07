import SwiftUI
import AppKit
import GameBridgeCore

@main struct GameBridgeApp: App {
    @StateObject private var model = BridgeModel()
    var body: some Scene {
        Window("GameBridge", id: "main") {
            if let issue = model.dataAccessIssue {
                VStack(alignment: .leading, spacing: 16) {
                    Text("GameBridge data is unavailable").font(.headline)
                    Text(issue)
                    Button("Quit GameBridge") { NSApp.terminate(nil) }.keyboardShortcut(.defaultAction)
                }.padding(30)
            } else {
                BridgeView().environmentObject(model)
                    .frame(minWidth: 860, minHeight: 600).preferredColorScheme(.dark)
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }
                    .onDisappear { model.cancelOperation() }
                    .onReceive(NotificationCenter.default.publisher(for: ProcessRunner.didExitNotification).receive(on: RunLoop.main)) { _ in model.refreshSessions() }
            }
        }
        .defaultSize(width: 1060, height: 720)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .newItem) {
                if model.dataAccessIssue == nil {
                    Button("Add Steam game…") { model.showAddGame = true }.keyboardShortcut("n", modifiers: [.command, .shift])
                    Button("Refresh library") { model.refresh() }.keyboardShortcut("r")
                    Divider()
                    Button("Show library") { model.selection = "Library" }.keyboardShortcut("1")
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.selection = model.selection == "Preferences" ? "Library" : "Preferences" }
                    .keyboardShortcut(",").disabled(model.dataAccessIssue != nil)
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
    private var showingSettings: Bool { model.selection == "Preferences" }
    var body: some View {
        VStack(spacing: 0) {
            topBar.padding(.horizontal, 28).padding(.top, 34).padding(.bottom, 18)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
            if let problem = model.problem {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).padding(.top, 1)
                    Text(problem).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button("Export report…") { model.exportDiagnostics() }.buttonStyle(.link).font(.system(size: 11)).disabled(model.demoMode)
                    Button { model.problem = nil } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                        .buttonStyle(FocusPlainButtonStyle()).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
                }.padding(14).background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
                    if showingSettings { PreferencesView() } else { LibraryView() }
                }.padding(.horizontal, 28).padding(.bottom, 28).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.background(Color.bridgeBase).tint(.bridgeAccent)
            .sheet(isPresented: $model.showAddGame) { AddGameSheet() }
            .sheet(item: $model.editingGame) { ProfileEditor(game: $0) }
    }
    private var statusColor: Color {
        model.problem != nil || !model.runtimeDetected ? .orange : Color.bridgeAccent
    }
    private var showStatusPill: Bool { model.busy || model.problem != nil || !model.runtimeDetected }
    var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: "square.stack.3d.up.fill").font(.system(size: 19, weight: .medium)).foregroundStyle(Color.bridgeAccent)
                Text("gamebridge").font(.system(size: 17, weight: .bold)).tracking(-0.6)
            }.accessibilityElement(children: .combine).accessibilityLabel("GameBridge")
            Button { model.selection = "Preferences" } label: {
                HStack(spacing: 6) {
                    if model.busy { ProgressView().controlSize(.mini) }
                    else { Circle().fill(statusColor).frame(width: 7, height: 7) }
                    if showStatusPill {
                        Text(model.busy ? (model.operationPhase ?? "Working…") : model.problem != nil ? "Needs attention" : model.readinessSummary)
                            .font(.system(size: 11, weight: .medium)).lineLimit(1)
                    }
                }.foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, showStatusPill ? 9 : 4).padding(.vertical, 5)
                    .background(showStatusPill ? Color.white.opacity(0.06) : .clear, in: Capsule())
            }.buttonStyle(FocusPlainButtonStyle()).help(model.readinessSummary)
                .accessibilityLabel("Engine status: \(model.readinessSummary)")
            Spacer(minLength: 12)
            if !showingSettings {
                if !model.games.isEmpty {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search", text: $model.search).textFieldStyle(.plain).accessibilityLabel("Search games")
                    }.font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 8).frame(width: 190)
                        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                }
                if !(model.games.isEmpty && !model.steamInstalled) {
                    Button { model.runSteamAction() } label: {
                        Label(model.steamActionTitle, systemImage: model.steamInstalled ? "arrow.up.forward.app" : "arrow.down.circle")
                    }.buttonStyle(SecondaryButtonStyle()).disabled(!model.canRunSteamAction).help(model.steamActionBlocker ?? "")
                }
                iconButton("plus", label: "Add Steam game") { model.showAddGame = true }
            }
            iconButton(showingSettings ? "gearshape.fill" : "gearshape", label: "Settings") {
                model.selection = showingSettings ? "Library" : "Preferences"
            }
        }
    }
    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 32, height: 32)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(FocusPlainButtonStyle()).foregroundStyle(.white.opacity(0.85)).help(label).accessibilityLabel(label)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.colorSchemeContrast) private var contrast
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.black.opacity(0.9))
            .padding(.horizontal, 25).padding(.vertical, 13)
            .background(Color.bridgeAccent.opacity(!enabled ? 0.35 : configuration.isPressed ? 0.75 : 1), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused ? .white : .clear, lineWidth: 2))
    }
}
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.colorSchemeContrast) private var contrast
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(enabled ? 0.85 : 0.3))
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(.white.opacity(configuration.isPressed ? 0.10 : 0.055), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused ? Color.bridgeAccent : .white.opacity(contrast == .increased ? 0.4 : 0.06), lineWidth: focused ? 2 : 1))
    }
}

struct FocusPlainButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused ? Color.bridgeAccent : .clear, lineWidth: 2))
    }
}

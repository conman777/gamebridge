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
                    Button("Show catalog") { model.selection = "Catalog" }.keyboardShortcut("2")
                    Button("Show engine") { model.selection = "Engine" }.keyboardShortcut("3")
                    Button("Show activity") { model.selection = "Activity" }.keyboardShortcut("4")
                    Button("Preferences…") { model.selection = "Preferences" }.keyboardShortcut(",")
                }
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
                        else if model.selection == "Catalog" { CatalogView() }
                        else if model.selection == "Engine" { EngineView() }
                        else if model.selection == "Preferences" { PreferencesView() }
                        else { ActivityView() }
                    }.padding(.horizontal, 32).padding(.bottom, 28)
                }
                footer
            }.background(Color.bridgeBase)
        }.tint(.bridgeAccent)
            .sheet(isPresented: $model.showAddGame) { AddGameSheet() }
            .sheet(item: $model.editingGame) { ProfileEditor(game: $0) }
    }
    var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up.fill").font(.system(size: 25, weight: .medium)).foregroundStyle(Color.bridgeAccent)
                Text("gamebridge").font(.system(size: 20, weight: .bold)).tracking(-0.8)
            }.padding(.top, 48).padding(.bottom, 40)
            Text("WORKSPACE").font(.system(size: 9, weight: .semibold)).tracking(2).foregroundStyle(.secondary).padding(.leading, 12).padding(.bottom, 12)
            nav("Library", icon: "square.grid.2x2.fill", count: model.games.count)
            nav("Catalog", icon: "sparkles")
            nav("Engine", icon: "cpu")
            nav("Activity", icon: "waveform.path")
            nav("Preferences", icon: "slider.horizontal.3")
            Spacer(minLength: 20)
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 7) {
                    Circle().fill(model.runtimeDetected ? Color.bridgeAccent : .orange).frame(width: 6, height: 6)
                    Text(model.runtimeDetected ? "Runtime detected" : "Runtime needs setup").font(.system(size: 12, weight: .medium))
                }
                Text("\(model.engineName)\n\(model.readinessSummary)").font(.system(size: 11)).foregroundStyle(.secondary).lineSpacing(4)
                Button { model.selection = "Engine" } label: { HStack { Text("Engine details"); Spacer(); Image(systemName: "arrow.up.right") }.font(.system(size: 11)) }.buttonStyle(FocusPlainButtonStyle()).foregroundStyle(.white.opacity(0.7))
            }.padding(15).background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
            HStack { Image(systemName: "apple.logo"); Text("Made for your Mac"); Spacer(); Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3") }.font(.system(size: 10)).foregroundStyle(.secondary).padding(.top, 22).padding(.bottom, 20)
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
        }.buttonStyle(FocusPlainButtonStyle()).padding(.bottom, 4)
            .accessibilityLabel(name)
            .accessibilityValue(model.selection == name ? "Selected" : "")
            .accessibilityAddTraits(model.selection == name ? [.isSelected] : [])
    }
    var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.selection == "Engine" ? "Your engine" : model.selection).font(.system(size: 28, weight: .semibold)).tracking(-0.7)
                Text(model.selection == "Library" ? "Your games. At home on Mac." : model.selection == "Engine" ? "Your environment, requirements and setup." : model.selection == "Catalog" ? "Popular Windows games. Compatibility varies by title." : model.selection == "Preferences" ? "Your library, runtime and privacy choices." : "Requests, outcomes and local diagnostics.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if model.selection == "Library" {
                if !model.games.isEmpty || model.steamInstalled {
                    Button { model.runSteamAction() } label: {
                        Label(model.steamActionTitle, systemImage: model.steamInstalled ? "arrow.up.forward.app" : "arrow.down.circle.fill")
                    }.buttonStyle(PrimaryButtonStyle()).disabled(!model.canRunSteamAction)
                        .help(model.steamActionBlocker ?? "")
                }
                if !model.games.isEmpty {
                    HStack(spacing: 8) { Image(systemName: "magnifyingglass").foregroundStyle(.secondary); TextField("Search games", text: $model.search).textFieldStyle(.plain).accessibilityLabel("Search games") }
                        .font(.system(size: 12)).padding(10).frame(width: 176).background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8)).padding(.leading, 8)
                }
            }
        }
    }
    var footer: some View {
        HStack(spacing: 8) {
            if model.busy { ProgressView().controlSize(.mini) }
            else { Image(systemName: model.problem == nil ? "checkmark.circle" : "exclamationmark.circle").foregroundStyle(model.problem == nil ? Color.secondary : .orange) }
            Text(model.status).lineLimit(2).accessibilityLabel("Status: \(model.status)")
            Spacer(minLength: 12)
            if model.busy { Button("Cancel") { model.cancelOperation() }.buttonStyle(.link) }
            if model.problem != nil { Button("View details") { model.selection = "Activity" }.buttonStyle(.link) }
            Text(model.safeMode ? "SAFE PREVIEW" : "BETA").font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(1)
        }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 32).padding(.vertical, 14)
            .background(Color.bridgeBase).overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.05)).frame(height: 1) }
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

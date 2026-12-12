import SwiftUI
import AppKit
import GameBridgeCore

@main struct GameBridgeApp: App {
    @StateObject private var model = BridgeModel()
    var body: some Scene {
        Window(BridgeModel.appName, id: "main") {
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
                    Button("Open Windows program…") { model.chooseProgram() }
                        .keyboardShortcut("o").disabled(model.demoMode || model.busy)
                    Button("Add Steam game…") { model.showAddGame = true }.keyboardShortcut("n", modifiers: [.command, .shift])
                    Button("Refresh library") { model.refresh() }.keyboardShortcut("r")
                    Divider()
                    Button("Show library") { model.selection = "Library" }.keyboardShortcut("1")
                    Button("Search library") { model.selection = "Library"; model.searchFocusRequest += 1 }
                        .keyboardShortcut("f").disabled(model.games.isEmpty && model.programs.isEmpty)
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
    @FocusState private var searchFocused: Bool
    private var showingSettings: Bool { model.selection == "Preferences" }
    /// First launch before Steam exists: the welcome state is centred in the window.
    private var isFirstRun: Bool {
        !showingSettings && model.games.isEmpty && model.programs.isEmpty && !model.steamInstalled && !model.libraryLoadFailed
    }
    var body: some View {
        VStack(spacing: 0) {
            topBar.frame(height: 32).padding(.leading, 78).padding(.trailing, 20).padding(.vertical, 10)
                .background(WindowDragArea())
            GeometryReader { geometry in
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
                                .frame(maxWidth: showingSettings ? 760 : .infinity)
                        }
                        if showingSettings { PreferencesView() } else { LibraryView() }
                    }.padding(.horizontal, 28).padding(.top, 8).padding(.bottom, 28)
                        .frame(maxWidth: .infinity, minHeight: max(geometry.size.height, 0),
                               alignment: isFirstRun ? .center : showingSettings ? .top : .topLeading)
                }
            }
        }.background(Color.bridgeBase).tint(.bridgeAccent)
            .sheet(isPresented: $model.showAddGame) { AddGameSheet() }
            .sheet(item: $model.selectedProgram) { ProgramSheet(program: $0) }
            .sheet(item: $model.editingGame) { ProfileEditor(game: $0, displayed: model.effectiveCompatibility($0)) }
            .onAppear {
                // Keep macOS from auto-focusing the search field at launch; ⌘F focuses it explicitly.
                searchFocused = false
                DispatchQueue.main.async { NSApp.windows.forEach { $0.makeFirstResponder(nil) } }
            }
            .onChange(of: model.searchFocusRequest) { _, _ in
                DispatchQueue.main.async { searchFocused = true }
            }
    }
    private var statusColor: Color {
        model.problem != nil || !model.runtimeDetected ? .orange : Color.bridgeAccent
    }
    /// Quiet when everything is ready; a compact pill only for work in progress or something to act on.
    /// On the welcome screen "Next: install Steam" would repeat the main call to action, so it stays hidden there.
    private var showStatusPill: Bool {
        if model.busy || model.problem != nil { return true }
        if isFirstRun && model.runtimeDetected && !model.runtimeInspecting && !model.safeMode { return false }
        return model.readinessSummary != "Ready to play"
    }
    var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: "square.stack.3d.up.fill").font(.system(size: 18, weight: .medium)).foregroundStyle(Color.bridgeAccent)
                Text("gamebridge").font(.system(size: 16, weight: .bold)).tracking(-0.6)
                if model.isExperimental {
                    Text("Experimental").font(.caption.bold()).foregroundStyle(.orange)
                }
            }.accessibilityElement(children: .combine).accessibilityLabel(BridgeModel.appName)
            if showStatusPill {
                Button { model.selection = "Preferences" } label: {
                    HStack(spacing: 6) {
                        if model.busy { ProgressView().controlSize(.mini) }
                        else { Circle().fill(statusColor).frame(width: 7, height: 7) }
                        Text(model.busy ? (model.operationPhase ?? "Working…") : model.problem != nil ? "Needs attention" : model.readinessSummary)
                            .font(.system(size: 11, weight: .medium)).lineLimit(1)
                    }.foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(Color.white.opacity(0.06), in: Capsule())
                }.buttonStyle(FocusPlainButtonStyle()).help(model.readinessSummary)
                    .accessibilityLabel("Engine status: \(model.readinessSummary)")
            }
            Spacer(minLength: 12)
            if !showingSettings {
                if !model.games.isEmpty || !model.programs.isEmpty {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search", text: $model.search).textFieldStyle(.plain).focused($searchFocused).accessibilityLabel("Search games")
                    }.font(.system(size: 12)).padding(.horizontal, 10).frame(width: 190, height: 32)
                        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                }
                if !model.games.isEmpty || !model.programs.isEmpty || model.steamInstalled {
                    Button { model.runSteamAction() } label: {
                        Label(model.steamActionTitle, systemImage: model.steamInstalled ? "arrow.up.forward.app" : "arrow.down.circle")
                    }.buttonStyle(SecondaryButtonStyle(height: 32)).disabled(!model.canRunSteamAction).help(model.steamActionBlocker ?? "")
                }
                if !model.demoMode {
                    iconButton("folder", label: "Open Windows program…") { model.chooseProgram() }.disabled(model.busy)
                }
                if model.steamInstalled || !model.games.isEmpty || !model.programs.isEmpty {
                    iconButton("plus", label: "Add Steam game") { model.showAddGame = true }
                }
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

/// Transparent backing for the custom top bar so the window can be dragged from empty space in it.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Dark, 32pt text field chrome shared by Search and the Settings path fields.
struct DarkFieldModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).font(.system(size: 12)).padding(.horizontal, 10).frame(height: 32)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.06), lineWidth: 1))
    }
}
extension View { func darkField() -> some View { modifier(DarkFieldModifier()) } }

struct PrimaryButtonStyle: ButtonStyle {
    var height: CGFloat? = nil
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.colorSchemeContrast) private var contrast
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.black.opacity(0.9))
            .padding(.horizontal, 25).padding(.vertical, height == nil ? 13 : 0).frame(height: height)
            .background(Color.bridgeAccent.opacity(!enabled ? 0.35 : configuration.isPressed ? 0.75 : 1), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused ? .white : .clear, lineWidth: 2))
    }
}
struct SecondaryButtonStyle: ButtonStyle {
    var height: CGFloat? = nil
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.colorSchemeContrast) private var contrast
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(enabled ? 0.85 : 0.3))
            .padding(.horizontal, 14).padding(.vertical, height == nil ? 11 : 0).frame(height: height)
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

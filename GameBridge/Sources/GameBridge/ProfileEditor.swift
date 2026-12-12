import SwiftUI
import AppKit
import GameBridgeCore

struct ProfileEditor: View {
    @EnvironmentObject private var model: BridgeModel
    @Environment(\.dismiss) private var dismiss
    let game: GameProfile
    private let displayed: GameCompatibility
    @State private var title: String
    @State private var directory: String
    @State private var arguments: String
    @State private var engineID: String
    @State private var renderer: GameRenderer
    @State private var preview: GameCompatibilityPlan?
    @State private var inspecting = false
    @State private var conservativeCPU: Bool
    @State private var recordFrames: Bool
    @State private var useGameRules: Bool
    @State private var frameSummary: String?
    @State private var readingFrames = false
    @State private var compatibility: GameCompatibilityStatus
    @State private var evidence: String
    @State private var error: String?

    init(game: GameProfile, displayed: GameCompatibility) {
        self.displayed = displayed
        self.game = game
        _renderer = State(initialValue: game.renderer)
        _conservativeCPU = State(initialValue: game.conservativeCPU)
        _recordFrames = State(initialValue: game.recordFrames)
        _useGameRules = State(initialValue: game.useGameRules)
        _title = State(initialValue: game.title)
        _directory = State(initialValue: game.installDirectory ?? "")
        _arguments = State(initialValue: game.launchArguments.joined(separator: "\n"))
        _engineID = State(initialValue: game.engineID ?? "")
        _compatibility = State(initialValue: displayed.status)
        _evidence = State(initialValue: displayed.evidence)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Edit game profile").font(.system(size: 24, weight: .semibold))
                    Text("Steam app \(game.steamID)").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(FocusPlainButtonStyle()).accessibilityLabel("Close profile editor")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    field("Game title") { TextField("Title", text: $title).accessibilityLabel("Game title") }
                    field("Installation folder (optional)") {
                        HStack {
                            TextField("Discover from your Steam libraries", text: $directory).accessibilityLabel("Installation folder")
                            Button("Choose…") { chooseFolder() }
                        }
                        Text("Choose the game’s folder when it lives outside a known library. This does not verify compatibility.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    field("Graphics") {
                        Toggle("Use game-specific launch rules", isOn: $useGameRules)
                        Text("Turning this off keeps the launch arguments entered below.").font(.caption).foregroundStyle(.secondary)
                        RendererPicker(selection: $renderer)
                        Text("Match the renderer selected in the game. Explicit launch arguments take priority. Restart Steam to apply changes to the environment.")
                            .font(.caption).foregroundStyle(.secondary)
                        if !model.demoMode {
                            Button(inspecting ? "Inspecting…" : "Preview launch settings") { inspect() }
                                .disabled(inspecting)
                            if let preview {
                                LaunchPreview(plan: preview)
                                if let flag = preview.suggestedRendererArgument {
                                    Button("Add \(flag) to request this renderer in the game") {
                                        arguments += arguments.isEmpty || arguments.hasSuffix("\n") ? flag : "\n" + flag
                                    }
                                }
                            }
                        }
                    }
                    field("Performance") {
                        Toggle("Use stricter CPU emulation", isOn: $conservativeCPU).disabled(model.usesRosetta)
                        Text("Try this for crashes or incorrect physics on the native engine. It can reduce performance.").font(.caption).foregroundStyle(.secondary)
                        if !model.usesRosetta && model.runtimeGraphicsCapabilities.contains("dxmt-d3d11-metal") {
                            Toggle("Record DXMT frame times", isOn: $recordFrames)
                            Text("For DX10 and DX11 engines with telemetry support. Recording uses disk space until you exit the game.").font(.caption).foregroundStyle(.secondary)
                        }
                        if !model.demoMode, let log = model.session(for: game)?.logBasename,
                           let name = SessionManager.safeLogBasename(log) {
                            Button("Read last frame report") { loadFrames(name) }.disabled(readingFrames)
                            if let frameSummary { Text(frameSummary).font(.callout).textSelection(.enabled) }
                        }
                    }
                    field("Launch arguments") {
                        TextEditor(text: $arguments).font(.system(size: 12, design: .monospaced)).frame(height: 94)
                            .padding(5).background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                            .accessibilityLabel("Launch arguments, one argument per line")
                        Text("One literal argument per line. Keep a flag and its value on separate lines. Quality and resolution remain in your game’s settings.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    field("Preferred engine (optional)") {
                        TextField("Use your selected engine", text: $engineID).accessibilityLabel("Preferred engine identifier")
                        Text("Enter the identifier from the installed engine package. A mismatched engine is rejected before a launch.").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    field("Compatibility notes") {
                        Picker("Status", selection: $compatibility) {
                            Text("Verified").tag(GameCompatibilityStatus.verified)
                            Text("Untested").tag(GameCompatibilityStatus.untested)
                            Text("Experimental").tag(GameCompatibilityStatus.experimental)
                            Text("Unsupported").tag(GameCompatibilityStatus.unsupported)
                        }.pickerStyle(.segmented)
                        TextEditor(text: $evidence).font(.system(size: 12)).frame(height: 65).accessibilityLabel("Compatibility evidence")
                        Text("Record what you actually observed. Installation alone does not establish playable or online compatibility.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange).font(.system(size: 12)) }
                }.textFieldStyle(.roundedBorder)
                    .onChange(of: [directory, renderer.rawValue, arguments, String(useGameRules)]) { _, _ in preview = nil }
            }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save profile") { save() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(28).frame(width: 540, height: 680).background(Color.bridgeBase)
    }
    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(label).font(.system(size: 12, weight: .medium)); content() }
    }
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.message = "Choose the installation folder for \(game.title)."
        if panel.runModal() == .OK, let url = panel.url { directory = url.path }
    }
    private func edited() throws -> GameProfile {
        try GameProfile(steamID: game.steamID, title: title,
                installDirectory: directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : directory,
                launchArguments: arguments.components(separatedBy: .newlines).filter { !$0.isEmpty },
                engineID: engineID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : engineID.trimmingCharacters(in: .whitespacesAndNewlines), genre: game.genre,
                compatibility: (displayed.status == compatibility && displayed.evidence == evidence)
                    ? game.compatibility : GameCompatibility(status: compatibility, evidence: evidence),
                requiredGraphicsCapabilities: game.requiredGraphicsCapabilities, renderer: renderer,
                conservativeCPU: conservativeCPU, recordFrames: recordFrames, useGameRules: useGameRules)
    }
    private func loadFrames(_ name: String) {
        readingFrames = true
        let file = model.paths.logs.appendingPathComponent(name).appendingPathExtension("csv")
        Task {
            defer { readingFrames = false }
            do {
                let report = try await Task.detached(priority: .utility) { try FrameTelemetryReport.parse(fileAt: file) }.value
                frameSummary = String(format: "%.1f FPS · 1%% low %.1f FPS · p99 %.1f ms · %@",
                                      report.averageFPS, report.onePercentLowFPS, report.p99FrameMs, report.bottleneck.label)
            } catch {
                frameSummary = "No readable frame report for the last launch. Enable recording and restart Steam before playing."
            }
        }
    }
    private func inspect() {
        let paths = model.paths
        let detected = model.installations[game.id]?.directory
        inspecting = true; preview = nil; error = nil
        Task {
            defer { inspecting = false }
            do {
                let profile = try edited()
                let folder = (profile.installDirectory ?? detected).flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
                let result = try await Task.detached(priority: .utility) {
                    try GameCompatibilityPlan.steam(profile, paths: paths, directory: folder)
                }.value
                if try edited() == profile { preview = result }
            } catch { self.error = error.localizedDescription }
        }
    }
    private func save() {
        do {
            try model.updateGame(edited())
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

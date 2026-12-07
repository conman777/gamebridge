import SwiftUI
import AppKit
import GameBridgeCore

struct ProfileEditor: View {
    @EnvironmentObject private var model: BridgeModel
    @Environment(\.dismiss) private var dismiss
    let game: GameProfile
    @State private var title: String
    @State private var directory: String
    @State private var arguments: String
    @State private var engineID: String
    @State private var compatibility: GameCompatibilityStatus
    @State private var evidence: String
    @State private var error: String?

    init(game: GameProfile) {
        self.game = game
        _title = State(initialValue: game.title)
        _directory = State(initialValue: game.installDirectory ?? "")
        _arguments = State(initialValue: game.launchArguments.joined(separator: "\n"))
        _engineID = State(initialValue: game.engineID ?? "")
        _compatibility = State(initialValue: game.compatibility.status)
        _evidence = State(initialValue: game.compatibility.evidence)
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
    private func save() {
        do {
            let profile = try GameProfile(steamID: game.steamID, title: title,
                installDirectory: directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : directory,
                launchArguments: arguments.components(separatedBy: .newlines).filter { !$0.isEmpty },
                engineID: engineID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : engineID.trimmingCharacters(in: .whitespacesAndNewlines), genre: game.genre,
                compatibility: GameCompatibility(status: compatibility, evidence: evidence,
                    sourceURL: game.compatibility.sourceURL, checkedAt: game.compatibility.checkedAt),
                requiredGraphicsCapabilities: game.requiredGraphicsCapabilities)
            try model.updateGame(profile)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

import SwiftUI
import AppKit
import GameBridgeCore

struct PreferencesView: View {
    @EnvironmentObject private var model: BridgeModel
    @State private var draft = BridgeSettings()
    @State private var libraryInput = ""
    @State private var providerInput = ""
    @State private var prefixInput = ""
    @State private var cacheInput = ""
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if model.settingsLoadFailed { recovery }
            panel("Your runtime", icon: "cpu") {
                Text("Choose an installed engine package with its component manifest. Switching these paths does not move or delete existing game files.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                pathField("Engine package", text: $providerInput)
                Text("Select the native ARM64 provider folder containing provider.json. The package determines the provider ID.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Toggle("Allow experimental provider launches", isOn: $draft.allowExperimentalProviders)
                Text("Experimental Steam and game launches also require starting GameBridge with --allow-launches.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("Provider ID", text: $draft.providerID).textFieldStyle(.roundedBorder).accessibilityLabel("Runtime provider identifier")
                pathField("Steam environment", text: $prefixInput)
                pathField("Shader cache", text: $cacheInput)
                if model.demoMode { Text("Preview paths apply only to temporary app data.").font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            panel("Steam library folders", icon: "externaldrive") {
                Text("Only installation metadata in these folders is inspected. Steam sign-in, ownership, downloads and updates stay in Steam.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                ForEach(draft.libraryRoots, id: \.self) { root in
                    HStack {
                        Text(root).font(.system(size: 11, design: .monospaced)).lineLimit(2).textSelection(.enabled)
                        Spacer()
                        Button { draft.libraryRoots.removeAll { $0 == root } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(FocusPlainButtonStyle()).accessibilityLabel("Remove library folder \(URL(fileURLWithPath: root).lastPathComponent)")
                    }
                }
                HStack {
                    TextField("Absolute Steam library path", text: $libraryInput).textFieldStyle(.roundedBorder).accessibilityLabel("New Steam library folder")
                    Button("Choose…") { if let path = chooseFolder("Choose a Steam library folder.") { libraryInput = path } }.buttonStyle(SecondaryButtonStyle())
                    Button("Add") {
                        let value = libraryInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !value.isEmpty && !draft.libraryRoots.contains(value) { draft.libraryRoots.append(value) }
                        libraryInput = ""
                    }.buttonStyle(SecondaryButtonStyle()).disabled(libraryInput.isEmpty)
                }
            }
            panel("Privacy and safe development", icon: "lock.shield") {
                Label(model.safeMode ? "Steam and game launches disabled" : "External launches explicitly enabled", systemImage: model.safeMode ? "lock.fill" : "checkmark.shield")
                    .font(.system(size: 12, weight: .medium))
                Text("Startup is passive. Network advice runs only when requested. Diagnostic exports contain app activity and component metadata; no email, Steam account data, credentials or game logs are collected.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Live Steam and game testing requires an explicitly enabled launch session after development is ready.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let error { Label(error, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(.orange) }
            HStack {
                Button("Revert changes") { loadDraft() }.buttonStyle(SecondaryButtonStyle())
                Spacer()
                Button("Save preferences") { save() }.buttonStyle(PrimaryButtonStyle()).disabled(model.busy || model.settingsLoadFailed)
            }
            Text("App data: \(model.dataRoot.path)").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
        }.onAppear { loadDraft() }
    }
    private var recovery: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Saved preferences could not be loaded", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            Text("The original file is preserved. Restore a backup or preserve it and return to defaults.").font(.system(size: 12)).foregroundStyle(.secondary)
            HStack {
                Button("Restore backup") { model.recoverSettings(useBackup: true); loadDraft() }.disabled(model.busy || !model.settingsStore.backupAvailable)
                Button("Preserve file and use defaults") { model.recoverSettings(useBackup: false); loadDraft() }.disabled(model.busy)
            }.buttonStyle(SecondaryButtonStyle())
        }.padding(20).background(Color.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
    private func panel<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: icon).font(.system(size: 15, weight: .semibold))
            content()
        }.padding(23).frame(maxWidth: .infinity, alignment: .leading).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
    }
    private func pathField(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            HStack {
                TextField("Use default", text: text).textFieldStyle(.roundedBorder).accessibilityLabel(title)
                Button("Choose…") { if let path = chooseFolder("Choose the \(title.lowercased()) folder.") { text.wrappedValue = path } }.buttonStyle(SecondaryButtonStyle())
            }
        }
    }
    private func chooseFolder(_ message: String) -> String? {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.message = message
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
    private func loadDraft() {
        draft = model.settings; providerInput = draft.runtimeRootPath ?? ""; prefixInput = draft.prefixPath ?? ""; cacheInput = draft.shaderCachePath ?? ""; error = nil
    }
    private func save() {
        func optional(_ value: String) -> String? { let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines); return trimmed.isEmpty ? nil : trimmed }
        draft.runtimeRootPath = optional(providerInput); draft.prefixPath = optional(prefixInput); draft.shaderCachePath = optional(cacheInput)
        draft.automaticNetworkCheck = false
        do { try model.saveSettings(draft); error = nil; loadDraft() }
        catch { self.error = error.localizedDescription }
    }
}

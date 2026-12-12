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
    @State private var advancedExpanded = false
    private var proposed: BridgeSettings {
        func optional(_ value: String) -> String? { let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines); return trimmed.isEmpty ? nil : trimmed }
        var value = draft
        value.runtimeRootPath = optional(providerInput); value.prefixPath = optional(prefixInput); value.shaderCachePath = optional(cacheInput)
        value.selectedGameID = model.settings.selectedGameID
        return value
    }
    private var hasChanges: Bool { proposed != model.settings }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Button { model.selection = "Library" } label: { Label("Back to Library", systemImage: "chevron.left").font(.system(size: 12, weight: .medium)) }
                    .buttonStyle(FocusPlainButtonStyle()).foregroundStyle(.white.opacity(0.75)).keyboardShortcut(.cancelAction)
                Spacer()
            }
            Text("Settings").font(.system(size: 26, weight: .semibold)).tracking(-0.6)
            if model.settingsLoadFailed { recovery }
            if model.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(model.operationPhase ?? "Working…").font(.system(size: 12))
                    Spacer()
                    Button("Cancel") { model.cancelOperation() }.buttonStyle(SecondaryButtonStyle())
                }.padding(16).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
            }
            if let error { Label(error, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(.orange) }
            if hasChanges {
                HStack {
                    Button("Revert") { loadDraft() }.buttonStyle(SecondaryButtonStyle(height: 36))
                    Spacer()
                    Button("Save changes") { save() }.buttonStyle(PrimaryButtonStyle(height: 36))
                        .disabled(model.busy || model.settingsLoadFailed).keyboardShortcut("s")
                }
            }
            panel("Engine & Steam") {
                if model.isExperimental {
                    Picker("Windows engine", selection: Binding(get: {
                        providerInput.isEmpty && ExperimentalEngine.choices.contains(draft.providerID) ? draft.providerID : "custom"
                    }, set: { value in
                        guard ExperimentalEngine.choices.contains(value) else { return }
                        draft.providerID = value
                        providerInput = ""
                        prefixInput = ""
                    })) {
                        if !providerInput.isEmpty || !ExperimentalEngine.choices.contains(draft.providerID) {
                            Text("Custom engine").tag("custom")
                        }
                        ForEach(ExperimentalEngine.choices, id: \.self) { id in
                            Text(ExperimentalEngine.name(id)).tag(id)
                        }
                    }.disabled(model.busy || model.runtimeInspecting || model.settingsLoadFailed)
                    if providerInput.isEmpty, ExperimentalEngine.choices.contains(draft.providerID) {
                        Text(ExperimentalEngine.details(draft.providerID)).font(.callout).foregroundStyle(.secondary)
                        if let reason = ExperimentalEngine.installationIssue(draft.providerID) { issueText(reason) }
                        else if let warning = ExperimentalEngine.graphicsWarning(draft.providerID) { issueText(warning) }
                        if draft.providerID != model.settings.providerID || model.settings.runtimeRootPath != nil {
                            if let result = model.lastCheck(for: draft.providerID) {
                                Text("Last check this session · " + result.summary).font(.callout)
                            }
                            Text("Save to switch. Each engine has its own Windows environment and Steam installation. Existing files stay in place.")
                                .font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                HStack(spacing: 12) {
                    Image(systemName: model.runtimeDetected ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.system(size: 22)).foregroundStyle(model.runtimeDetected ? Color.bridgeAccent : .orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.demoMode ? "Preview environment" : "GameBridge Engine").font(.system(size: 14, weight: .semibold))
                        Text(model.readinessSummary).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    if !model.steamInstalled {
                        Button(model.steamActionTitle) { model.runSteamAction() }.disabled(!model.canRunSteamAction || hasChanges).help(model.steamActionBlocker ?? "")
                    }
                    Button(model.runtimeDetected ? "Inspect files" : (model.usesManagedEngine ? "Install engine" : "Install runtime")) {
                        if model.runtimeDetected { Task { await model.checkRuntime() } } else { model.installRuntime() }
                    }.disabled(model.busy || model.demoMode || model.runtimeInspecting || hasChanges ||
                        (model.usesManagedEngine && !model.runtimeDetected && (model.safeMode || model.engineInstallIssue != nil)))
                }.buttonStyle(SecondaryButtonStyle(height: 32))
                if let issue = model.prefixOwnershipIssue { issueText(issue) }
                if let issue = model.selectedGame.flatMap(model.graphicsIssue) { issueText(issue) }
                ForEach(Array(model.actionableRuntimeIssues.enumerated()), id: \.offset) { _, issue in issueText(issue) }
            }
            if model.usesManagedEngine && model.settings.providerID != ExperimentalEngine.id && model.runtimeDetected {
                EngineCheckPanel(unsaved: hasChanges, report: model.engineCheck)
            }
            panel("Steam library folders") {
                Text("Extra folders where Steam keeps games, such as an external drive.").font(.system(size: 12)).foregroundStyle(.secondary)
                ForEach(draft.libraryRoots, id: \.self) { root in
                    HStack {
                        Image(systemName: "externaldrive").foregroundStyle(.secondary)
                        Text(root).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer()
                        Button { draft.libraryRoots.removeAll { $0 == root } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(FocusPlainButtonStyle()).accessibilityLabel("Remove library folder \(URL(fileURLWithPath: root).lastPathComponent)")
                    }
                }
                HStack {
                    TextField("Steam library path", text: $libraryInput).darkField().accessibilityLabel("New Steam library folder")
                    Button("Choose…") { if let path = chooseFolder("Choose a Steam library folder.") { libraryInput = path } }.buttonStyle(SecondaryButtonStyle(height: 32))
                    Button("Add") {
                        let value = libraryInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !value.isEmpty && !draft.libraryRoots.contains(value) { draft.libraryRoots.append(value) }
                        libraryInput = ""
                    }.buttonStyle(SecondaryButtonStyle(height: 32)).disabled(libraryInput.isEmpty)
                }
            }
            panel("Troubleshooting") {
                HStack(spacing: 10) {
                    Button("Export diagnostics…") { model.exportDiagnostics() }
                    Button("Show logs") { model.openLogs() }.disabled(model.demoMode)
                    Button("Check connection") { model.checkNetwork() }.disabled(model.busy || model.demoMode || model.libraryRefreshing)
                    Spacer()
                }.buttonStyle(SecondaryButtonStyle(height: 32))
                if let network = model.network {
                    Text(network.summary).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                if let export = model.lastExport {
                    Text("Exported \(export.lastPathComponent)").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                Button { withAnimation(.easeInOut(duration: 0.18)) { advancedExpanded.toggle() } } label: {
                    HStack {
                        Text("Advanced").font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(advancedExpanded ? 90 : 0))
                    }.padding(20).contentShape(Rectangle())
                }.buttonStyle(FocusPlainButtonStyle())
                    .accessibilityLabel("Advanced").accessibilityValue(advancedExpanded ? "Expanded" : "Collapsed")
                if advancedExpanded {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Engine provider").font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(model.engineName).font(.system(size: 12, weight: .medium))
                        Text(model.runtimeProviderID ?? model.settings.providerID).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                        if model.runtimeState != "Ready" { Text("State: \(model.runtimeState)").font(.system(size: 11)).foregroundStyle(.secondary) }
                    }
                    pathField("Engine package folder (provider.json)", text: $providerInput)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Provider ID").font(.system(size: 11)).foregroundStyle(.secondary)
                        TextField("Provider ID", text: $draft.providerID).darkField().accessibilityLabel("Runtime provider identifier")
                    }
                    pathField("Steam environment", text: $prefixInput)
                    pathField("Shader cache", text: $cacheInput)
                    Toggle("Allow experimental provider launches", isOn: $draft.allowExperimentalProviders)
                    if model.demoMode { Text("Preview paths apply only to temporary app data.").font(.system(size: 11)).foregroundStyle(.secondary) }
                    HStack(spacing: 10) {
                        Button("Repair runtime") { model.installRuntime(repair: true) }.disabled(model.busy || model.demoMode || model.libraryRefreshing)
                        Button("Restore previous runtime") { model.rollbackRuntime() }.disabled(model.busy || model.demoMode || model.libraryRefreshing)
                    }.buttonStyle(SecondaryButtonStyle(height: 32)).disabled(model.usesManagedEngine)
                    if model.runtimeProviderID == "wine-staging-11.17" && !model.prefixReady && model.steamInstalled {
                        Button("Migrate legacy environment receipt") { model.migrateLegacyEnvironment() }
                            .buttonStyle(.link).disabled(model.busy || model.demoMode || model.libraryRefreshing)
                    }
                    Text("App data: \(model.dataRoot.path)").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                }.padding(.horizontal, 20).padding(.bottom, 20)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
        }.frame(maxWidth: 760, alignment: .leading).onAppear { loadDraft() }
    }
    private func issueText(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }
    private var recovery: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Saved settings could not be loaded", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            Text("The original file is preserved. Restore a backup or preserve it and return to defaults.").font(.system(size: 12)).foregroundStyle(.secondary)
            HStack {
                Button("Restore backup") { model.recoverSettings(useBackup: true); loadDraft() }.disabled(model.busy || !model.settingsStore.backupAvailable)
                Button("Preserve file and use defaults") { model.recoverSettings(useBackup: false); loadDraft() }.disabled(model.busy)
            }.buttonStyle(SecondaryButtonStyle())
        }.padding(20).background(Color.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
    private func panel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 14, weight: .semibold))
            content()
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
    }
    private func pathField(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            HStack {
                TextField("Use default", text: text).darkField().accessibilityLabel(title)
                Button("Choose…") { if let path = chooseFolder("Choose the \(title.lowercased()) folder.") { text.wrappedValue = path } }.buttonStyle(SecondaryButtonStyle(height: 32))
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
        var value = proposed; value.automaticNetworkCheck = false
        do { try model.saveSettings(value); error = nil; loadDraft() }
        catch { self.error = error.localizedDescription }
    }
}

struct EngineCheckPanel: View {
    @EnvironmentObject private var model: BridgeModel
    @State private var copied = false
    let unsaved: Bool
    let report: EngineCheckReport?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Windows support").font(.headline)
                Spacer()
                Button("Run engine check") {
                    copied = false
                    model.runEngineCheck()
                }.buttonStyle(SecondaryButtonStyle(height: 32))
                    .disabled(unsaved || !model.canPrepareSteam || model.libraryRefreshing)
            }
            Text("Runs small Windows programs in a temporary environment. A test window may appear briefly. No Steam or game needed.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let report, report.provider == model.settings.providerID {
                Divider()
                ForEach(report.checks) { check in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: check.state == .passed ? "checkmark.circle.fill" :
                            (check.state == .failed ? "exclamationmark.circle" : "minus.circle"))
                            .foregroundStyle(check.state == .passed ? Color.bridgeAccent : .orange)
                            .accessibilityLabel(Text(check.state.rawValue.capitalized))
                        Text(check.title).fontWeight(.medium)
                        Spacer(minLength: 14)
                        Text(check.detail).multilineTextAlignment(.trailing).foregroundStyle(.secondary)
                    }.font(.callout).accessibilityElement(children: .combine)
                }
                HStack {
                    Text(report.summary).font(.callout)
                    Spacer()
                    Button(copied ? "Copied" : "Copy report") {
                        guard let text = try? report.text() else { return }
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(text, forType: .string)
                    }.buttonStyle(SecondaryButtonStyle(height: 30))
                        .help("Includes macOS and engine versions and test results. No file paths or raw logs.")
                }
                Text("These checks do not measure frame rate or confirm a game will run.").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
    }
}

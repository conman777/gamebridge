import SwiftUI
import GameBridgeCore

struct EngineView: View {
    @EnvironmentObject private var model: BridgeModel
    private var engineDetail: String {
        if model.safeMode { return "This session is running in safe preview mode with launches disabled." }
        if model.usesManagedEngine { return ExperimentalEngine.name(model.settings.providerID) + " · " + ExperimentalEngine.details(model.settings.providerID) }
        return "The selected runtime determines CPU translation and graphics support. Check its requirements before starting a game."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 18) {
                Image(systemName: "cpu").font(.system(size: 28)).foregroundStyle(Color.bridgeAccent).frame(width: 66, height: 66).background(Color.bridgeAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 15))
                VStack(alignment: .leading, spacing: 7) {
                    Text(model.engineName).font(.system(size: 22, weight: .semibold))
                    Text(model.runtimeVersion ?? "Choose or install a runtime package to get started.").font(.system(size: 12)).foregroundStyle(.secondary)
                    Text("\(model.runtimeState) · Passive file inspection").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Text(model.safeMode ? "SAFE PREVIEW" : (model.usesRosetta ? "ROSETTA" : "APPLE SILICON")).font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
            }.padding(24).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 13))
            if let date = model.runtimeInspectionDate { Text("Runtime files inspected \(date.formatted(date: .abbreviated, time: .shortened)). The launch service validates them again before execution.").font(.system(size: 11)).foregroundStyle(.secondary) }
            if model.demoMode {
                Picker("Preview state", selection: Binding(get: { model.demoScenario }, set: { model.setDemoScenario($0) })) {
                    ForEach(["Library", "Installed", "Setup", "Failure", "Offline"], id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.segmented).accessibilityLabel("Safe preview state")
            }
            if model.busy { operationProgress }
            VStack(alignment: .leading, spacing: 10) {
                Label("macOS compatibility", systemImage: "desktopcomputer").font(.system(size: 13, weight: .medium))
                Text("This Mac · macOS \(macOSVersion)").font(.system(size: 11)).foregroundStyle(.secondary)
                Text(engineDetail)
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(20).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
            if !model.runtimeIssues.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Runtime requirements", systemImage: "info.circle").font(.system(size: 13, weight: .medium))
                    ForEach(Array(model.runtimeIssues.enumerated()), id: \.offset) { _, issue in
                        Text(issue).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading).background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            }
            VStack(spacing: 1) {
                step("01", title: "Game runtime", detail: "Manifest, component integrity and system requirements", done: model.runtimeVersion != nil) {
                    Button(model.runtimeDetected ? "Inspect files" : "Install runtime") {
                        if model.runtimeDetected { Task { await model.checkRuntime() } } else { model.installRuntime() }
                    }.disabled(model.busy || model.demoMode || model.runtimeInspecting ||
                        (!model.runtimeDetected && (model.safeMode || model.engineInstallIssue != nil)))
                }
                step("02", title: "Steam environment", detail: model.safeMode ? "Disabled in safe preview mode." : "Installation and sign-in stay in genuine Steam.", done: model.steamInstalled && model.prefixReady) {
                    Button(model.steamActionTitle) {
                        model.runSteamAction()
                    }
                        .disabled(!model.canRunSteamAction)
                }
                step("03", title: "Your game library", detail: "\(model.games.count) profiles · \(model.installedCount) confirmed installations", done: !model.games.isEmpty) {
                    Button("View library") { model.selection = "Library" }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 10) {
                Button("Choose runtime…") { model.selection = "Preferences" }
                Button("Repair runtime") { model.installRuntime(repair: true) }.disabled(model.busy || model.demoMode || model.libraryRefreshing || model.usesManagedEngine)
                Button("Restore previous runtime") { model.rollbackRuntime() }.disabled(model.busy || model.demoMode || model.libraryRefreshing || model.usesManagedEngine)
            }.buttonStyle(SecondaryButtonStyle())
            if let issue = model.prefixOwnershipIssue {
                Text(issue).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if model.runtimeProviderID == "wine-staging-11.17" && !model.prefixReady && model.steamInstalled {
                Button("Migrate known legacy environment receipt") { model.migrateLegacyEnvironment() }
                    .buttonStyle(.link).disabled(model.busy || model.demoMode || model.libraryRefreshing)
                Text("For an existing GameBridge Wine Staging environment only. Unrecognized receipts remain untouched.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 15) {
                Text("How your games run").font(.system(size: 15, weight: .semibold))
                detail("Graphics", value: "Your in-game quality and resolution are preserved")
                detail("Launch profiles", value: "Literal per-game arguments · CS2 defaults to 120 FPS")
                detail("Compatibility", value: "Installation, launch and gameplay are separate states")
                detail("Account", value: "Managed by the official Steam client")
                detail("Current session", value: model.safeMode ? "Steam and game launches disabled" : "External launches explicitly enabled")
            }.padding(24).background(.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Button("Refresh passive status") { model.refresh() }.buttonStyle(.link)
                Spacer()
                Link("Wine source & release", destination: RuntimeSpec.sourceURL).font(.system(size: 11)).disabled(model.demoMode)
            }
        }
    }
    private var operationProgress: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(model.operationPhase ?? "Working…").font(.system(size: 12, weight: .medium))
                Spacer()
                Button("Cancel") { model.cancelOperation() }.buttonStyle(SecondaryButtonStyle())
            }
            if let fraction = model.operationFraction { ProgressView(value: fraction).accessibilityLabel("Operation progress") }
            else { ProgressView().controlSize(.small).accessibilityLabel("Operation in progress") }
            Text("Cancellation preserves existing library and game files.").font(.system(size: 11)).foregroundStyle(.secondary)
        }.padding(20).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
    }
    private var macOSVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
    private func detail(_ title: String, value: String) -> some View {
        HStack(alignment: .top) { Text(title).foregroundStyle(.secondary).frame(width: 135, alignment: .leading); Text(value).fixedSize(horizontal: false, vertical: true); Spacer() }.font(.system(size: 12))
    }
    private func step<Action: View>(_ number: String, title: String, detail: String, done: Bool, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 18) {
            Group { if done { Image(systemName: "checkmark") } else { Text(number) } }.font(.system(size: 13, weight: .medium)).foregroundStyle(done ? Color.bridgeAccent : .secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 6) { Text(title).font(.system(size: 14, weight: .medium)); Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Spacer()
            action().buttonStyle(SecondaryButtonStyle())
        }.padding(22).background(Color.bridgePanel)
    }
}

struct ActivityView: View {
    @EnvironmentObject private var model: BridgeModel
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let problem = model.problem {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Something needs attention", systemImage: "exclamationmark.circle").font(.system(size: 14, weight: .medium)).foregroundStyle(.orange)
                    Text(problem).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Button("Dismiss current notice") { model.problem = nil }.buttonStyle(.link)
                }.padding(22).frame(maxWidth: .infinity, alignment: .leading).background(Color.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            }
            if let backup = model.sessionRecoveryURL {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Session history recovered", systemImage: "archivebox").font(.system(size: 14, weight: .medium))
                    Text("GameBridge started a new session history and saved the damaged original.").font(.system(size: 12))
                    Button("Show damaged history") {
                        NSWorkspace.shared.activateFileViewerSelecting([backup])
                    }.buttonStyle(.link)
                }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            }
            if !model.sessions.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Session tracking").font(.system(size: 15, weight: .semibold))
                    Text("A successful Steam request does not confirm a running game. Controls stop only a launcher created by this app.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    ForEach(model.sessions) { session in sessionRow(session) }
                }.padding(22).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
            }
            networkPanel
            HStack {
                Text("Saved app activity").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("Export report…") { model.exportDiagnostics() }.buttonStyle(SecondaryButtonStyle())
            }
            if model.events.isEmpty {
                VStack(spacing: 13) {
                    Image(systemName: "waveform.path").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text("A quiet start").font(.system(size: 20, weight: .medium))
                    Text("Setup requests, library changes and their outcomes appear here.").font(.system(size: 12)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 45)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.events) { event in eventRow(event) }
                }
            }
            if let export = model.lastExport {
                Text("Exported \(export.lastPathComponent)").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Button { model.openLogs() } label: { Label("Show local app logs", systemImage: "folder") }.buttonStyle(SecondaryButtonStyle()).disabled(model.demoMode)
        }
    }
    private var networkPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Connection advisory", systemImage: "network").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Check connection") { model.checkNetwork() }.buttonStyle(SecondaryButtonStyle()).disabled(model.busy || model.demoMode || model.libraryRefreshing)
            }
            Text("Measures one UDP test endpoint when requested. It does not test a game’s servers, official matchmaking or the cause of gameplay jitter.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let network = model.network {
                Text(network.summary).font(.system(size: 12)).textSelection(.enabled)
                if let date = model.networkDate { Text("Measured \(date.formatted(date: .abbreviated, time: .shortened)) · \(NetworkCheck.server.host)") .font(.system(size: 11)).foregroundStyle(.secondary) }
            }
        }.padding(22).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
    }
    private func sessionRow(_ session: GameSession) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(session.title).font(.system(size: 13, weight: .medium))
                Spacer()
                Text(session.state.label).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Text(session.message).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if session.state == .failed, session.logBasename != nil {
                Button("Show session log") { model.openSessionLog(session) }.buttonStyle(.link)
            }
            if session.isActive {
                HStack {
                    Button("Stop owned launcher") { model.stopSession(session) }
                        .disabled(model.safeMode || model.busy || !model.canStopSession(session))
                    Button("End tracking") { model.finishTracking(session) }.disabled(model.busy || model.canStopSession(session))
                }.buttonStyle(SecondaryButtonStyle())
                Text("End tracking only after checking your game. This does not stop a forwarded Steam/game process or verify its exit.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 12)
    }
    private func eventRow(_ event: ActivityEvent) -> some View {
        let color: Color = event.severity == .error ? .orange : event.severity == .warning ? .yellow : .bridgeAccent
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(event.operation, systemImage: event.severity == .error ? "exclamationmark.circle" : "circle.fill").foregroundStyle(color).font(.system(size: 11, weight: .medium))
                Spacer()
                Text(event.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Text(event.message).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let recovery = event.recovery { Text(recovery).font(.system(size: 11)).foregroundStyle(.secondary) }
            Rectangle().fill(.white.opacity(0.06)).frame(height: 1).padding(.top, 10)
        }.padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
    }
}

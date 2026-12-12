import SwiftUI
import AppKit
import GameBridgeCore

struct RendererPicker: View {
    @Binding var selection: GameRenderer
    var body: some View {
        Picker("Graphics backend", selection: $selection) {
            ForEach(GameRenderer.allCases, id: \.self) { backend in
                Text(backend.label).tag(backend)
            }
        }
    }
}

struct LaunchPreview: View {
    @EnvironmentObject private var model: BridgeModel
    let plan: GameCompatibilityPlan
    @State private var copyStatus: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(plan.summary).fontWeight(.medium)
            Text(plan.selection).foregroundStyle(.secondary)
            if !plan.arguments.isEmpty {
                Text("Launch arguments  " + plan.arguments.joined(separator: " ")).lineLimit(3).foregroundStyle(.secondary)
            }
            if let warning = model.engineCheck?.warning(for: plan) {
                Label(warning, systemImage: "display.trianglebadge.exclamationmark")
                    .foregroundStyle(.orange)
            }
            ForEach(plan.warnings, id: \.self) { Text($0).foregroundStyle(.secondary) }
            ForEach(plan.blockers, id: \.self) { Text($0).foregroundStyle(.orange) }
            HStack {
                Button("Copy compatibility report") {
                    do {
                        let text = try plan.communityReport()
                        NSPasteboard.general.clearContents()
                        copyStatus = NSPasteboard.general.setString(text, forType: .string) ? "Copied" : "Copy failed"
                    } catch { copyStatus = error.localizedDescription }
                }
                .help("Copies a preflight summary with the store ID and graphics settings. Excludes file paths, arguments and logs.")
                if let copyStatus { Text(copyStatus).foregroundStyle(.secondary) }
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}

struct WindowsProgramList: View {
    @EnvironmentObject private var model: BridgeModel
    let programs: [WindowsProgram]
    @State private var removing: WindowsProgram?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            Text("Windows programs").font(.headline)
            ForEach(programs) { program in
                HStack(spacing: 12) {
                    Image(systemName: "gamecontroller").foregroundStyle(Color.bridgeAccent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(program.title).fontWeight(.medium).lineLimit(1)
                        Text([program.source ?? "Local", program.executable.lastPathComponent,
                              program.renderer.label].joined(separator: " · "))
                            .foregroundStyle(.secondary).font(.caption).lineLimit(1)
                    }
                    Spacer()
                    Button("Open…") { model.selectedProgram = program }.buttonStyle(SecondaryButtonStyle(height: 30))
                    Menu {
                        Button("Add program to this environment…") { model.chooseProgram(inEnvironmentOf: program) }
                        Button("Remove shortcut…", role: .destructive) { removing = program }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Options for \(program.title)")
                }
                .padding(14).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
                .disabled(model.busy)
            }
        }
        .confirmationDialog("Remove \(removing?.title ?? "this shortcut")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible, presenting: removing) { program in
                Button("Remove shortcut", role: .destructive) { model.forgetProgram(program) }
                Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The game, Windows environment and saved games stay on disk.")
        }
    }
}

struct ProgramSheet: View {
    @EnvironmentObject private var model: BridgeModel
    @Environment(\.dismiss) private var dismiss
    @State private var program: WindowsProgram
    @State private var saveOnRun = true
    @State private var plan: GameCompatibilityPlan?
    @State private var inspected: WindowsProgram?
    @State private var error: String?
    @State private var saveError: String?

    init(program: WindowsProgram) {
        _program = State(initialValue: program)
    }

    private var environments: [WindowsProgram] {
        var seen: Set<String> = [program.executable.path]
        return (model.programs + [program]).filter { seen.insert($0.environmentAnchor.path).inserted }
    }

    private var input: WindowsProgram {
        var entry = program
        entry.arguments = entry.arguments.filter { !$0.isEmpty }
        entry.title = entry.executable.lastPathComponent
        return entry
    }

    private var current: GameCompatibilityPlan? { inspected == input ? plan : nil }
    private var canSave: Bool { !model.programLoadFailed && !model.busy }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Windows program").font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("Shortcut name", text: $program.title).textFieldStyle(.roundedBorder)
                    Text(program.executable.path).textSelection(.enabled).font(.callout)
                    if let note = program.importNote { Text(note).foregroundStyle(.orange) }
                    Picker("Windows environment", selection: $program.environmentAnchor) {
                        Text("Separate for this executable").tag(program.executable)
                        ForEach(environments) { entry in
                            Text("Shared with \(entry.title) · \(entry.environmentKey.suffix(6))").tag(entry.environmentAnchor)
                        }
                    }
                    Text("For an installer and its game, use the same environment so they share the Windows registry and installed components.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let key = program.storeKey {
                        Toggle("Use game-specific launch rules (\(key))", isOn: $program.useGameRules)
                    }
                    RendererPicker(selection: $program.renderer)
                    if let current {
                        LaunchPreview(plan: current)
                        if let flag = current.suggestedRendererArgument {
                            Button("Add \(flag) to request this renderer in the game") { program.arguments.append(flag) }
                        }
                    } else if let error, inspected == input {
                        Text(error).foregroundStyle(.orange)
                    } else { ProgressView("Inspecting executable…").controlSize(.small) }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Working directory").fontWeight(.medium)
                        HStack {
                            Text(program.directory.path).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                            Spacer()
                            Button("Choose…") { chooseDirectory() }
                            if program.workingDirectory != nil { Button("Reset") { program.workingDirectory = nil } }
                        }
                        Text("Launch arguments, one per line").fontWeight(.medium)
                        TextEditor(text: Binding(
                            get: { program.arguments.joined(separator: "\n") },
                            set: { program.arguments = $0.isEmpty ? [] : $0.components(separatedBy: .newlines) }
                        )).font(.system(.body, design: .monospaced)).frame(height: 64)
                    }
                    Text("Wine can access your Mac’s files. Only run programs you trust.")
                        .foregroundStyle(.secondary)
                    if !model.canPrepareSteam {
                        Text(model.safeMode ? "Safe mode allows inspection and saving only." : "A ready engine is required to run this program.")
                            .foregroundStyle(.secondary)
                    }
                    if let saveError { Text(saveError).foregroundStyle(.orange) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Toggle("Save on run", isOn: $saveOnRun).disabled(!canSave)
                Button("Save only") { submit(run: false) }.disabled(!canSave || current == nil)
                Button(saveOnRun ? "Save & Run" : "Run once") { submit(run: true) }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!model.canPrepareSteam || current?.blockers.isEmpty != true || (saveOnRun && !canSave))
            }
        }
        .padding(24).frame(width: 570, height: 610)
        .onAppear { if model.programLoadFailed { saveOnRun = false } }
        .task(id: input) {
            plan = nil; error = nil; saveError = nil
            let paths = model.paths, entry = input
            do {
                try await Task.sleep(for: .milliseconds(180))
                let worker = Task.detached(priority: .utility) {
                    try entry.preview(paths: paths.standalone(entry.environmentAnchor))
                }
                let preview = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                if !Task.isCancelled { inspected = entry; plan = preview }
            } catch {
                if !Task.isCancelled { inspected = entry; self.error = error.localizedDescription }
            }
        }
    }

    private func submit(run: Bool) {
        do {
            program.arguments = program.arguments.filter { !$0.isEmpty }
            try program.validate()
            if !run || saveOnRun { try model.saveProgram(program) }
            dismiss()
            if run { model.launchStandalone(program) }
        } catch { saveError = error.localizedDescription }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = program.directory
        if panel.runModal() == .OK, let url = panel.url { program.workingDirectory = url }
    }
}

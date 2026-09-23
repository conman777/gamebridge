import SwiftUI
import GameBridgeCore

struct EngineView: View {
    @EnvironmentObject var model: BridgeModel
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 18) {
                Image(systemName: "cpu").font(.system(size: 28)).foregroundStyle(Color.bridgeAccent).frame(width: 66, height: 66).background(Color.bridgeAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 15))
                VStack(alignment: .leading, spacing: 7) {
                    Text(model.engineName).font(.system(size: 22, weight: .semibold))
                    Text(model.runtimeVersion ?? "Set up the runtime to get started.").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Text("DEVELOPMENT").font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1).foregroundStyle(.secondary)
            }.padding(24).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("macOS compatibility", systemImage: "desktopcomputer").font(.system(size: 13, weight: .medium))
                    Spacer()
                    Text("This Mac · macOS \(macOSVersion)").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text("The current game engine requires Rosetta. macOS 28 support is not established; a successful runtime check does not confirm game compatibility.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Link("Apple’s Rosetta support changes", destination: URL(string: "https://support.apple.com/en-us/102527")!)
                    .font(.system(size: 11))
            }.padding(19).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
            VStack(spacing: 1) {
                step("01", title: "Game runtime", detail: model.paths.shaderCache == nil ? "Independent Wine environment" : "DirectX 11 graphics through DXMT and Metal", done: model.runtimeVersion != nil) {
                    Button(model.runtimeVersion == nil ? "Set up runtime" : "Check runtime") {
                        if model.runtimeVersion == nil { model.installRuntime() } else { Task { await model.checkRuntime() } }
                    }.disabled(model.busy)
                }
                step("02", title: "Steam", detail: "Sign-in, game downloads and updates stay in Steam.", done: model.steamInstalled && model.prefixReady) {
                    Button(model.steamInstalled ? "Open Steam" : "Install Steam") { model.steamInstalled ? model.openSteam() : model.installSteam() }.disabled(model.runtimeVersion == nil || model.busy)
                }
                step("03", title: "Your game library", detail: "\(model.games.count) \(model.games.count == 1 ? "game" : "games") added · Saved on this Mac", done: !model.games.isEmpty) {
                    Button("View library") { model.selection = "Library" }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 17) {
                Text("How your games run").font(.system(size: 15, weight: .semibold))
                detail("Graphics", value: "Uses your in-game quality and resolution")
                detail("CS2 frame limit", value: "120 FPS launch profile")
                detail("Compatibility", value: "Varies by game · See its library status")
                detail("Account", value: "Managed by the official Steam client")
            }.padding(24).background(.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Button("Refresh status") { model.refresh() }.buttonStyle(.link)
                Spacer()
                Link("Wine source & release", destination: RuntimeSpec.sourceURL).font(.system(size: 11))
            }
        }
    }
    private var macOSVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }
    func detail(_ title: String, value: String) -> some View {
        HStack { Text(title).foregroundStyle(.secondary).frame(width: 135, alignment: .leading); Text(value); Spacer() }.font(.system(size: 12))
    }
    func step<Action: View>(_ number: String, title: String, detail: String, done: Bool, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 18) {
            Group { if done { Image(systemName: "checkmark") } else { Text(number) } }.font(.system(size: 13, weight: .medium)).foregroundStyle(done ? Color.bridgeAccent : .secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 6) { Text(title).font(.system(size: 14, weight: .medium)); Text(detail).font(.system(size: 12)).foregroundStyle(.secondary) }
            Spacer()
            action().buttonStyle(SecondaryButtonStyle())
        }.padding(22).background(Color.bridgePanel)
    }
}

struct ActivityView: View {
    @EnvironmentObject var model: BridgeModel
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let problem = model.problem {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Something needs attention", systemImage: "exclamationmark.circle").font(.system(size: 14, weight: .medium)).foregroundStyle(.orange)
                    Text(problem).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }.padding(22).frame(maxWidth: .infinity, alignment: .leading).background(Color.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            }
            if model.events.isEmpty {
                VStack(spacing: 13) {
                    Image(systemName: "waveform.path").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text("A quiet start").font(.system(size: 20, weight: .medium))
                    Text("Your launch requests and setup activity will appear here.").font(.system(size: 12)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 75)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.events.enumerated()), id: \.offset) { _, event in
                        HStack(alignment: .top, spacing: 12) {
                            Circle().fill(Color.bridgeAccent.opacity(0.65)).frame(width: 5, height: 5).padding(.top, 5)
                            Text(event).font(.system(size: 12)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(.vertical, 17)
                        Rectangle().fill(.white.opacity(0.06)).frame(height: 1)
                    }
                }
            }
            Button { model.openLogs() } label: { Label("Show local logs", systemImage: "folder") }.buttonStyle(SecondaryButtonStyle())
        }
    }
}

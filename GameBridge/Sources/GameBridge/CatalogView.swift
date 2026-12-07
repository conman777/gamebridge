import SwiftUI
import GameBridgeCore

struct CatalogView: View {
    @EnvironmentObject private var model: BridgeModel
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Build your library", systemImage: "sparkles").font(.system(size: 18, weight: .semibold))
                Text("These profiles link to genuine Steam games. Adding one does not buy, install or establish GameBridge compatibility. Some games have native Mac versions or additional launcher requirements.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(22).frame(maxWidth: .infinity, alignment: .leading).background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
            HStack {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search titles or genres", text: $model.catalogSearch).textFieldStyle(.plain).accessibilityLabel("Search game catalog")
                }.padding(11).background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                Text("\(model.catalogGames.count) profiles").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange).font(.system(size: 12)) }
            if model.catalogGames.isEmpty {
                Text("No titles match this search. You can add any Steam app ID from your library.").font(.system(size: 13)).foregroundStyle(.secondary).padding(.vertical, 25)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 16)], spacing: 16) {
                ForEach(model.catalogGames) { entry in catalogCard(entry) }
            }
        }
    }
    private func catalogCard(_ entry: GameCatalogEntry) -> some View {
        let added = model.games.contains { $0.id == entry.id }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                Image(systemName: "gamecontroller.fill").font(.system(size: 25)).foregroundStyle(Color.bridgeAccent.opacity(0.75))
                Spacer()
                let status = model.effectiveCompatibility(entry.profile).status
                Text(model.compatibilityText(entry.profile)).font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(status == .verified ? Color.bridgeAccent : status == .untested ? .secondary : .orange)
            }
            Text(entry.profile.title).font(.system(size: 17, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Text(entry.tags.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.secondary)
            if entry.nativeMacAvailable {
                Label("Native Mac version available", systemImage: "apple.logo").font(.system(size: 11)).foregroundStyle(Color.bridgeAccent)
            }
            Text(entry.installationNote).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 1)
            HStack {
                Button {
                    if added { model.showInLibrary(entry.id) }
                    else {
                        do { try model.addGame(entry.profile); error = nil }
                        catch { self.error = error.localizedDescription }
                    }
                } label: { Label(added ? "In your library" : "Add to library", systemImage: added ? "checkmark" : "plus") }
                    .buttonStyle(SecondaryButtonStyle()).disabled(model.libraryLoadFailed)
                    .accessibilityLabel(added ? "View \(entry.profile.title) in library" : "Add \(entry.profile.title) profile")
                Spacer()
                Link("Store", destination: entry.storeURL).font(.system(size: 11)).disabled(model.demoMode).accessibilityLabel("Steam store page for \(entry.profile.title)")
            }
        }.padding(20).frame(maxWidth: .infinity, minHeight: 235, alignment: .topLeading)
            .background(Color.bridgePanel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.06), lineWidth: 1))
    }
}

import Foundation

public struct GameCatalogEntry: Identifiable, Equatable {
    public let profile: GameProfile
    public let storeURL: URL
    public let tags: [String]
    public let installationNote: String
    public let nativeMacAvailable: Bool
    public var id: String { profile.id }

    public init(profile: GameProfile, storeURL: URL, tags: [String],
                installationNote: String, nativeMacAvailable: Bool = false) {
        self.profile = profile
        self.storeURL = storeURL
        self.tags = tags
        self.installationNote = installationNote
        self.nativeMacAvailable = nativeMacAvailable
    }
}

/// A selectable starter catalog, based on public official store requirements checked
/// on 11 October 2026. It is not an ownership list, a Mac-demand ranking, or a compatibility promise.
/// Adding a profile neither starts Steam nor installs a game.
public enum GameCatalog {
    public static let starterGames: [GameCatalogEntry] = [
        entry("730", "Counter-Strike 2", genre: "Competitive shooter", tags: ["Multiplayer", "DirectX 11", "VAC"],
              note: "The DirectX 11 profile uses a 120 FPS cap. The original engine had an M5 online play report."),
        entry("2694490", "Path of Exile 2", genre: "Action RPG", tags: ["Native Mac available", "DirectX 12", "DirectX 11", "Vulkan"], nativeMac: true,
              note: "The original engine’s M5 gameplay report used DirectX 12. Match the graphics preference to the renderer selected in the game."),
        entry("578080", "PUBG: BATTLEGROUNDS", genre: "Battle royale", tags: ["Multiplayer", "Kernel anti-cheat"],
              note: "Steam lists kernel-level KRAFTON Security Services anti-cheat. GameBridge has no verified compatible multiplayer path; publisher requirements must be reviewed before testing."),
        entry("1245620", "ELDEN RING", genre: "Action RPG", tags: ["DirectX 12", "Easy Anti-Cheat"],
              evidenceURL: "https://en.bandainamcoent.eu/elden-ring/news/elden-ring-patch-notes-version-1101",
              note: "Steam lists DirectX 12; the publisher documents Easy Anti-Cheat. A DirectX 12 capable provider and separate online-play verification are required."),
        entry("271590", "Grand Theft Auto V Legacy", genre: "Open world", tags: ["Rockstar account", "Kernel anti-cheat"],
              note: "Steam lists a Rockstar account and kernel-level BattlEye. GTA Online support is unverified; GameBridge does not change publisher anti-cheat settings."),
        entry("3240220", "Grand Theft Auto V Enhanced", genre: "Open world", tags: ["DirectX 12", "Rockstar account", "Kernel anti-cheat"],
              evidenceURL: "https://support.rockstargames.com/articles/2Bg4OssFDYK9cgg0CBChnU/gtav-title-update-1-70-notes-ps5-ps4-xbox-series-x-s-xbox-one-pc",
              note: "Rockstar requires DirectX 12 capable graphics; Steam lists a Rockstar account and kernel-level BattlEye. Graphics and GTA Online compatibility have not been established."),
        entry("582010", "Monster Hunter: World", genre: "Action RPG", tags: ["Co-op", "DirectX 11", "DirectX 12 recommended"],
              note: "Steam lists DirectX 11 minimum and DirectX 12 recommended. Rendering, controller input and online co-op await testing."),
        entry("2246340", "Monster Hunter Wilds", genre: "Action RPG", tags: ["Co-op", "DirectX 12", "Denuvo"],
              note: "Steam lists DirectX 12 and Denuvo. It requires a capable graphics provider; authentication, graphics and co-op await testing."),
        entry("990080", "Hogwarts Legacy", genre: "Action RPG", tags: ["Single player", "DirectX 12", "Denuvo"],
              note: "Steam lists DirectX 12 and Denuvo. Graphics-provider support and normal publisher authentication await testing."),
        entry("292030", "The Witcher 3: Wild Hunt — Remastered", genre: "Action RPG", tags: ["Single player", "Graphics API unconfirmed"],
              note: "The current Steam requirements do not specify a DirectX version. Verify the selected game's renderer and provider before testing."),
        entry("1174180", "Red Dead Redemption 2", genre: "Open world", tags: ["Vulkan or DirectX 12", "Rockstar account"],
              evidenceURL: "https://support.rockstargames.com/articles/2MQafAtBWiOUJrPDLx5I2U/err-gfx-init-error-when-launching-red-dead-redemption-2-on-pc",
              note: "Rockstar documents Vulkan or DirectX 12 and Steam lists a Rockstar account. No graphics or online compatibility is established."),
        entry("553850", "HELLDIVERS 2", genre: "Co-op shooter", tags: ["Multiplayer", "Kernel anti-cheat", "Internet required"],
              note: "Steam lists kernel-level nProtect GameGuard and the publisher requires an internet connection. Check current publisher account conditions; no compatible GameBridge multiplayer path has been verified."),
        entry("526870", "Satisfactory", genre: "Factory building", tags: ["Co-op", "DirectX 11/12 or Vulkan"],
              evidenceURL: "https://www.satisfactorygame.com/support/",
              note: "Official support documents DirectX 11, DirectX 12 and Vulkan renderer options. GameBridge rendering, saves and co-op await testing."),
        entry("1623730", "Palworld", genre: "Survival", tags: ["Co-op", "DirectX 11"],
              note: "Steam lists DirectX 11. Graphics, controller input, saves and online co-op await testing."),
        entry("632360", "Risk of Rain 2", genre: "Roguelike shooter", tags: ["Co-op", "DirectX 11"],
              note: "Steam lists DirectX 11. Graphics, input, saves and online co-op await testing."),
        entry("489830", "The Elder Scrolls V: Skyrim Special Edition", genre: "Action RPG", tags: ["Single player", "Graphics API unconfirmed"],
              note: "The current Steam page does not specify a DirectX version. Rendering, audio, saves and the selected game version await testing."),
        entry("377160", "Fallout 4", genre: "Action RPG", tags: ["Single player", "Graphics API unconfirmed"],
              note: "The current Steam page does not specify a DirectX version. Rendering, audio, saves and the selected game version await testing."),
        entry("284160", "BeamNG.drive", genre: "Driving simulation", tags: ["DirectX 11", "Simulation"],
              note: "Steam lists DirectX 11. Physics performance, rendering and controller input await testing."),
        entry("548430", "Deep Rock Galactic", genre: "Co-op shooter", tags: ["Co-op", "DirectX 11"],
              note: "Steam lists DirectX 11. Rendering, input, saves and online co-op await testing."),
        entry("648800", "Raft", genre: "Survival", tags: ["Co-op", "DirectX 11"],
              note: "Steam lists DirectX 11. Rendering, audio, saves and online co-op await testing."),
        entry("1966720", "Lethal Company", genre: "Co-op horror", tags: ["Co-op", "DirectX 11"],
              note: "Steam lists DirectX 11. Rendering, input, voice audio and online co-op await testing."),
        entry("1086940", "Baldur's Gate 3", genre: "RPG", tags: ["Native Mac available", "DirectX 11 Windows"], nativeMac: true,
              note: "Steam offers a native macOS version. Prefer that option when it meets your needs; this Windows profile is untested with GameBridge."),
        entry("1091500", "Cyberpunk 2077", genre: "Action RPG", tags: ["Native Mac available", "DirectX 12 Windows"], nativeMac: true,
              note: "Steam offers a native Apple Silicon macOS version. The Windows version requires DirectX 12 and is untested with GameBridge."),
        entry("892970", "Valheim", genre: "Survival", tags: ["Native Mac available", "Co-op"], nativeMac: true,
              note: "Steam offers a native macOS version. The Windows profile's rendering, input and online co-op have not been tested with GameBridge."),
        entry("413150", "Stardew Valley", genre: "Farming simulation", tags: ["Native Mac available", "Co-op"], nativeMac: true,
              note: "Steam offers a native macOS version. This Windows profile is untested with GameBridge; the native version is an available alternative.")
    ]

    public static func entry(steamID: String) -> GameCatalogEntry? {
        guard let id = try? GameProfile.normalizedSteamID(steamID) else { return nil }
        return starterGames.first { $0.id == id }
    }

    /// Existing catalog records cover the earlier engine only. User-entered
    /// evidence, including negative results, remains independent of that catalog.
    public static func compatibility(for game: GameProfile, providerID: String?) -> GameCompatibility {
        guard let catalog = entry(steamID: game.id)?.profile.compatibility,
              game.compatibility == .untested || game.compatibility == catalog else { return game.compatibility }
        if catalog.status == .verified && providerID != ExperimentalEngine.id {
            return GameCompatibility(status: .untested,
                evidence: "The earlier gameplay report used the original engine. This configuration is untested.")
        }
        return catalog
    }

    private static func entry(_ steamID: String, _ title: String, genre: String,
                              tags: [String], nativeMac: Bool = false, evidenceURL: String? = nil,
                              note: String) -> GameCatalogEntry {
        let source = URL(string: "https://store.steampowered.com/app/\(steamID)/")!
        let evidence: GameCompatibility
        switch steamID {
        case "730":
            evidence = GameCompatibility(status: .verified,
                evidence: "Verified on Apple Silicon M5 (DXMT D3D11): 96–114 FPS in local Dust II and 79–82 FPS in official Valve VAC Deathmatch.",
                sourceURL: evidenceURL ?? source.absoluteString, checkedAt: "2026-12-07")
        case "2694490":
            evidence = GameCompatibility(status: .verified,
                evidence: "Verified on Apple Silicon M5 (VKD3D-Proton / KosmicKrisp Vulkan + MetalFX): playable in-zone combat and town exploration.",
                sourceURL: evidenceURL ?? source.absoluteString, checkedAt: "2026-12-07")
        default:
            evidence = GameCompatibility(status: .untested,
                evidence: "GameBridge gameplay has not been tested. " + note,
                sourceURL: evidenceURL ?? source.absoluteString, checkedAt: "2026-10-11")
        }
        let profile = try! GameProfile(steamID: steamID, title: title, genre: genre, compatibility: evidence,
            requiredGraphicsCapabilities: graphicsBackends(steamID: steamID))
        return GameCatalogEntry(profile: profile, storeURL: source, tags: tags,
            installationNote: note, nativeMacAvailable: nativeMac)
    }

    private static func graphicsBackends(steamID: String) -> [String] {
        switch steamID {
        case "730", "1623730", "632360", "284160", "548430", "648800", "1966720", "1086940", "892970":
            return ["dxmt-d3d11-metal"]
        case "413150":
            return ["dxmt-d3d10-metal"]
        case "271590":
            return ["dxmt-d3d10-metal", "dxmt-d3d11-metal"]
        case "1245620", "3240220", "2246340", "990080", "1091500":
            return ["vkd3d-d3d12-metal"]
        case "582010":
            return ["dxmt-d3d11-metal", "vkd3d-d3d12-metal"]
        case "1174180":
            return ["vkd3d-d3d12-metal", "vulkan-metal"]
        case "2694490":
            return ["vkd3d-d3d12-metal", "dxmt-d3d11-metal", "vulkan-metal"]
        case "526870":
            return ["dxmt-d3d11-metal", "vkd3d-d3d12-metal", "vulkan-metal"]
        default:
            // An unspecified API must stay unknown rather than inherit another game's renderer.
            return []
        }
    }
}

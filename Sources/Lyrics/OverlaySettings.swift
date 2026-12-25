import AppKit

@MainActor
final class OverlaySettings: ObservableObject {
    enum Style: String, CaseIterable, Identifiable {
        case glass, frosted, clear
        var id: String { rawValue }
        var label: String {
            switch self {
            case .glass: return "Liquid Glass"
            case .frosted: return "Frosted"
            case .clear: return "Text Only"
            }
        }
    }

    enum TextSize: String, CaseIterable, Identifiable {
        case small, medium, large
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        /// The current line. The next line scales with it.
        var current: CGFloat {
            switch self {
            case .small: return 15
            case .medium: return 18
            case .large: return 22
            }
        }
        var next: CGFloat { (current * 0.78).rounded() }
    }

    private let defaults = UserDefaults.standard

    @Published var style: Style { didSet { defaults.set(style.rawValue, forKey: "lyrics_style") } }
    @Published var textSize: TextSize { didSet { defaults.set(textSize.rawValue, forKey: "lyrics_textSize") } }
    @Published var isVisible: Bool { didSet { defaults.set(isVisible, forKey: "lyrics_isVisible") } }
    @Published var showNextLine: Bool { didSet { defaults.set(showNextLine, forKey: "lyrics_showNextLine") } }
    /// On by default: the card fades out when Music pauses or stops, and back in when it plays.
    @Published var autoHideWhenPaused: Bool { didSet { defaults.set(autoHideWhenPaused, forKey: "lyrics_autoHideWhenPaused") } }
    /// On by default: the card hides for songs with no lyrics (or instrumentals) and
    /// comes back when a song with lyrics plays.
    @Published var hideWhenNoLyrics: Bool { didSet { defaults.set(hideWhenNoLyrics, forKey: "lyrics_hideWhenNoLyrics") } }
    /// On by default: the card hides when a song only has unsynced lyrics whose line
    /// timing is estimated, instead of showing a guess.
    @Published var hideWhenApproximateTiming: Bool { didSet { defaults.set(hideWhenApproximateTiming, forKey: "lyrics_hideWhenApproximateTiming") } }
    /// On: clicks pass straight through the overlay. Off: you can drag it around.
    @Published var clickThrough: Bool { didSet { defaults.set(clickThrough, forKey: "lyrics_clickThrough") } }
    /// Which player to read lyrics timing from. Automatic picks whichever is playing.
    @Published var player: PlayerChoice { didSet { defaults.set(player.rawValue, forKey: "lyrics_player") } }
    /// Cider's optional API token (Cider > Settings > Connectivity > Manage External
    /// Application Access). Empty means "send no token". CiderBridge reads it straight
    /// from UserDefaults on its background queue.
    /// GUESS/TODO: kept in UserDefaults for now; it's only a local-API token, but it
    /// could move to the Keychain (CredentialStore).
    @Published var ciderToken: String { didSet { defaults.set(ciderToken, forKey: CiderBridge.tokenDefaultsKey) } }
    /// Bumped by "Move to Top Right".
    @Published var resetPositionToken = 0

    init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [
            "lyrics_style": Style.glass.rawValue,
            "lyrics_textSize": TextSize.medium.rawValue,
            "lyrics_isVisible": true,
            "lyrics_showNextLine": true,
            "lyrics_autoHideWhenPaused": true,
            "lyrics_hideWhenNoLyrics": true,
            "lyrics_hideWhenApproximateTiming": true,
            "lyrics_clickThrough": true,
            "lyrics_player": PlayerChoice.auto.rawValue,
        ])
        style = Style(rawValue: defaults.string(forKey: "lyrics_style") ?? "") ?? .glass
        textSize = TextSize(rawValue: defaults.string(forKey: "lyrics_textSize") ?? "") ?? .medium
        isVisible = defaults.bool(forKey: "lyrics_isVisible")
        showNextLine = defaults.bool(forKey: "lyrics_showNextLine")
        autoHideWhenPaused = defaults.bool(forKey: "lyrics_autoHideWhenPaused")
        hideWhenNoLyrics = defaults.bool(forKey: "lyrics_hideWhenNoLyrics")
        hideWhenApproximateTiming = defaults.bool(forKey: "lyrics_hideWhenApproximateTiming")
        clickThrough = defaults.bool(forKey: "lyrics_clickThrough")
        player = PlayerChoice(rawValue: defaults.string(forKey: "lyrics_player") ?? "") ?? .auto
        ciderToken = defaults.string(forKey: CiderBridge.tokenDefaultsKey) ?? ""
    }

    // MARK: Position, stored as the gap from the top-right corner of the screen

    var savedInset: CGPoint? {
        get {
            guard defaults.object(forKey: "lyrics_insetX") != nil else { return nil }
            return CGPoint(x: defaults.double(forKey: "lyrics_insetX"), y: defaults.double(forKey: "lyrics_insetY"))
        }
        set {
            if let newValue {
                defaults.set(Double(newValue.x), forKey: "lyrics_insetX")
                defaults.set(Double(newValue.y), forKey: "lyrics_insetY")
            } else {
                defaults.removeObject(forKey: "lyrics_insetX")
                defaults.removeObject(forKey: "lyrics_insetY")
            }
        }
    }

    // MARK: Per-song timing nudges (seconds, positive shows lyrics earlier)

    func offset(for key: String) -> Double {
        (defaults.dictionary(forKey: "lyrics_offsets") as? [String: Double])?[key] ?? 0
    }

    func setOffset(_ value: Double, for key: String) {
        var all = (defaults.dictionary(forKey: "lyrics_offsets") as? [String: Double]) ?? [:]
        all[key] = abs(value) < 0.01 ? nil : value
        defaults.set(all, forKey: "lyrics_offsets")
    }
}

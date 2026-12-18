import Foundation

/// A music player the overlay can read. Shared by the lyrics reader and anything else
/// (like the scrobbler) that wants to know what's playing.
protocol NowPlayingSource: AnyObject, Sendable {
    /// Stable id: "music" or "cider".
    var id: String { get }
    /// Shown in the menu and messages: "Apple Music" or "Cider".
    var displayName: String { get }
    /// Cheap check that the app is open. No network calls or Apple events.
    var isRunning: Bool { get }
    /// Blocking. Call on a background queue only, never the main thread.
    func snapshot() -> PlayerSnapshot
}

/// Which player to read, picked in the menu.
enum PlayerChoice: String, CaseIterable, Identifiable, Sendable {
    case auto, music, cider
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Automatic"
        case .music: return "Apple Music"
        case .cider: return "Cider"
        }
    }
}

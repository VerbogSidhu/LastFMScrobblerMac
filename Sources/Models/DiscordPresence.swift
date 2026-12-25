import Foundation

/// One "Listening to" card, already fitted to Discord's field limits.
struct DiscordPresence: Equatable, Sendable {
    static let activityName = "Apple Music"

    let title: String
    let titleURL: String?
    let artist: String?
    let artistURL: String?
    var artworkURL: String?
    let start: Date
    let end: Date?

    /// nil when there is no title to show.
    init?(title: String, artist: String, position: Int, duration: Int, sampledAt: Date) {
        guard let fittedTitle = Self.text(title) else { return nil }
        self.title = fittedTitle
        self.artist = Self.text(artist)
        let hasArtist = self.artist != nil
        titleURL = hasArtist ? Self.link(LastFMLinks.track(artist: artist, track: title)) : nil
        artistURL = hasArtist ? Self.link(LastFMLinks.artist(artist)) : nil
        start = sampledAt.addingTimeInterval(-Double(max(0, position)))
        end = duration > 0 ? start.addingTimeInterval(Double(duration)) : nil
    }

    /// True when Discord already shows this. Positions are sampled in whole seconds, so the start
    /// time wobbles; only a larger jump (a seek or a repeat) is worth another update.
    func isShown(by other: DiscordPresence?, tolerance: TimeInterval = 3) -> Bool {
        guard let other else { return false }
        return title == other.title && titleURL == other.titleURL && artist == other.artist
            && artworkURL == other.artworkURL && abs(start.timeIntervalSince(other.start)) <= tolerance
            && (end == nil) == (other.end == nil)
    }

    /// Text fields must hold 2 to 128 characters.
    static func text(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.utf16.count < 2 { return trimmed + "\u{200B}" }
        guard trimmed.utf16.count > 128 else { return trimmed }
        var result = ""
        var length = 0
        for character in trimmed {
            length += character.utf16.count
            if length > 127 { break }
            result.append(character)
        }
        return result + "…"
    }

    /// Links may hold 256 characters; a cut link would be wrong, so a longer one is left out.
    static func link(_ url: URL?) -> String? {
        guard let value = url?.absoluteString, value.utf16.count <= 256 else { return nil }
        return value
    }

    /// Discord loads the image itself, so only a public https address works.
    static func artwork(_ value: String?) -> String? {
        guard let value, value.utf16.count <= 300, URL(string: value)?.scheme == "https" else { return nil }
        return value
    }
}

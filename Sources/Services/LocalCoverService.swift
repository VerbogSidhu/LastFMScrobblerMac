import Foundation

/// Covers for releases that online catalogs do not carry. Discord loads artwork from a public
/// https address, so covers are served from the project's public GitHub repository. An entry
/// with a `title` matches one track; an entry with an `album` matches every track on it.
enum LocalCoverService {
    struct Cover: Equatable, Sendable {
        let artist: String
        let album: String?
        let title: String?
        let address: String

        init(artist: String, album: String? = nil, title: String? = nil, address: String) {
            self.artist = artist
            self.album = album
            self.title = title
            self.address = address
        }
    }

    static let covers: [Cover] = [
        Cover(artist: "Jane Remover", title: "Push",
              address: "https://raw.githubusercontent.com/VerbogSidhu/LastFMScrobblerMac/main/Resources/PushCover.jpg"),
        Cover(artist: "leroy", album: "status update music",
              address: "https://raw.githubusercontent.com/VerbogSidhu/LastFMScrobblerMac/main/Resources/LeroyStatusUpdateMusicCover.jpg")
    ]

    /// The public image address for a cover, or nil when the track has none.
    static func url(artist: String, album: String, title: String, in covers: [Cover] = LocalCoverService.covers) -> String? {
        cover(artist: artist, album: album, title: title, in: covers).flatMap { DiscordPresence.artwork($0.address) }
    }

    static func cover(artist: String, album: String, title: String, in covers: [Cover] = LocalCoverService.covers) -> Cover? {
        let wantedArtist = normalized(artist), wantedAlbum = normalized(album), wantedTitle = normalized(title)
        return covers.first { cover in
            guard normalized(cover.artist) == wantedArtist else { return false }
            if let wanted = cover.album, normalized(wanted) != wantedAlbum { return false }
            if let wanted = cover.title, normalized(wanted) != wantedTitle { return false }
            return cover.album != nil || cover.title != nil
        }
    }

    static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

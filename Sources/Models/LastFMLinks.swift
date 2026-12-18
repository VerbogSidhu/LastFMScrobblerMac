import Foundation

/// Last.fm website links built from names. The website, not the API, is how a user loves a track
/// or edits their library.
enum LastFMLinks {
    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// One URL path segment: everything but unreserved characters is escaped, so "/", "+", "&",
    /// "?", "#" and "%" in a name can never change the shape of the URL.
    static func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    static func artist(_ name: String) -> URL? {
        URL(string: "https://www.last.fm/music/\(segment(name))")
    }

    static func album(artist: String, album: String) -> URL? {
        URL(string: "https://www.last.fm/music/\(segment(artist))/\(segment(album))")
    }

    static func track(artist: String, track: String) -> URL? {
        URL(string: "https://www.last.fm/music/\(segment(artist))/_/\(segment(track))")
    }

    static func library(username: String) -> URL? {
        guard !username.isEmpty else { return nil }
        return URL(string: "https://www.last.fm/user/\(segment(username))/library")
    }

    static func profile(username: String) -> URL? {
        guard !username.isEmpty else { return nil }
        return URL(string: "https://www.last.fm/user/\(segment(username))")
    }
}

enum AppleMusicLinks {
    /// A search link; "&", "+" and "#" in a name are escaped so they stay part of the term.
    static func search(_ term: String) -> URL? {
        URL(string: "music://music.apple.com/search?term=\(LastFMLinks.segment(term))")
    }
}

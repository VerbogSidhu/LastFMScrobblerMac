import Foundation

// MARK: - Domain Models

/// A play shown in lists. Every row comes from a play stored on this Mac.
struct RecentTrack: Identifiable {
    /// Stable for rows that come from a local record (it is the record's ID); random otherwise.
    let id: UUID
    let name: String
    let artist: String
    let album: String
    let imageURL: String?
    /// Unix seconds as text, like Last.fm's `uts`.
    let date: String?
    let nowPlaying: Bool
    /// The local `ScrobbleRecord` this row was built from, if any.
    let recordID: UUID?

    init(name: String, artist: String, album: String, imageURL: String?, date: String?,
         nowPlaying: Bool, recordID: UUID? = nil) {
        self.id = recordID ?? UUID()
        self.name = name; self.artist = artist; self.album = album
        self.imageURL = imageURL; self.date = date; self.nowPlaying = nowPlaying
        self.recordID = recordID
    }

    /// Bridges a locally stored play. `date` carries Unix seconds.
    init(record: ScrobbleRecord) {
        self.init(name: record.track, artist: record.artist, album: record.album, imageURL: nil,
                  date: String(Int(record.timestamp.timeIntervalSince1970)), nowPlaying: false,
                  recordID: record.id)
    }

    /// The moment this play started, parsed from `date`.
    var playedAt: Date? { date.flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)) }
}

struct TopArtist: Identifiable {
    var id: String { name.lowercased() }
    let name: String
    let playcount: Int
    let imageURL: String?
    let rank: Int?
}

struct TopAlbum: Identifiable {
    var id: String { artist.lowercased() + "\u{1F}" + name.lowercased() }
    let name: String
    let artist: String
    let playcount: Int
    let imageURL: String?
    let rank: Int?
}

struct TopTrack: Identifiable {
    var id: String { artist.lowercased() + "\u{1F}" + name.lowercased() }
    let name: String
    let artist: String
    let playcount: Int
    let imageURL: String?
    let rank: Int?
}

// MARK: - Stats Period

enum StatsPeriod: String, CaseIterable, Identifiable {
    case sevenDays = "7day"
    case oneMonth = "1month"
    case threeMonths = "3month"
    case sixMonths = "6month"
    case oneYear = "12month"
    case overall = "overall"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sevenDays: return "7 Days"
        case .oneMonth: return "1 Month"
        case .threeMonths: return "3 Months"
        case .sixMonths: return "6 Months"
        case .oneYear: return "1 Year"
        case .overall: return "All Time"
        }
    }
}

// MARK: - Inspector & Drill-Down Models

enum InspectorEntity: Identifiable, Equatable {
    case artist(name: String)
    case album(artist: String, album: String)
    
    var id: String {
        switch self {
        case .artist(let name): return "artist_\(name)"
        case .album(let artist, let album): return "album_\(artist)_\(album)"
        }
    }
}

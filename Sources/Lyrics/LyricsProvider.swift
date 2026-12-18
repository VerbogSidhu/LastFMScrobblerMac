import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct TrackInfo: Equatable, Hashable, Codable, Sendable {
    var persistentID: String
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval

    /// Identifies "this song" for per-song settings and track-change detection.
    var key: String { "\(title)|\(artist)|\(album)" }

    /// Stable file name for the on-disk cache (Swift's hashValue changes every launch).
    var cacheKey: String {
        let raw = "\(title.lowercased())|\(artist.lowercased())|\(album.lowercased())|\(Int(duration.rounded()))"
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in raw.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}

struct LyricsPayload: Codable, Sendable {
    var synced: String?
    var plain: String?
    var instrumental: Bool = false
    var source: String
    var fetchedAt: Date = Date()

    var isEmpty: Bool {
        !instrumental && (synced ?? "").isEmpty && (plain ?? "").isEmpty
    }
}

enum LookupResult: Sendable {
    case found(LyricsPayload)
    case notFound
    case failed
}

/// Response shape of lrclib.net /api/get and /api/search.
struct LRCLibTrack: Decodable, Sendable {
    let id: Int
    let trackName: String?
    let artistName: String?
    let albumName: String?
    let duration: Double?
    let instrumental: Bool?
    let plainLyrics: String?
    let syncedLyrics: String?

    var hasSynced: Bool { !(syncedLyrics ?? "").isEmpty }
    var hasLyrics: Bool { instrumental == true || hasSynced || !(plainLyrics ?? "").isEmpty }

    var payload: LyricsPayload {
        LyricsPayload(synced: syncedLyrics, plain: plainLyrics, instrumental: instrumental ?? false, source: "LRCLIB")
    }
}

enum LyricsError: Error {
    case badStatus(Int)
}

/// Finds lyrics: a local .lrc file first, then the cache, then LRCLIB (free, no API key).
actor LyricsProvider {
    static let userAgent = "LastFM-Lyrics/1.0 (personal macOS app)"

    private var memory: [String: LyricsPayload] = [:]
    private let cacheDir: URL
    private let localDirs: [URL]
    private let session: URLSession

    init(cacheDir: URL? = nil, localDirs: [URL]? = nil) {
        let fm = FileManager.default
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let dir = cacheDir ?? caches.appendingPathComponent("LyricsOverlay/lyrics", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        self.cacheDir = dir
        self.localDirs = localDirs ?? [fm.homeDirectoryForCurrentUser.appendingPathComponent("Music/Lyrics", isDirectory: true)]

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    func lyrics(for track: TrackInfo, forceRefresh: Bool = false) async -> LookupResult {
        if let local = localLyrics(for: track) {
            return .found(local)
        }

        let key = track.cacheKey
        if !forceRefresh {
            if let cached = memory[key] {
                return cached.isEmpty ? .notFound : .found(cached)
            }
            if let cached = readDisk(key) {
                // "Not found" answers expire after a day, in case someone adds the lyrics.
                let stale = cached.isEmpty && Date().timeIntervalSince(cached.fetchedAt) > 86_400
                if !stale {
                    memory[key] = cached
                    return cached.isEmpty ? .notFound : .found(cached)
                }
            }
        }

        do {
            LyricsLog.write("Looking up lyrics on LRCLIB: \(track.title) / \(track.artist) / \(track.album) / \(Int(track.duration))s")
            let payload = try await fetchRemote(track) ?? LyricsPayload(source: "LRCLIB")
            LyricsLog.write(payload.isEmpty ? "LRCLIB: no lyrics found" : "LRCLIB: found (\(payload.synced?.isEmpty == false ? "synced" : "plain or instrumental"))")
            memory[key] = payload
            writeDisk(payload, key: key)
            return payload.isEmpty ? .notFound : .found(payload)
        } catch {
            LyricsLog.write("LRCLIB request failed: \(error)")
            return .failed
        }
    }

    // MARK: - LRCLIB

    private func fetchRemote(_ track: TrackInfo) async throws -> LyricsPayload? {
        var items = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist),
        ]
        if !track.album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: track.album))
        }
        if track.duration >= 1 && track.duration <= 3600 {
            items.append(URLQueryItem(name: "duration", value: String(Int(track.duration.rounded()))))
        }

        // 1. Exact match (LRCLIB matches duration within 2 seconds).
        if let hit = try await get(items), hit.hasLyrics {
            return hit.payload
        }
        // 2. Same thing without the album, since deluxe editions and singles differ.
        if !track.album.isEmpty, let hit = try await get(items.filter { $0.name != "album_name" }), hit.hasLyrics {
            return hit.payload
        }
        // 3. Search with a cleaned-up title ("Song (feat. X) - 2011 Remaster" becomes "Song").
        let results = try await search(
            title: TitleCleaner.cleanTitle(track.title),
            artist: TitleCleaner.cleanArtist(track.artist)
        )
        return LyricsProvider.pickBest(results, duration: track.duration)?.payload
    }

    static func pickBest(_ results: [LRCLibTrack], duration: TimeInterval) -> LRCLibTrack? {
        var candidates = results.filter { $0.hasLyrics }
        if duration > 0 {
            candidates = candidates.filter { abs(($0.duration ?? 0) - duration) <= 3 }
        }
        return candidates.min { a, b in
            if a.hasSynced != b.hasSynced { return a.hasSynced }
            return abs((a.duration ?? 0) - duration) < abs((b.duration ?? 0) - duration)
        }
    }

    private func get(_ items: [URLQueryItem]) async throws -> LRCLibTrack? {
        let (data, status) = try await request(path: "/api/get", items: items)
        switch status {
        case 200: return try JSONDecoder().decode(LRCLibTrack.self, from: data)
        case 404: return nil
        default: throw LyricsError.badStatus(status)
        }
    }

    private func search(title: String, artist: String) async throws -> [LRCLibTrack] {
        let items = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
        ]
        let (data, status) = try await request(path: "/api/search", items: items)
        guard status == 200 else { throw LyricsError.badStatus(status) }
        return try JSONDecoder().decode([LRCLibTrack].self, from: data)
    }

    private func request(path: String, items: [URLQueryItem]) async throws -> (Data, Int) {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "lrclib.net"
        components.path = path
        components.queryItems = items
        // URLComponents leaves "+" alone, but servers read it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw LyricsError.badStatus(-1) }

        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        for attempt in 0..<2 {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            LyricsLog.write("HTTP \(status) \(path)")
            // LRCLIB answers 503 with Retry-After: 1 when it's busy.
            if status == 503 && attempt == 0 {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                continue
            }
            return (data, status)
        }
        return (Data(), 503)
    }

    // MARK: - Local .lrc files (~/Music/Lyrics/Artist - Title.lrc or Title.lrc)

    private func localLyrics(for track: TrackInfo) -> LyricsPayload? {
        let fm = FileManager.default
        let names = ["\(track.artist) - \(track.title).lrc", "\(track.title).lrc"].map(Self.safeFileName)
        for dir in localDirs where fm.fileExists(atPath: dir.path) {
            for name in names {
                let url = dir.appendingPathComponent(name)
                if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
                    return LyricsPayload(synced: text, plain: nil, source: "local file")
                }
            }
        }
        return nil
    }

    private static func safeFileName(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
    }

    // MARK: - Disk cache

    private func cacheURL(_ key: String) -> URL {
        cacheDir.appendingPathComponent("\(key).json")
    }

    private func readDisk(_ key: String) -> LyricsPayload? {
        guard let data = try? Data(contentsOf: cacheURL(key)) else { return nil }
        return try? JSONDecoder().decode(LyricsPayload.self, from: data)
    }

    private func writeDisk(_ payload: LyricsPayload, key: String) {
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: cacheURL(key), options: .atomic)
    }

    func clearCache() {
        memory.removeAll()
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "json" {
                try? fm.removeItem(at: file)
            }
        }
    }
}

enum TitleCleaner {
    private static let extras = "feat\\.?|ft\\.?|featuring|with|remaster(?:ed)?|mono|stereo|version|edit|deluxe|bonus|live|explicit|clean"

    static func cleanTitle(_ title: String) -> String {
        var t = title
        // "(feat. X)", "[2011 Remaster]", "(Radio Edit)"
        t = t.replacingOccurrences(
            of: "\\s*[\\(\\[][^\\)\\]]*\\b(?:\(extras))\\b[^\\)\\]]*[\\)\\]]",
            with: "", options: [.regularExpression, .caseInsensitive])
        // "Song - 2011 Remaster", "Song - Live at Wembley"
        t = t.replacingOccurrences(
            of: "\\s+-\\s+.*\\b(?:\(extras))\\b.*$",
            with: "", options: [.regularExpression, .caseInsensitive])
        t = t.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? title : t
    }

    static func cleanArtist(_ artist: String) -> String {
        let a = artist.replacingOccurrences(
            of: "\\s+(?:feat\\.?|ft\\.?|featuring)\\s+.*$",
            with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
        return a.isEmpty ? artist : a
    }
}

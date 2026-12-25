import Foundation

/// Fetches artist photos and album covers from the Deezer API (Last.fm no longer serves images to
/// the app). Found URLs are persisted to disk so Deezer isn't hit on every launch; `ArtworkResolver`
/// decides which lookups happen at all.
/// Uses an actor to prevent concurrent dictionary write crashes.
actor ArtistImageService {
    static let shared = ArtistImageService()
    
    private let session = URLSession.shared
    private var cache: [String: String] = [:]  // artist name -> Deezer image URL
    private let cacheFile: URL
    
    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        cacheFile = appSupport.appendingPathComponent("LastFM/artist_images.json")
        
        // Load persisted mappings
        if let data = try? Data(contentsOf: cacheFile),
           let mapped = try? JSONDecoder().decode([String: String].self, from: data) {
            cache = mapped
        }
    }
    
    /// Fetch a real artist image from Deezer. Returns the XL image URL.
    /// Results are cached in memory and persisted to disk.
    func fetchArtistImage(for artistName: String) async -> String? {
        // Check cache first
        if let cached = cache[artistName] {
            return cached
        }
        
        guard let encoded = artistName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.deezer.com/search/artist?q=\(encoded)") else {
            return nil
        }
        
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["data"] as? [[String: Any]],
                  let first = results.first(where: { ($0["name"] as? String)?.caseInsensitiveCompare(artistName) == .orderedSame }),
                  let pictureXL = first["picture_xl"] as? String,
                  !pictureXL.isEmpty else {
                return nil
            }
            
            cache[artistName] = pictureXL
            persistCache()
            return pictureXL
        } catch {
            print("[ArtistImageService] Failed to fetch image for \(artistName): \(error)")
            return nil
        }
    }

    /// Album and artist must both match. An ambiguous song-only lookup is not artwork evidence.
    func fetchAlbumCover(artist: String, album: String, track: String) async -> String? {
        let parts = [artist, album, track]
        let cacheKey = "cover-v3:" + ((try? JSONEncoder().encode(parts)).flatMap { String(data: $0, encoding: .utf8) } ?? "")
        if let cached = cache[cacheKey] { return cached }
        var components = URLComponents(string: "https://api.deezer.com/search")!
        components.queryItems = [URLQueryItem(name: "q", value: "\(artist) \(album.isEmpty ? track : Self.withoutReleaseSuffix(album))")]
        guard let url = components.url else { return nil }
        do {
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = json["data"] as? [[String: Any]],
                  let cover = Self.matchingCover(in: rows, artist: artist, album: album, track: track) else { return nil }
            try Task.checkCancellation()
            cache[cacheKey] = cover
            persistCache()
            return cover
        } catch { return nil }
    }

    nonisolated static func matchingCover(in rows: [[String: Any]], artist: String, album: String, track: String) -> String? {
        func normalized(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        guard !artist.isEmpty else { return nil }
        let wanted = normalized(album)
        let wantedRelease = normalized(withoutReleaseSuffix(album))
        let matches = rows.compactMap { row -> (cover: String, exact: Bool, title: String)? in
            guard let candidateArtist = (row["artist"] as? [String: Any])?["name"] as? String,
                  normalized(candidateArtist) == normalized(artist),
                  let candidate = row["album"] as? [String: Any] else { return nil }
            if !album.isEmpty {
                guard let title = candidate["title"] as? String, [wanted, wantedRelease].contains(normalized(title)) else { return nil }
            } else {
                guard let title = row["title"] as? String, normalized(title) == normalized(track) else { return nil }
            }
            let cover = (candidate["cover_xl"] as? String) ?? (candidate["cover_big"] as? String)
            guard let cover, !cover.isEmpty, URL(string: cover)?.scheme == "https" else { return nil }
            return (cover, normalized(candidate["title"] as? String ?? "") == wanted, normalized(row["title"] as? String ?? ""))
        }
        func only(_ rows: [(cover: String, exact: Bool, title: String)]) -> String? {
            let distinct = Set(rows.map(\.cover))
            return distinct.count == 1 ? distinct.first : nil
        }
        let exact = matches.filter(\.exact)
        let candidates = exact.isEmpty ? matches : exact
        // Same-named releases by one artist can have different covers; only the song tells them apart.
        return only(candidates) ?? only(candidates.filter { !track.isEmpty && $0.title == normalized(track) })
    }

    /// Apple Music names releases "Title - Single" or "Title - EP"; Deezer uses just "Title".
    nonisolated static func withoutReleaseSuffix(_ album: String) -> String {
        for suffix in [" - Single", " - EP"] where album.count > suffix.count && album.lowercased().hasSuffix(suffix.lowercased()) {
            return String(album.dropLast(suffix.count))
        }
        return album
    }

    /// Clear persisted cache.
    func clearCache() {
        cache.removeAll()
        try? FileManager.default.removeItem(at: cacheFile)
    }
    
    // MARK: - Private
    
    private func persistCache() {
        guard let data = try? JSONEncoder().encode(cache) else { return }
        try? FileManager.default.createDirectory(at: cacheFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheFile, options: .atomic)
    }
}

import Foundation

/// Finds missing artist photos and album covers for rows that are on screen.
///
/// Lists never wait for it. Every request is deduplicated (rows for the same album share one
/// lookup), at most `maxConcurrent` lookups run at once, and a lookup that found nothing is
/// remembered for a while (`missLifetime`) so scrolling never repeats it.
actor ArtworkResolver {
    enum Request: Hashable, Sendable {
        case artist(String)
        case album(artist: String, album: String, track: String)

        static func artistImage(_ name: String) -> Request { .artist(Self.key(name)) }

        /// Plays of one album share a request; a play without an album is looked up by its title.
        static func albumCover(artist: String, album: String, track: String) -> Request {
            let album = key(album)
            return .album(artist: key(artist), album: album, track: album.isEmpty ? key(track) : "")
        }

        private static func key(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    typealias Fetch = @Sendable (Request) async -> String?

    static let shared = ArtworkResolver()

    private let maxConcurrent: Int
    private let fetch: Fetch
    private var found: [Request: String] = [:]
    private var misses: [Request: Date] = [:]
    private let missLifetime: TimeInterval
    private let now: @Sendable () -> Date
    private var inFlight: [Request: Task<String?, Never>] = [:]
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(maxConcurrent: Int = 3, missLifetime: TimeInterval = 30 * 60, now: @escaping @Sendable () -> Date = { Date() }, fetch: Fetch? = nil) {
        self.maxConcurrent = max(1, maxConcurrent)
        self.missLifetime = missLifetime
        self.now = now
        self.fetch = fetch ?? { request in
            switch request {
            case .artist(let name):
                return await ArtistImageService.shared.fetchArtistImage(for: name)
            case .album(let artist, let album, let track):
                return await ArtistImageService.shared.fetchAlbumCover(artist: artist, album: album, track: track)
            }
        }
    }

    /// The image URL for a request, or nil when none is known. Safe to call from many rows at once.
    func url(for request: Request) async -> String? {
        if let known = found[request] { return known }
        if let missedAt = misses[request] {
            if now().timeIntervalSince(missedAt) < missLifetime { return nil }
            misses[request] = nil
        }
        if let pending = inFlight[request] { return await pending.value }
        // Unstructured on purpose: one row scrolling away must not cancel a lookup other rows share.
        let task = Task<String?, Never> { [self] in
            await acquire()
            let result = await fetch(request)
            release()
            return result
        }
        inFlight[request] = task
        let result = await task.value
        inFlight[request] = nil
        if let result, !result.isEmpty { found[request] = result } else { misses[request] = now() }
        return found[request]
    }

    private func acquire() async {
        if running < maxConcurrent { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }
}

import Foundation
import Testing
@testable import LastFM

private actor FetchLog {
    private(set) var requests: [ArtworkResolver.Request] = []
    private(set) var running = 0
    private(set) var peak = 0
    func begin(_ request: ArtworkResolver.Request) { requests.append(request); running += 1; peak = max(peak, running) }
    func end() { running -= 1 }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: TimeInterval) { lock.lock(); value = value.addingTimeInterval(seconds); lock.unlock() }
}

struct ArtworkResolverTests {
    @Test func rowsOfTheSameAlbumShareOneLookup() async {
        let log = FetchLog()
        let resolver = ArtworkResolver(maxConcurrent: 3, fetch: { request in
            await log.begin(request)
            try? await Task.sleep(nanoseconds: 30_000_000)
            await log.end()
            return "https://example.com/cover.jpg"
        })
        let requests = [
            ArtworkResolver.Request.albumCover(artist: "Band", album: "Record", track: "One"),
            .albumCover(artist: " band", album: "RECORD", track: "Two"),
            .albumCover(artist: "Band", album: "Record", track: "Three")
        ]
        let urls = await withTaskGroup(of: String?.self) { group in
            for request in requests { group.addTask { await resolver.url(for: request) } }
            var values: [String?] = []
            for await value in group { values.append(value) }
            return values
        }
        #expect(urls.allSatisfy { $0 == "https://example.com/cover.jpg" })
        #expect(await log.requests.count == 1)
        // Found results are cached: asking again never fetches.
        _ = await resolver.url(for: requests[0])
        #expect(await log.requests.count == 1)
    }

    @Test func concurrencyIsLimited() async {
        let log = FetchLog()
        let resolver = ArtworkResolver(maxConcurrent: 2, fetch: { request in
            await log.begin(request)
            try? await Task.sleep(nanoseconds: 20_000_000)
            await log.end()
            return "https://example.com/\(request.hashValue).jpg"
        })
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<10 { group.addTask { _ = await resolver.url(for: .artistImage("Artist \(index)")) } }
        }
        #expect(await log.requests.count == 10)
        #expect(await log.peak <= 2)
    }

    @Test func missesAreRememberedUntilTheyExpire() async {
        let log = FetchLog()
        let clock = Clock()
        let resolver = ArtworkResolver(maxConcurrent: 1, missLifetime: 600, now: { clock.now }, fetch: { request in
            await log.begin(request)
            await log.end()
            return nil
        })
        let request = ArtworkResolver.Request.artistImage("Nobody")
        for _ in 0..<5 { #expect(await resolver.url(for: request) == nil) }
        #expect(await log.requests.count == 1, "Scrolling back and forth must not repeat a failed lookup")
        clock.advance(601)
        #expect(await resolver.url(for: request) == nil)
        #expect(await log.requests.count == 2, "A miss is retried after a while, for instance once back online")
    }

    @Test func albumsWithoutATitleAreLookedUpByTrack() {
        #expect(ArtworkResolver.Request.albumCover(artist: "A", album: "", track: "Song")
                != ArtworkResolver.Request.albumCover(artist: "A", album: "", track: "Other"))
        #expect(ArtworkResolver.Request.albumCover(artist: "A", album: "X", track: "Song")
                == ArtworkResolver.Request.albumCover(artist: "A", album: "x", track: "Other"))
    }
}

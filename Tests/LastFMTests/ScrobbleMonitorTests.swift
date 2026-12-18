import Foundation
import Testing
@testable import LastFM

private struct MonitorFixtureDetector: MusicDetecting {
    let track: MusicTrackInfo
    var lastError: String? { nil }
    func getCurrentTrack() -> MusicTrackInfo? { track }
    func getArtwork(for track: MusicTrackInfo) -> String? { "file:///lastfm-fixture-cover.jpg" }
    func getSoundVolume() -> Int { 50 }
    func playPause() {}
    func nextTrack() {}
    func previousTrack() {}
    func setPlayerPosition(_ seconds: Double) {}
    func setSoundVolume(_ volume: Int) {}
}

/// All signed requests stay inside URLSession; no request can reach Last.fm.
private final class MonitorFixtureURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        let form = String(data: body, encoding: .utf8) ?? ""
        let json: String
        if form.contains("method=track.updateNowPlaying") {
            json = ##"{"nowplaying":{"ignoredMessage":{"code":"0","#text":""}}}"##
        } else if form.contains("method=track.scrobble") {
            json = ##"{"scrobbles":{"@attr":{"accepted":"1","ignored":"0"},"scrobble":{"ignoredMessage":{"code":"0","#text":""}}}}"##
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized)
@MainActor
struct ScrobbleMonitorTests {
    private func sample(_ position: Int, title: String = "First") -> MusicTrackInfo {
        MusicTrackInfo(name: title, artist: "Fixture Artist", album: "Fixture Album", duration: 120,
                       playerPosition: position, playerState: "playing", databaseID: 1)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition(), "The isolated monitor did not reach the expected state")
    }

    @Test(arguments: [false, true])
    func acceptedStatusBelongsOnlyToTheCurrentPlay(naturalRepeat: Bool) async throws {
        let domain = "LastFMMonitorTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: directory)
        }
        let credentials = CredentialStore(defaults: defaults, backend: CredentialsMemoryBackend())
        try credentials.saveCredentials(apiKey: "fixture", apiSecret: "fixture-secret")
        try credentials.saveSession(key: "fixture-session", username: "FixtureAccount")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MonitorFixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let service = ScrobbleService(session: session, credentialStore: credentials)
        let queue = OfflineScrobbleQueue(fileURL: directory.appendingPathComponent("pending.json"))
        let monitor = ScrobbleMonitor(detector: MonitorFixtureDetector(track: sample(0)),
                                      credentials: credentials, queue: queue, service: service, defaults: defaults)
        monitor.setup()
        monitor.startMonitoring()
        defer { monitor.stopMonitoring() }
        try await waitUntil { monitor.currentTrackName == "First" }
        let start = Date()
        for position in stride(from: 0, through: 65, by: 5) {
            monitor.processSample(sample(position), now: start.addingTimeInterval(Double(position)),
                                  uptime: 1_000 + Double(position))
        }
        try await waitUntil { monitor.hasCurrentTrackScrobbled }
        #expect(monitor.scrobbleProgress == 1)

        if naturalRepeat {
            monitor.processSample(sample(116), now: start.addingTimeInterval(70), uptime: 1_070)
            monitor.processSample(sample(1), now: start.addingTimeInterval(75), uptime: 1_075)
        } else {
            monitor.processSample(sample(0, title: "Second"), now: start.addingTimeInterval(70), uptime: 1_070)
        }
        #expect(!monitor.hasCurrentTrackScrobbled)
        #expect(!monitor.justScrobbled)
        #expect(monitor.scrobbleProgress == 0)
    }
}

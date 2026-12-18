import CryptoKit
import Foundation
import Testing
@testable import LastFM

private struct IdleDetector: MusicDetecting {
    var lastError: String? { nil }
    func getCurrentTrack() -> MusicTrackInfo? { nil }
    func getArtwork(for track: MusicTrackInfo) -> String? { nil }
    func getSoundVolume() -> Int { 50 }
    func playPause() {}
    func nextTrack() {}
    func previousTrack() {}
    func setPlayerPosition(_ seconds: Double) {}
    func setSoundVolume(_ volume: Int) {}
}

/// Records every Last.fm method that is requested; nothing leaves the process.
private final class RecordingURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var methods: [String] = []
    private static var scrobbleReply: (Int, String) = (200, acceptedBody)
    static let acceptedBody = ##"{"scrobbles":{"@attr":{"accepted":"1","ignored":"0"},"scrobble":{"ignoredMessage":{"code":"0","#text":""}}}}"##

    static func reset(scrobbleReply reply: (Int, String) = (200, acceptedBody)) {
        lock.withLock { methods = []; scrobbleReply = reply }
    }
    static var requestedMethods: [String] { lock.withLock { methods } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        let form = String(data: body, encoding: .utf8) ?? ""
        let method = form.split(separator: "&").first { $0.hasPrefix("method=") }.map { String($0.dropFirst(7)) } ?? "?"
        let reply: (Int, String) = Self.lock.withLock {
            Self.methods.append(method)
            return method == "track.scrobble" ? Self.scrobbleReply : (200, "{}")
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.0, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized)
@MainActor
struct OfflineIdentityTests {
    @MainActor private struct Fixture {
        let defaults: UserDefaults
        let domain: String
        let directory: URL
        let backend = CredentialsMemoryBackend()
        let credentials: CredentialStore
        let queue: OfflineScrobbleQueue
        let session: URLSession
        let monitor: ScrobbleMonitor

        init(trustedName: String? = "FixtureAccount", legacyName: String? = nil, sessionKey: String? = "fixture-session",
             items: [(String, String?)] = []) throws {
            domain = "LastFMIdentityTest-\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: domain)!
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            credentials = CredentialStore(defaults: defaults, backend: backend)
            try credentials.saveCredentials(apiKey: "fixture", apiSecret: "fixture-secret")
            if let sessionKey, let trustedName { try credentials.saveSession(key: sessionKey, username: trustedName) }
            else if let sessionKey { try backend.write(sessionKey, for: "sessionKey") }
            if let legacyName { defaults.set(legacyName, forKey: "lastfm_username") }
            queue = OfflineScrobbleQueue(fileURL: directory.appendingPathComponent("pending.json"))
            for (title, account) in items {
                try queue.enqueue(track: title, artist: "Artist", album: "Album", duration: 200, timestamp: 1_000, account: account)
            }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [RecordingURLProtocol.self]
            session = URLSession(configuration: configuration)
            monitor = ScrobbleMonitor(detector: IdleDetector(), credentials: credentials, queue: queue,
                                      service: ScrobbleService(session: session, credentialStore: credentials), defaults: defaults)
        }

        func cleanUp() {
            session.invalidateAndCancel()
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func fingerprint(_ key: String) -> String {
        "session:" + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition(), "The isolated monitor did not reach the expected state")
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(250)) }

    @Test func storedSessionFlushesWithoutAnyUserGetInfoRequest() async throws {
        RecordingURLProtocol.reset()
        let fixture = try Fixture(items: [("One", "FixtureAccount"), ("Two", "FixtureAccount")])
        defer { fixture.cleanUp() }
        fixture.monitor.setup()
        #expect(fixture.monitor.authStatus == .authenticated)
        try await waitUntil { fixture.queue.count == 0 }
        #expect(RecordingURLProtocol.requestedMethods == ["track.scrobble", "track.scrobble"])
    }

    @Test func playsParkedUnderTheSessionFingerprintAreReboundAndSent() async throws {
        RecordingURLProtocol.reset()
        let parked = Self.fingerprint("fixture-session")
        let fixture = try Fixture(items: [("Parked", parked), ("Legacy", nil)])
        defer { fixture.cleanUp() }
        fixture.monitor.setup()
        try await waitUntil { fixture.queue.count == 0 }
        #expect(Set(RecordingURLProtocol.requestedMethods) == ["track.scrobble"])
        #expect(RecordingURLProtocol.requestedMethods.count == 2)
    }

    @Test func parkedPlaysAreRenamedToTheAccountWhenDeliveryIsBackedOff() async throws {
        RecordingURLProtocol.reset(scrobbleReply: (500, "{}"))
        let fixture = try Fixture(items: [("Parked", Self.fingerprint("fixture-session")), ("Legacy", nil)])
        defer { fixture.cleanUp() }
        fixture.monitor.setup()
        try await waitUntil { !RecordingURLProtocol.requestedMethods.isEmpty }
        #expect(fixture.queue.items.map(\.account) == ["FixtureAccount", "FixtureAccount"])
        #expect(fixture.queue.count == 2)
    }

    @Test func playsOfAnotherAccountAreNeverSent() async throws {
        RecordingURLProtocol.reset()
        let fixture = try Fixture(items: [("Mine", "FixtureAccount"), ("Theirs", "OtherAccount"), ("OtherKey", Self.fingerprint("another-session"))])
        defer { fixture.cleanUp() }
        fixture.monitor.setup()
        try await waitUntil { fixture.queue.count == 2 }
        try await settle()
        #expect(RecordingURLProtocol.requestedMethods == ["track.scrobble"])
        #expect(Set(fixture.queue.items.map(\.track)) == ["Theirs", "OtherKey"])
    }

    @Test func sessionWithoutAnAccountNameSendsNothingAndAsksToReconnect() async throws {
        RecordingURLProtocol.reset()
        let fixture = try Fixture(trustedName: nil, items: [("Waiting", nil)])
        defer { fixture.cleanUp() }
        fixture.monitor.setup()
        try await settle()
        #expect(fixture.monitor.authStatus == .notAuthenticated)
        #expect(fixture.monitor.lastError?.contains("Reconnect") == true)
        #expect(RecordingURLProtocol.requestedMethods.isEmpty)
        #expect(fixture.queue.count == 1)
        #expect(fixture.queue.items.first?.account == nil)
    }

    @Test func unverifiedLegacyNameStaysScopedToTheSessionAndStillDelivers() async throws {
        RecordingURLProtocol.reset(scrobbleReply: (500, "{}"))
        let fixture = try Fixture(trustedName: nil, legacyName: "TypedByUser", items: [("Legacy", nil)])
        defer { fixture.cleanUp() }
        fixture.monitor.setup()
        #expect(fixture.monitor.authStatus == .authenticated)
        try await waitUntil { !RecordingURLProtocol.requestedMethods.isEmpty }
        // The typed name is never used as the queue's account scope.
        #expect(fixture.queue.items.first?.account == Self.fingerprint("fixture-session"))
    }

    @Test func unverifiedLegacyNameDeliversPlaysWithoutReconnecting() async throws {
        RecordingURLProtocol.reset()
        let fixture = try Fixture(trustedName: nil, legacyName: "TypedByUser", items: [("Legacy", nil)])
        defer { fixture.cleanUp() }
        fixture.monitor.setup()
        try await waitUntil { fixture.queue.count == 0 }
        #expect(RecordingURLProtocol.requestedMethods == ["track.scrobble"])
    }

    @Test func proRequiredKeepsTheQueuedPlayAndIsNotAnAuthenticationFailure() async throws {
        RecordingURLProtocol.reset(scrobbleReply: (403, #"{"error":33,"message":"Pro Required"}"#))
        let fixture = try Fixture(items: [("Kept", "FixtureAccount")])
        defer { fixture.cleanUp() }
        fixture.monitor.setup()
        try await waitUntil { fixture.monitor.lastError != nil }
        try await settle()
        #expect(fixture.queue.count == 1)
        #expect(fixture.monitor.authStatus == .authenticated)
        #expect(fixture.monitor.lastError?.contains("Pro subscribers") == true)
        #expect(RecordingURLProtocol.requestedMethods == ["track.scrobble"], "Backoff must prevent an immediate retry")
    }

    @Test func proRequiredErrorClassification() {
        let error = ScrobbleError.apiError(33, "Pro Required")
        #expect(error.isProRequired)
        #expect(!error.isAuthenticationError)
        #expect(error.isRetryable)
        #expect(error.errorDescription == "Last.fm now limits this feature to API keys owned by Pro subscribers.")
        #expect(!ScrobbleError.apiError(10, "Invalid API key").isProRequired)
        #expect(!ScrobbleError.apiError(10, "Invalid API key").isRetryable)
    }

    @Test func authenticatedUsernameIgnoresTheUntrustedLegacyPreference() throws {
        let domain = "LastFMProvenanceTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let backend = CredentialsMemoryBackend()
        let store = CredentialStore(defaults: defaults, backend: backend)
        defaults.set("Typed", forKey: "lastfm_username")
        #expect(store.authenticatedUsername == nil)
        try backend.write("session", for: "sessionKey")
        #expect(store.username == "Typed")
        #expect(store.authenticatedUsername == nil)
        try store.saveSession(key: "session", username: "FromLastFM")
        #expect(store.authenticatedUsername == "FromLastFM")
    }
}

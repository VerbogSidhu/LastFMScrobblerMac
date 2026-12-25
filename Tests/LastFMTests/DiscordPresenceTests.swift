import Foundation
import Testing
@testable import LastFM

@MainActor
private final class RecordingTransport: DiscordPresenceTransport {
    var updates: [DiscordPresence] = []
    var clears = 0
    var error: String?
    func update(_ presence: DiscordPresence, applicationID: UInt64, completion: @escaping @MainActor (String?) -> Void) {
        updates.append(presence)
        completion(error)
    }
    func clear() { clears += 1 }
    func runCallbacks() {}
}

private struct SilentDetector: MusicDetecting {
    var lastError: String? { "fixture: polling disabled" }
    func getCurrentTrack() -> MusicTrackInfo? { nil }
    func getArtwork(for track: MusicTrackInfo) -> String? { "file:///fixture.jpg" }
    func getSoundVolume() -> Int { 50 }
    func playPause() {}
    func nextTrack() {}
    func previousTrack() {}
    func setPlayerPosition(_ seconds: Double) {}
    func setSoundVolume(_ volume: Int) {}
}

@Suite(.serialized)
@MainActor
struct DiscordPresenceTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func presence(title: String = "Title", artist: String = "Artist", position: Int = 10, at date: Date? = nil) -> DiscordPresence? {
        DiscordPresence(title: title, artist: artist, position: position, duration: 200, sampledAt: date ?? now)
    }

    @Test func fieldsFitDiscordLimits() throws {
        #expect(DiscordPresence.text("  ") == nil)
        #expect(DiscordPresence.text("X")?.utf16.count == 2)
        #expect(DiscordPresence.text(String(repeating: "a", count: 128))?.count == 128)
        let long = try #require(DiscordPresence.text(String(repeating: "👩‍👩‍👧", count: 60)))
        #expect(long.utf16.count <= 128 && long.hasSuffix("…"))
        #expect(presence(title: "") == nil)
        #expect(presence(title: String(repeating: "é", count: 200))?.titleURL == nil)
        #expect(DiscordPresence.artwork("file:///cover.jpg") == nil)
        #expect(DiscordPresence.artwork("https://example.com/c.jpg") != nil)
    }

    @Test func timestampsComeFromThePositionAndIgnoreJitter() throws {
        let first = try #require(presence())
        #expect(first.start == now.addingTimeInterval(-10))
        #expect(first.end == now.addingTimeInterval(190))
        #expect(try #require(presence(position: 14, at: now.addingTimeInterval(5))).isShown(by: first))
        #expect(!(try #require(presence(position: 90, at: now.addingTimeInterval(5)))).isShown(by: first))
    }

    @Test func applicationIDMustBeASnowflake() {
        #expect(DiscordPresenceController.parseApplicationID(" 123456789012345678 ") == 123456789012345678)
        #expect(DiscordPresenceController.parseApplicationID("1234") == nil)
        #expect(DiscordPresenceController.parseApplicationID("12345678901234567x") == nil)
        #expect(DiscordPresenceController.parseApplicationID("99999999999999999999") == nil)
    }

    @Test func mirrorsPlaybackOnlyWhileEnabled() async throws {
        let domain = "LastFMDiscordTest-\(UUID().uuidString)"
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
        configuration.protocolClasses = [RefusingURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let monitor = ScrobbleMonitor(detector: SilentDetector(), credentials: credentials,
                                      queue: OfflineScrobbleQueue(fileURL: directory.appendingPathComponent("pending.json")),
                                      service: ScrobbleService(session: session, credentialStore: credentials), defaults: defaults)
        monitor.setup()
        monitor.startMonitoring()
        defer { monitor.stopMonitoring() }
        func play(_ position: Int, at offset: Double, state: String = "playing") {
            monitor.processSample(MusicTrackInfo(name: "First", artist: "Artist", album: "Album", duration: 200,
                                                 playerPosition: position, playerState: state, databaseID: 1),
                                  now: now.addingTimeInterval(offset), uptime: 100 + offset)
        }

        let transport = RecordingTransport()
        // A long delay keeps the subscription quiet, so each refresh() below is the only trigger.
        let discord = DiscordPresenceController(defaults: defaults, updateDelay: 3600, makeTransport: { transport },
                                                lookUpArtwork: { _, _, _ in "https://example.com/cover.jpg" })
        play(0, at: 0)
        discord.start(monitor: monitor)
        #expect(discord.status == .off && transport.updates.isEmpty)

        discord.setEnabled(true)
        #expect(discord.status == .needsApplicationID && transport.updates.isEmpty)

        discord.setApplicationID("123456789012345678")
        #expect(discord.status == .sent("First") && transport.updates.count == 1)

        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while transport.updates.count < 2, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(transport.updates.last?.artworkURL == "https://example.com/cover.jpg")

        play(5, at: 5); discord.refresh()
        #expect(transport.updates.count == 2, "Normal playback must not resend")

        play(5, at: 10, state: "paused"); discord.refresh()
        #expect(transport.clears == 1 && discord.status == .waiting)

        transport.error = "fixture failure"
        play(5, at: 600); discord.refresh()
        #expect(discord.status == .failed("fixture failure"))
        #expect(transport.updates.last?.start == now.addingTimeInterval(595))
        transport.error = nil
        discord.refresh()
        #expect(discord.status == .sent("First"), "A failed update is retried")

        // Discord may have restarted: the same card is sent again, without a shifted start time.
        let resending = DiscordPresenceController(defaults: defaults, updateDelay: 3600, resendInterval: 0,
                                                  makeTransport: { transport }, lookUpArtwork: { _, _, _ in nil })
        resending.start(monitor: monitor)
        let sent = transport.updates.count
        play(9, at: 605); resending.refresh()
        #expect(transport.updates.count == sent + 1)
        #expect(transport.updates.last?.start == now.addingTimeInterval(595))

        discord.setEnabled(false)
        #expect(transport.clears == 2 && discord.status == .off)
        let restored = DiscordPresenceController(defaults: defaults, makeTransport: { nil })
        #expect(restored.applicationID == "123456789012345678" && !restored.isEnabled)
    }
}

private final class RefusingURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

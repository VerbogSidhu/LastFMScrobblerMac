import Combine
import Foundation
import Testing
@testable import LastFM

private struct QuietDetector: MusicDetecting {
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

private final class OpenedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL] = []
    func add(_ url: URL) { lock.lock(); values.append(url); lock.unlock() }
    var all: [URL] { lock.lock(); defer { lock.unlock() }; return values }
}

/// Isolated defaults, credentials, queue and stats files: nothing here touches the real app data or Keychain.
@MainActor
private struct AppFixture {
    let state: AppState
    let stats: ScrobbleStatsManager
    let opened = OpenedURLs()
    let statsURL: URL
    private let directory: URL
    private let defaults: UserDefaults
    private let domain: String

    init(account: String = "Fixture Account") throws {
        domain = "LastFMAppStateTest-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: domain)!
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        statsURL = directory.appendingPathComponent("stats.json")
        let credentials = CredentialStore(defaults: defaults, backend: CredentialsMemoryBackend())
        try credentials.saveCredentials(apiKey: "fixture", apiSecret: "fixture-secret")
        try credentials.saveSession(key: "fixture-session", username: account)
        let monitor = ScrobbleMonitor(detector: QuietDetector(), credentials: credentials,
                                      queue: OfflineScrobbleQueue(fileURL: directory.appendingPathComponent("pending.json")),
                                      defaults: defaults)
        monitor.setup()
        stats = ScrobbleStatsManager(persistenceURL: statsURL)
        let opened = opened
        state = AppState(scrobbleMonitor: monitor, statsManager: stats,
                         profilePictures: ProfilePictureStore(directory: directory.appendingPathComponent("profile_pictures")),
                         openURL: { opened.add($0) })
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite(.serialized)
@MainActor
struct AppStateTests {
    @Test func recentTracksAndCountsFollowStoredPlays() throws {
        let fixture = try AppFixture(); defer { fixture.cleanUp() }
        let now = Date()
        #expect(fixture.state.recentTracks.isEmpty)
        fixture.stats.recordScrobble(track: "Older", artist: "A", album: "X", timestamp: now.addingTimeInterval(-120))
        fixture.stats.recordScrobble(track: "Newest", artist: "B", album: "", timestamp: now.addingTimeInterval(-10))
        #expect(fixture.state.recentTracks.map(\.name) == ["Newest", "Older"])
        #expect(fixture.state.recentTracks.allSatisfy { $0.recordID != nil && $0.playedAt != nil })
        #expect(fixture.state.menuBarTodayCount == 2)
        #expect(fixture.state.menuBarWeekCount == 2)
        #expect(fixture.state.menuBarMonthCount == 2)

        // Removing a stored play (history management) updates the list and the counts.
        let stored = try #require(fixture.stats.allRecords().first { $0.track == "Newest" })
        #expect(try fixture.stats.remove(id: stored.id))
        #expect(fixture.state.recentTracks.map(\.name) == ["Older"])
        #expect(fixture.state.menuBarTodayCount == 1)
        #expect(fixture.state.menuBarMonthCount == 1)
    }

    @Test func recentListIsLimitedToTheNewestFifty() throws {
        let fixture = try AppFixture(); defer { fixture.cleanUp() }
        let now = Date()
        for index in 0..<(AppState.recentLimit + 25) {
            fixture.stats.recordScrobble(track: "T\(index)", artist: "A", album: "", timestamp: now.addingTimeInterval(-Double(index) - 1))
        }
        #expect(fixture.state.recentTracks.count == AppState.recentLimit)
        #expect(fixture.state.recentTracks.first?.name == "T0")
        #expect(fixture.state.recentTracks.last?.name == "T\(AppState.recentLimit - 1)")
    }

    @Test func libraryTotalsCountEverythingBeyondTheRecentLimit() async throws {
        let fixture = try AppFixture(); defer { fixture.cleanUp() }
        let now = Date()
        for index in 0..<120 {
            fixture.stats.recordScrobble(track: "T\(index)", artist: "Artist \(index % 40)", album: "Album \(index % 30)",
                                         timestamp: now.addingTimeInterval(-Double(index) - 1))
        }
        await fixture.state.reloadLibraryTotals().value
        #expect(fixture.state.libraryTotals.plays == 120)
        #expect(fixture.state.libraryTotals.uniqueArtists == 40)
        #expect(fixture.state.libraryTotals.uniqueAlbums == 120, "Albums are keyed by title and artist")
        #expect(fixture.state.libraryTotals.uniqueTracks == 120)
        #expect(fixture.state.recentTracks.count == AppState.recentLimit)
    }

    @Test func removeRecentTrackHidesTheRowForTheSessionAndKeepsTheHistory() throws {
        let fixture = try AppFixture(account: "Some User"); defer { fixture.cleanUp() }
        let now = Date()
        for index in 0..<(AppState.recentLimit + 3) {
            fixture.stats.recordScrobble(track: "T\(index)", artist: "A", album: "", timestamp: now.addingTimeInterval(-Double(index) - 1))
        }
        let hidden = try #require(fixture.state.recentTracks.first)
        fixture.state.removeRecentTrack(id: hidden.id)
        #expect(!fixture.state.recentTracks.contains { $0.id == hidden.id })
        #expect(fixture.opened.all.map(\.absoluteString) == ["https://www.last.fm/user/Some%20User/library"])
        // Nothing is deleted locally, and the row stays hidden across refreshes and new plays.
        #expect(fixture.stats.allRecords().count == AppState.recentLimit + 3)
        #expect(ScrobbleStatsManager(persistenceURL: fixture.statsURL).allRecords().count == AppState.recentLimit + 3)
        fixture.stats.recordScrobble(track: "Fresh", artist: "A", album: "", timestamp: now)
        fixture.state.reloadLocalData()
        #expect(!fixture.state.recentTracks.contains { $0.id == hidden.id })
        #expect(fixture.state.recentTracks.count == AppState.recentLimit, "A hidden play is replaced by the next older one")
        #expect(fixture.state.recentTracks.first?.name == "Fresh")
    }

    @Test func refreshReloadsLocalDataAndOnlyShowsLoadingWhileItRuns() async throws {
        let fixture = try AppFixture(); defer { fixture.cleanUp() }
        #expect(!fixture.state.isLoading)
        fixture.stats.recordScrobble(track: "T", artist: "A", album: "", timestamp: Date().addingTimeInterval(-5))
        let generation = fixture.state.refreshGeneration
        fixture.state.loadAll()
        #expect(fixture.state.isLoading)
        #expect(fixture.state.refreshGeneration == generation + 1)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while fixture.state.isLoading, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!fixture.state.isLoading)
        #expect(fixture.state.libraryTotals.plays == 1)
    }

    @Test func theMinuteTickDoesNotPublishWhenNothingChanged() throws {
        let fixture = try AppFixture(); defer { fixture.cleanUp() }
        fixture.stats.recordScrobble(track: "T", artist: "A", album: "", timestamp: Date().addingTimeInterval(-5))
        var changes = 0
        let subscription = fixture.stats.objectWillChange.sink { changes += 1 }
        let revision = fixture.stats.revision
        fixture.stats.refreshCounts()
        fixture.stats.refreshCounts()
        #expect(changes == 0)
        #expect(fixture.stats.revision == revision)
        subscription.cancel()
    }

    @Test func statsSnapshotIsExactAndComputedFromAllPlays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let noon = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_792_843_200)).addingTimeInterval(12 * 3_600)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stats = ScrobbleStatsManager(persistenceURL: directory.appendingPathComponent("stats.json"))
        // A 45-day streak: more than any 30-day window could prove.
        for offset in 0..<45 {
            let day = calendar.date(byAdding: .day, value: -offset, to: noon)!
            stats.recordScrobble(track: "T\(offset)", artist: "Artist \(offset % 3)", album: "Album \(offset % 2)", timestamp: day)
        }
        let snapshot = stats.statsSnapshot(now: noon.addingTimeInterval(60), calendar: calendar)
        #expect(snapshot.streak == 45)
        #expect(snapshot.totals.plays == 45)
        #expect(snapshot.totals.uniqueArtists == 3)
        #expect(snapshot.lastSevenDays.count == 7)
        #expect(snapshot.lastSevenDays.last?.count == 1)
        #expect(snapshot.lastSevenDays.map(\.count).reduce(0, +) == 7)
        #expect(snapshot.timeOfDay.map(\.name) == ["Morning", "Afternoon", "Evening", "Night"])
        #expect(snapshot.timeOfDay[1].count == 30, "Noon plays of the last 30 calendar days")
        #expect(snapshot.timeOfDay.map(\.count).reduce(0, +) == 30)
        #expect(snapshot.topArtists.count == 3)
    }
}

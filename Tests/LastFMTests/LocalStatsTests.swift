import Foundation
import Testing
@testable import LastFM

@Suite(.serialized)
@MainActor
struct LocalStatsTests {
    private static let now = Date(timeIntervalSince1970: 1_792_843_200)
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func ago(days: Double = 0, hours: Double = 0) -> Date {
        Self.now.addingTimeInterval(-(days * 86_400 + hours * 3_600))
    }

    private func makeManager(_ body: (ScrobbleStatsManager, URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("stats.json")
        try body(ScrobbleStatsManager(persistenceURL: url), url)
    }

    @Test func recentRecordsAreNewestFirstWithAStableTieBreak() throws {
        try makeManager { manager, _ in
            manager.recordScrobble(track: "Middle", artist: "A", album: "", timestamp: ago(days: 2))
            manager.recordScrobble(track: "Newest", artist: "A", album: "", timestamp: ago(days: 1))
            manager.recordScrobble(track: "TieFirst", artist: "A", album: "", timestamp: ago(days: 5))
            manager.recordScrobble(track: "Oldest", artist: "A", album: "", timestamp: ago(days: 9))
            manager.recordScrobble(track: "TieSecond", artist: "A", album: "", timestamp: ago(days: 5))
            #expect(manager.recentRecords(limit: 10).map(\.track) == ["Newest", "Middle", "TieSecond", "TieFirst", "Oldest"])
            #expect(manager.recentRecords(limit: 2).map(\.track) == ["Newest", "Middle"])
            #expect(manager.recentRecords(limit: 0).isEmpty)
        }
    }

    @Test func removeWritesFirstPersistsAndRefreshesCounts() throws {
        try makeManager { manager, url in
            manager.recordScrobble(track: "Keep", artist: "A", album: "", timestamp: ago(hours: 1))
            manager.recordScrobble(track: "Drop", artist: "A", album: "", timestamp: ago(hours: 2))
            let revision = manager.revision
            #expect(manager.totalCount == 2)
            let victim = try #require(manager.allRecords().first { $0.track == "Drop" })
            #expect(try manager.remove(id: victim.id))
            #expect(manager.totalCount == 1)
            #expect(manager.revision > revision)
            #expect(ScrobbleStatsManager(persistenceURL: url).allRecords().map(\.track) == ["Keep"])
            let unchanged = manager.revision
            #expect(try !manager.remove(id: UUID()))
            #expect(manager.revision == unchanged)
        }
    }

    @Test func revisionChangesAfterRecordAndClear() throws {
        try makeManager { manager, _ in
            var seen = manager.revision
            manager.recordScrobble(track: "T", artist: "A", album: "")
            #expect(manager.revision > seen); seen = manager.revision
            try manager.clear()
            #expect(manager.revision > seen)
        }
    }

    @Test func failedWriteLeavesTheStoredPlayInPlace() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let nested = directory.appendingPathComponent("nested")
        let manager = ScrobbleStatsManager(persistenceURL: nested.appendingPathComponent("stats.json"))
        manager.recordScrobble(track: "Stay", artist: "A", album: "")
        let record = try #require(manager.allRecords().first)
        // Turning the folder into a file makes every write fail.
        try FileManager.default.removeItem(at: nested)
        try Data("blocker".utf8).write(to: nested)
        #expect(throws: (any Error).self) { try manager.remove(id: record.id) }
        #expect(manager.allRecords().map(\.id) == [record.id])
        #expect(manager.totalCount == 1)
    }

    @Test func corruptHistoryIsNeverOverwrittenByRecordOrRemove() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("stats.json")
        let corrupt = Data("{ definitely not json".utf8)
        try corrupt.write(to: url)
        let manager = ScrobbleStatsManager(persistenceURL: url)
        let revision = manager.revision
        manager.recordScrobble(track: "New", artist: "A", album: "")
        #expect(throws: (any Error).self) { try manager.remove(id: UUID()) }
        #expect(try Data(contentsOf: url) == corrupt)
        #expect(manager.allRecords().isEmpty)
        #expect(manager.revision == revision)
        // clear() is still the explicit way out.
        try manager.clear()
        manager.recordScrobble(track: "Fresh", artist: "A", album: "")
        #expect(ScrobbleStatsManager(persistenceURL: url).allRecords().map(\.track) == ["Fresh"])
    }

    @Test func topListsUseRollingWindowsAndCaseInsensitiveNames() throws {
        try makeManager { manager, _ in
            manager.recordScrobble(track: "Song", artist: "Band", album: "Record", timestamp: ago(days: 1))
            manager.recordScrobble(track: "song", artist: "BAND", album: "record", timestamp: ago(days: 2))
            manager.recordScrobble(track: "Other", artist: "Band", album: "Record", timestamp: ago(days: 20))
            manager.recordScrobble(track: "Old", artist: "Elder", album: "Past", timestamp: ago(days: 200))
            manager.recordScrobble(track: "Loose", artist: "Elder", album: "", timestamp: ago(days: 3))
            let week = manager.topArtists(for: .sevenDays, limit: 10, now: Self.now, calendar: Self.calendar)
            #expect(week.map(\.name.localizedLowercase) == ["band", "elder"])
            #expect(week.map(\.playcount) == [2, 1])
            #expect(week.map(\.rank) == [1, 2])
            #expect(week.allSatisfy { $0.imageURL == nil })
            #expect(manager.topArtists(for: .oneMonth, limit: 1, now: Self.now, calendar: Self.calendar).first?.playcount == 3)
            #expect(manager.topArtists(for: .threeMonths, limit: 10, now: Self.now, calendar: Self.calendar).map(\.playcount) == [3, 1])
            #expect(manager.topArtists(for: .sixMonths, limit: 10, now: Self.now, calendar: Self.calendar).map(\.playcount) == [3, 1])
            #expect(manager.topArtists(for: .oneYear, limit: 10, now: Self.now, calendar: Self.calendar).map(\.playcount) == [3, 2])
            #expect(manager.topArtists(for: .overall, limit: 10, now: Self.now, calendar: Self.calendar).map(\.playcount) == [3, 2])
            let albums = manager.topAlbums(for: .overall, limit: 10, now: Self.now, calendar: Self.calendar)
            #expect(albums.map(\.playcount) == [3, 1], "Empty albums are skipped; albums are keyed by name and artist")
            #expect(albums.first?.rank == 1)
            let tracks = manager.topTracks(for: .oneMonth, limit: 10, now: Self.now, calendar: Self.calendar)
            #expect(tracks.map(\.playcount) == [2, 1, 1])
            #expect(tracks.map(\.name.localizedLowercase).prefix(1) == ["song"])
            #expect(manager.topTracks(for: .overall, limit: 2, now: Self.now, calendar: Self.calendar).count == 2)
        }
    }

    @Test func sameAlbumTitleByDifferentArtistsStaysSeparate() throws {
        try makeManager { manager, _ in
            manager.recordScrobble(track: "A", artist: "One", album: "Greatest Hits", timestamp: ago(days: 1))
            manager.recordScrobble(track: "B", artist: "Two", album: "Greatest Hits", timestamp: ago(days: 1))
            let albums = manager.topAlbums(for: .overall, limit: 10, now: Self.now, calendar: Self.calendar)
            #expect(albums.map(\.artist) == ["One", "Two"])
            #expect(manager.libraryTotals().uniqueAlbums == 2)
        }
    }

    @Test func libraryTotalsCountDistinctItems() throws {
        try makeManager { manager, _ in
            #expect(manager.libraryTotals() == LibraryTotals(plays: 0, uniqueArtists: 0, uniqueAlbums: 0, uniqueTracks: 0, earliest: nil))
            manager.recordScrobble(track: "One", artist: "A", album: "X", timestamp: ago(days: 4))
            manager.recordScrobble(track: "one", artist: "a", album: "x", timestamp: ago(days: 3))
            manager.recordScrobble(track: "Two", artist: "A", album: "X", timestamp: ago(days: 9))
            manager.recordScrobble(track: "Three", artist: "B", album: "", timestamp: ago(days: 1))
            let totals = manager.libraryTotals()
            #expect(totals.plays == 4)
            #expect(totals.uniqueArtists == 2)
            #expect(totals.uniqueAlbums == 1)
            #expect(totals.uniqueTracks == 3)
            #expect(totals.earliest == ago(days: 9))
        }
    }

    @Test func artistAndAlbumDetails() throws {
        try makeManager { manager, _ in
            for index in 0..<12 {
                manager.recordScrobble(track: "Track \(index)", artist: "Band", album: index < 6 ? "First" : "Second", timestamp: ago(days: Double(40 - index)))
            }
            manager.recordScrobble(track: "Track 0", artist: "band", album: "first", timestamp: ago(days: 1))
            manager.recordScrobble(track: "Track 0", artist: "Band", album: "Second", timestamp: ago(days: 2))
            manager.recordScrobble(track: "Unrelated", artist: "Other", album: "First", timestamp: ago(days: 1))
            let artist = manager.artistDetail(name: "BAND")
            #expect(artist.playcount == 14)
            #expect(artist.firstPlayed == ago(days: 40))
            #expect(artist.lastPlayed == ago(days: 1))
            #expect(artist.topTracks.count == 10)
            #expect(artist.topTracks.first?.name == "Track 0")
            #expect(artist.topTracks.first?.playcount == 3)
            #expect(artist.topAlbums.map(\.name.localizedLowercase) == ["first", "second"], "Ties sort by name")
            #expect(artist.topAlbums.map(\.playcount) == [7, 7])
            let album = manager.albumDetail(artist: "band", album: "FIRST")
            #expect(album.playcount == 7)
            #expect(album.tracks.count == 6)
            #expect(album.tracks.first == LocalAlbumTrack(name: "Track 0", playcount: 2))
            #expect(album.firstPlayed == ago(days: 40))
            let missing = manager.artistDetail(name: "Nobody")
            #expect(missing.playcount == 0 && missing.firstPlayed == nil && missing.topTracks.isEmpty)
            #expect(manager.albumDetail(artist: "Band", album: "Nothing").tracks.isEmpty)
        }
    }

    @Test func streakCountsBackFromTodayOrYesterday() throws {
        let noon = Self.calendar.startOfDay(for: Self.now).addingTimeInterval(12 * 3_600)
        func day(_ offset: Int) -> Date { Self.calendar.date(byAdding: .day, value: -offset, to: noon)! }
        try makeManager { manager, _ in
            #expect(manager.listeningStreak(now: noon, calendar: Self.calendar) == 0)
            for offset in [1, 2, 3, 5] { manager.recordScrobble(track: "T", artist: "A", album: "", timestamp: day(offset)) }
            #expect(manager.listeningStreak(now: noon, calendar: Self.calendar) == 3, "Yesterday keeps the streak alive")
            manager.recordScrobble(track: "T", artist: "A", album: "", timestamp: day(0))
            #expect(manager.listeningStreak(now: noon, calendar: Self.calendar) == 4)
        }
        try makeManager { manager, _ in
            manager.recordScrobble(track: "T", artist: "A", album: "", timestamp: day(2))
            #expect(manager.listeningStreak(now: noon, calendar: Self.calendar) == 0)
        }
    }

    @Test func localReportBuildsFromStoredRecords() async throws {
        let records = [
            ScrobbleRecord(track: "One", artist: "A", album: "X", timestamp: ago(days: 1)),
            ScrobbleRecord(track: "One", artist: "A", album: "X", timestamp: ago(days: 2)),
            ScrobbleRecord(track: "Two", artist: "B", album: "", timestamp: ago(days: 3)),
            ScrobbleRecord(track: "Ancient", artist: "C", album: "Z", timestamp: ago(days: 400)),
            ScrobbleRecord(track: "Future", artist: "C", album: "Z", timestamp: Self.now.addingTimeInterval(3_600))
        ]
        let all = try await ListeningReport.generate(records: records, period: .allTime, now: Self.now, calendar: Self.calendar)
        #expect(all.totalScrobbles == 4)
        #expect(all.uniqueArtists == 3)
        #expect(all.uniqueAlbums == 2)
        #expect(all.uniqueTracks == 3)
        #expect(all.topTracks.first?.count == 2)
        #expect(all.scrobblesPerDay.reduce(0) { $0 + $1.count } == 4)
        let quarter = try await ListeningReport.generate(records: records, period: .threeMonths, now: Self.now, calendar: Self.calendar)
        #expect(quarter.totalScrobbles == 3)
        #expect(quarter.scrobblesPerDay.reduce(0) { $0 + $1.count } == 3)
        let empty = try await ListeningReport.generate(records: [], period: .week, now: Self.now, calendar: Self.calendar)
        #expect(empty.totalScrobbles == 0)
    }

    @Test func recentTrackBridgeKeepsAStableIdentity() {
        let record = ScrobbleRecord(track: "T", artist: "A", album: "X", timestamp: Date(timeIntervalSince1970: 1_700_000_123.9))
        let first = RecentTrack(record: record), second = RecentTrack(record: record)
        #expect(first.id == record.id && first.id == second.id)
        #expect(first.recordID == record.id)
        #expect(first.date == "1700000123")
        #expect(!first.nowPlaying && first.imageURL == nil)
        let remote = RecentTrack(name: "N", artist: "A", album: "", imageURL: nil, date: nil, nowPlaying: false)
        #expect(remote.recordID == nil)
        #expect(remote.id != RecentTrack(name: "N", artist: "A", album: "", imageURL: nil, date: nil, nowPlaying: false).id)
    }
}

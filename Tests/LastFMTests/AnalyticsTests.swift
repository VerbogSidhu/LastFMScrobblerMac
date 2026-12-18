import Foundation
import Testing
@testable import LastFM

struct AnalyticsTests {
    private static let now = Date(timeIntervalSince1970: 1_792_843_200)
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// 600 plays in the last ten minutes: 60 different tracks, albums and artists, ten plays each.
    private static func fixtureRecords() -> [ScrobbleRecord] {
        (0..<600).map { index in
            ScrobbleRecord(track: "Track \(index % 60)", artist: "Artist \(index % 60)", album: "Album \(index % 60)",
                           timestamp: now.addingTimeInterval(-10 - Double(index)))
        }
    }

    @Test func testReportCountsAllPlaysAndUniqueItemsBeyondTopFifty() async throws {
        let report = try await ListeningReport.generate(records: Self.fixtureRecords(), period: .week, now: Self.now, calendar: Self.calendar)
        #expect(report.totalScrobbles == 600)
        #expect(report.uniqueArtists == 60)
        #expect(report.uniqueAlbums == 60)
        #expect(report.uniqueTracks == 60)
        #expect(report.topArtists.count == 10, "Only the lists are previews; the totals above are complete")
        #expect(report.scrobblesPerDay.reduce(0) { $0 + $1.count } == 600)
    }

    @Test func testTodayDoesNotTruncateHistory() async throws {
        let report = try await ListeningReport.generate(records: Self.fixtureRecords(), period: .day, now: Self.now, calendar: Self.calendar)
        #expect(report.totalScrobbles == 600)
        #expect(report.chartUnit == .hour)
        #expect(report.scrobblesPerDay.reduce(0) { $0 + $1.count } == 600)
    }

    @Test func testReportCountsUseTheSameNormalizationAsTheStatsQueries() throws {
        let tracks = [
            RecentTrack(name: "Song", artist: "Band", album: "Record", imageURL: nil, date: "1792843000", nowPlaying: false),
            RecentTrack(name: "song ", artist: "BAND", album: "record", imageURL: nil, date: "1792843100", nowPlaying: false),
            RecentTrack(name: "Other", artist: " band", album: "", imageURL: nil, date: "1792843050", nowPlaying: false)
        ]
        let report = try ListeningReport.build(tracks: tracks, period: .day, range: TimePeriod.day.dateRange(endingAt: Self.now, calendar: Self.calendar), calendar: Self.calendar)
        #expect(report.totalScrobbles == 3)
        #expect(report.uniqueArtists == 1)
        #expect(report.topArtists.first?.count == 3)
        #expect(report.uniqueAlbums == 1, "Plays without an album do not count as an album")
        #expect(report.uniqueTracks == 2)
        #expect(report.topTracks.first?.count == 2)
        #expect(report.topTracks.first?.name == "song ", "The most recently played spelling is shown")
    }

    @Test func testThisMonthStartsAtCurrentCalendarMonth() {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: TimePeriod.month.startDate)
        let today = Calendar.current.dateComponents([.year, .month], from: Date())
        #expect(components.year == today.year)
        #expect(components.month == today.month)
        #expect(components.day == 1)
    }

    @Test func testThisYearStartsAtJanuaryFirst() {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: TimePeriod.year.startDate)
        #expect(components.month == 1)
        #expect(components.day == 1)
    }

    @Test func periodBoundariesIncludeTheirFirstSecondAndExcludeThePrecedingOne() async throws {
        let start = TimePeriod.month.dateRange(endingAt: Self.now, calendar: Self.calendar).start
        let records = [
            ScrobbleRecord(track: "Before", artist: "A", album: "", timestamp: start.addingTimeInterval(-1)),
            ScrobbleRecord(track: "First", artist: "A", album: "", timestamp: start),
            ScrobbleRecord(track: "Last", artist: "A", album: "", timestamp: Self.now),
            ScrobbleRecord(track: "After", artist: "A", album: "", timestamp: Self.now.addingTimeInterval(1))
        ]
        let report = try await ListeningReport.generate(records: records, period: .month, now: Self.now, calendar: Self.calendar)
        #expect(report.totalScrobbles == 2)
        #expect(Set(report.topTracks.map(\.name)) == ["First", "Last"])
    }

    @Test func allTimeChartHasBoundedBucketsAndUsesEarliestActualPlay() throws {
        let start = Date(timeIntervalSince1970: 946_728_000)
        let track = RecentTrack(name: "Track", artist: "Artist", album: "Album", imageURL: nil, date: String(Int(start.timeIntervalSince1970)), nowPlaying: false)
        let report = try ListeningReport.build(tracks: [track], period: .allTime, range: DateInterval(start: Date(timeIntervalSince1970: 0), end: Self.now))
        #expect(report.scrobblesPerDay.count <= 366)
        #expect(report.totalScrobbles == 1)
        #expect(report.scrobblesPerDay.reduce(0) { $0 + $1.count } == 1)
        #expect(Calendar.current.component(.year, from: report.range.start) == 2000)
    }

    @Test func websiteLinksEscapeEveryCharacterThatCouldChangeTheirMeaning() {
        #expect(LastFMLinks.artist("AC/DC")?.absoluteString == "https://www.last.fm/music/AC%2FDC")
        #expect(LastFMLinks.artist("Simon & Garfunkel")?.absoluteString == "https://www.last.fm/music/Simon%20%26%20Garfunkel")
        #expect(LastFMLinks.album(artist: "A+B", album: "100% #1?")?.absoluteString == "https://www.last.fm/music/A%2BB/100%25%20%231%3F")
        #expect(LastFMLinks.track(artist: "Beyoncé", track: "A/B")?.absoluteString == "https://www.last.fm/music/Beyonc%C3%A9/_/A%2FB")
        #expect(LastFMLinks.library(username: "some user")?.absoluteString == "https://www.last.fm/user/some%20user/library")
        #expect(LastFMLinks.library(username: "") == nil)
        #expect(AppleMusicLinks.search("Tom & Jerry+")?.absoluteString == "music://music.apple.com/search?term=Tom%20%26%20Jerry%2B")
    }
}

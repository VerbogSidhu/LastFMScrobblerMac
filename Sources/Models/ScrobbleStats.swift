import Foundation
import Combine

struct ScrobbleRecord: Codable, Identifiable {
    let id: UUID
    let track: String
    let artist: String
    let album: String
    let timestamp: Date

    init(track: String, artist: String, album: String, timestamp: Date = Date()) {
        id = UUID()
        self.track = track
        self.artist = artist
        self.album = album
        self.timestamp = timestamp
    }
}

/// Serializes records and disk changes together so clearing cannot resurrect a stale snapshot.
final class ScrobbleStatsManager: ObservableObject {
    @Published private(set) var todayCount = 0
    @Published private(set) var weekCount = 0
    @Published private(set) var monthCount = 0
    @Published private(set) var totalCount = 0
    @Published private(set) var persistenceError: String?
    /// Increases (always on the main thread) after every change to the stored plays, so views
    /// can reload local queries with `.onChange(of: stats.revision)`.
    @Published private(set) var revision = 0

    private var storedRecords: [ScrobbleRecord] = []
    private var loadFailure: Error?
    private let storageQueue = DispatchQueue(label: "com.verbog.lastfm.statistics")
    private let persistenceURL: URL

    init(persistenceURL: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.persistenceURL = persistenceURL ?? support.appendingPathComponent("LastFM/scrobble_stats.json")
        storageQueue.sync {
            do {
                if FileManager.default.fileExists(atPath: self.persistenceURL.path) {
                    storedRecords = try JSONDecoder().decode([ScrobbleRecord].self, from: Data(contentsOf: self.persistenceURL))
                }
            } catch {
                loadFailure = error
                publishError(error)
            }
        }
        publishCounts(changed: false)
    }

    func recordScrobble(track: String, artist: String, album: String, timestamp: Date = Date()) {
        let appended: Bool = storageQueue.sync {
            guard loadFailure == nil else { publishError(loadFailure); return false }
            storedRecords.append(ScrobbleRecord(track: track, artist: artist, album: album, timestamp: timestamp))
            do { try persistLocked(); publishError(nil) }
            catch { publishError(error) }
            return true
        }
        publishCounts(changed: appended)
    }

    /// Removes one stored play. The file is rewritten first, so a failed write leaves memory and
    /// disk unchanged; a history that failed to load is never overwritten. Returns false if the ID is unknown.
    @discardableResult
    func remove(id: UUID) throws -> Bool {
        let removed: Bool = try storageQueue.sync {
            if let loadFailure { throw loadFailure }
            guard storedRecords.contains(where: { $0.id == id }) else { return false }
            let updated = storedRecords.filter { $0.id != id }
            try writeLocked(updated)
            storedRecords = updated
            publishError(nil)
            return true
        }
        if removed { publishCounts(changed: true) }
        return removed
    }

    func clear() throws {
        try storageQueue.sync {
            // Write the empty state first: a failed clear leaves the existing history intact.
            try writeLocked([])
            storedRecords.removeAll()
            loadFailure = nil
            publishError(nil)
        }
        publishCounts(changed: true)
    }

    func export(to destination: URL) throws {
        try storageQueue.sync {
            let data = try JSONEncoder().encode(storedRecords)
            try data.write(to: destination, options: .atomic)
        }
    }

    func records(in period: TimePeriod) -> [ScrobbleRecord] {
        let range = period.dateRange()
        return storageQueue.sync { storedRecords.filter { $0.timestamp >= range.start && $0.timestamp <= range.end } }
    }

    func topArtists(in period: TimePeriod, limit: Int = 10) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for record in records(in: period) { counts[record.artist, default: 0] += 1 }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit).map { (name: $0.key, count: $0.value) }
    }

    private struct MediaKey: Hashable { let name: String; let artist: String }

    private func topMedia(in period: TimePeriod, limit: Int, album: Bool) -> [(name: String, artist: String, count: Int)] {
        var counts: [MediaKey: Int] = [:]
        for record in records(in: period) {
            let name = album ? record.album : record.track
            if !name.isEmpty { counts[MediaKey(name: name, artist: record.artist), default: 0] += 1 }
        }
        return counts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return (lhs.key.name, lhs.key.artist) < (rhs.key.name, rhs.key.artist)
        }.prefix(limit).map { (name: $0.key.name, artist: $0.key.artist, count: $0.value) }
    }

    func topAlbums(in period: TimePeriod, limit: Int = 10) -> [(name: String, artist: String, count: Int)] {
        topMedia(in: period, limit: limit, album: true)
    }

    func topTracks(in period: TimePeriod, limit: Int = 10) -> [(name: String, artist: String, count: Int)] {
        topMedia(in: period, limit: limit, album: false)
    }

    func scrobblesPerDay(in period: TimePeriod) -> [(date: Date, count: Int)] {
        var counts: [Date: Int] = [:]
        for record in records(in: period) { counts[Calendar.current.startOfDay(for: record.timestamp), default: 0] += 1 }
        return counts.sorted { $0.key < $1.key }.map { (date: $0.key, count: $0.value) }
    }

    private func persistLocked() throws { try writeLocked(storedRecords) }

    private func writeLocked(_ records: [ScrobbleRecord]) throws {
        try FileManager.default.createDirectory(at: persistenceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: persistenceURL, options: .atomic)
    }

    private func publishError(_ error: Error?) {
        DispatchQueue.main.async { self.persistenceError = error?.localizedDescription }
    }

    /// Recomputes today/week/month, e.g. when midnight has passed without any new play.
    func refreshCounts() { publishCounts(changed: false) }

    private func publishCounts(changed: Bool) {
        // Re-read on the main queue, rather than publishing a stale pre-clear snapshot later.
        let update = {
            let records = self.storageQueue.sync { self.storedRecords }
            let now = Date()
            let today = TimePeriod.day.dateRange(endingAt: now)
            let week = TimePeriod.week.dateRange(endingAt: now)
            let month = TimePeriod.month.dateRange(endingAt: now)
            // Assign only real changes, so the one-minute tick does not redraw anything.
            let counts = (records.filter { $0.timestamp >= today.start && $0.timestamp <= now }.count,
                          records.filter { $0.timestamp >= week.start && $0.timestamp <= now }.count,
                          records.filter { $0.timestamp >= month.start && $0.timestamp <= now }.count,
                          records.count)
            if self.todayCount != counts.0 { self.todayCount = counts.0 }
            if self.weekCount != counts.1 { self.weekCount = counts.1 }
            if self.monthCount != counts.2 { self.monthCount = counts.2 }
            if self.totalCount != counts.3 { self.totalCount = counts.3 }
            if changed { self.revision &+= 1 }
        }
        if Thread.isMainThread { update() }
        else { DispatchQueue.main.async(execute: update) }
    }
}

// All state is guarded by `storageQueue`; published values change on the main thread only.
extension ScrobbleStatsManager: @unchecked Sendable {}

enum TimePeriod: String, CaseIterable, Identifiable {
    case day = "Today"
    case week = "This Week"
    case month = "This Month"
    case threeMonths = "3 Months"
    case year = "This Year"
    case allTime = "All Time"

    var id: String { rawValue }

    /// Calendar-labelled reports never use the top-list API's different rolling periods.
    func dateRange(endingAt now: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        let start: Date
        switch self {
        case .day: start = calendar.startOfDay(for: now)
        case .week: start = calendar.dateInterval(of: .weekOfYear, for: now)!.start
        case .month: start = calendar.dateInterval(of: .month, for: now)!.start
        case .threeMonths: start = calendar.date(byAdding: .month, value: -3, to: calendar.startOfDay(for: now))!
        case .year: start = calendar.dateInterval(of: .year, for: now)!.start
        case .allTime: start = Date(timeIntervalSince1970: 0)
        }
        return DateInterval(start: min(start, now), end: now)
    }

    var startDate: Date { dateRange().start }
}

// MARK: - Local library queries (the only data source once Last.fm's read API is Pro-only)

struct LibraryTotals: Equatable {
    let plays: Int
    let uniqueArtists: Int
    let uniqueAlbums: Int
    let uniqueTracks: Int
    let earliest: Date?
}

struct LocalAlbumTrack: Identifiable, Equatable {
    var id: String { name.lowercased() }
    let name: String
    let playcount: Int
}

struct LocalArtistDetail {
    let name: String
    let playcount: Int
    let firstPlayed: Date?
    let lastPlayed: Date?
    /// At most ten, most played first.
    let topTracks: [TopTrack]
    let topAlbums: [TopAlbum]
}

struct LocalAlbumDetail {
    let name: String
    let artist: String
    let playcount: Int
    let firstPlayed: Date?
    let lastPlayed: Date?
    /// Every played track of the album, most played first.
    let tracks: [LocalAlbumTrack]
}

extension ScrobbleStatsManager {
    private typealias Indexed = (index: Int, record: ScrobbleRecord)

    private struct Tally {
        var name: String
        var artist: String
        var count: Int
        var latest: (date: Date, index: Int)
        let sortName: String
        let sortArtist: String
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Equal timestamps (offline plays can arrive out of order) fall back to insertion order.
    private static func isNewer(_ lhs: Indexed, _ rhs: Indexed) -> Bool {
        lhs.record.timestamp != rhs.record.timestamp ? lhs.record.timestamp > rhs.record.timestamp : lhs.index > rhs.index
    }

    private func indexedSnapshot() -> [Indexed] {
        let snapshot = storageQueue.sync { storedRecords }
        return snapshot.enumerated().map { (index: $0.offset, record: $0.element) }
    }

    /// A copy of every stored play, in storage order (for off-main-actor work such as reports).
    func allRecords() -> [ScrobbleRecord] { storageQueue.sync { storedRecords } }

    /// Newest first by `timestamp`; ties keep the later-stored play first.
    func recentRecords(limit: Int) -> [ScrobbleRecord] {
        guard limit > 0 else { return [] }
        return indexedSnapshot().sorted(by: Self.isNewer).prefix(limit).map(\.record)
    }

    /// Rolling windows like Last.fm's own: 7 days, 1/3/6/12 months back from `now`; overall has no start.
    static func window(for period: StatsPeriod, now: Date, calendar: Calendar = .current) -> DateInterval {
        let start: Date
        switch period {
        case .sevenDays: start = calendar.date(byAdding: .day, value: -7, to: now)!
        case .oneMonth: start = calendar.date(byAdding: .month, value: -1, to: now)!
        case .threeMonths: start = calendar.date(byAdding: .month, value: -3, to: now)!
        case .sixMonths: start = calendar.date(byAdding: .month, value: -6, to: now)!
        case .oneYear: start = calendar.date(byAdding: .month, value: -12, to: now)!
        case .overall: start = Date(timeIntervalSince1970: 0)
        }
        return DateInterval(start: min(start, now), end: now)
    }

    private func windowed(_ period: StatsPeriod, now: Date, calendar: Calendar) -> [Indexed] {
        let all = indexedSnapshot()
        guard period != .overall else { return all }
        let range = Self.window(for: period, now: now, calendar: calendar)
        return all.filter { $0.record.timestamp >= range.start && $0.record.timestamp <= range.end }
    }

    /// Counts by case-insensitive name+artist; the spelling shown is the most recently played one.
    private func tally(_ records: [Indexed], name: (ScrobbleRecord) -> String, artist: (ScrobbleRecord) -> String) -> [Tally] {
        var tallies: [String: Tally] = [:]
        for item in records {
            let title = name(item.record), owner = artist(item.record)
            let sortName = Self.normalized(title)
            guard !sortName.isEmpty else { continue }
            let sortArtist = Self.normalized(owner)
            let key = sortName + "\u{1F}" + sortArtist
            if var existing = tallies[key] {
                existing.count += 1
                if (item.record.timestamp, item.index) > (existing.latest.date, existing.latest.index) {
                    existing.latest = (item.record.timestamp, item.index); existing.name = title; existing.artist = owner
                }
                tallies[key] = existing
            } else {
                tallies[key] = Tally(name: title, artist: owner, count: 1, latest: (item.record.timestamp, item.index),
                                     sortName: sortName, sortArtist: sortArtist)
            }
        }
        return tallies.values.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.sortName != $1.sortName { return $0.sortName < $1.sortName }
            return $0.sortArtist < $1.sortArtist
        }
    }

    func topArtists(for period: StatsPeriod, limit: Int, now: Date = Date(), calendar: Calendar = .current) -> [TopArtist] {
        guard limit > 0 else { return [] }
        return tally(windowed(period, now: now, calendar: calendar), name: \.artist, artist: { _ in "" })
            .prefix(limit).enumerated().map { TopArtist(name: $0.element.name, playcount: $0.element.count, imageURL: nil, rank: $0.offset + 1) }
    }

    func topAlbums(for period: StatsPeriod, limit: Int, now: Date = Date(), calendar: Calendar = .current) -> [TopAlbum] {
        guard limit > 0 else { return [] }
        return tally(windowed(period, now: now, calendar: calendar), name: \.album, artist: \.artist)
            .prefix(limit).enumerated().map {
                TopAlbum(name: $0.element.name, artist: $0.element.artist, playcount: $0.element.count, imageURL: nil, rank: $0.offset + 1)
            }
    }

    func topTracks(for period: StatsPeriod, limit: Int, now: Date = Date(), calendar: Calendar = .current) -> [TopTrack] {
        guard limit > 0 else { return [] }
        return tally(windowed(period, now: now, calendar: calendar), name: \.track, artist: \.artist)
            .prefix(limit).enumerated().map {
                TopTrack(name: $0.element.name, artist: $0.element.artist, playcount: $0.element.count, imageURL: nil, rank: $0.offset + 1)
            }
    }

    func libraryTotals() -> LibraryTotals {
        let records = indexedSnapshot().map(\.record)
        return LibraryTotals(
            plays: records.count,
            uniqueArtists: tally(records.indexed(), name: \.artist, artist: { _ in "" }).count,
            uniqueAlbums: tally(records.indexed(), name: \.album, artist: \.artist).count,
            uniqueTracks: tally(records.indexed(), name: \.track, artist: \.artist).count,
            earliest: records.map(\.timestamp).min())
    }

    func artistDetail(name: String) -> LocalArtistDetail {
        let wanted = Self.normalized(name)
        let plays = indexedSnapshot().filter { Self.normalized($0.record.artist) == wanted }
        let tracks = tally(plays, name: \.track, artist: \.artist).prefix(10).enumerated().map {
            TopTrack(name: $0.element.name, artist: $0.element.artist, playcount: $0.element.count, imageURL: nil, rank: $0.offset + 1)
        }
        let albums = tally(plays, name: \.album, artist: \.artist).enumerated().map {
            TopAlbum(name: $0.element.name, artist: $0.element.artist, playcount: $0.element.count, imageURL: nil, rank: $0.offset + 1)
        }
        let display = plays.min(by: Self.isNewer)?.record.artist ?? name
        return LocalArtistDetail(name: display, playcount: plays.count,
                                 firstPlayed: plays.map(\.record.timestamp).min(), lastPlayed: plays.map(\.record.timestamp).max(),
                                 topTracks: tracks, topAlbums: albums)
    }

    func albumDetail(artist: String, album: String) -> LocalAlbumDetail {
        let wantedArtist = Self.normalized(artist), wantedAlbum = Self.normalized(album)
        let plays = indexedSnapshot().filter {
            Self.normalized($0.record.artist) == wantedArtist && Self.normalized($0.record.album) == wantedAlbum
        }
        let tracks = tally(plays, name: \.track, artist: { _ in "" }).map { LocalAlbumTrack(name: $0.name, playcount: $0.count) }
        let latest = plays.min(by: Self.isNewer)?.record
        return LocalAlbumDetail(name: latest?.album ?? album, artist: latest?.artist ?? artist, playcount: plays.count,
                                firstPlayed: plays.map(\.record.timestamp).min(), lastPlayed: plays.map(\.record.timestamp).max(),
                                tracks: tracks)
    }

    /// Consecutive calendar days with plays, counted back from today. Like the old Stats screen, a
    /// streak stays alive while today has no plays yet but yesterday does.
    func listeningStreak(now: Date = Date(), calendar: Calendar = .current) -> Int {
        var days = Set<Date>()
        for item in indexedSnapshot() where item.record.timestamp <= now {
            days.insert(calendar.startOfDay(for: item.record.timestamp))
        }
        var day = calendar.startOfDay(for: now)
        if !days.contains(day) { day = calendar.date(byAdding: .day, value: -1, to: day)! }
        var value = 0
        while days.contains(day) {
            value += 1
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        return value
    }
}

private extension Array where Element == ScrobbleRecord {
    func indexed() -> [(index: Int, record: ScrobbleRecord)] { enumerated().map { (index: $0.offset, record: $0.element) } }
}

// MARK: - Stats screen snapshot

/// Everything the Stats screen shows, computed from one pass over the stored plays so it can be
/// built off the main thread.
struct LocalStatsSnapshot: Sendable {
    struct Day: Sendable, Equatable { let date: Date; let count: Int }
    struct TimeOfDay: Sendable, Equatable { let name: String; let icon: String; let count: Int }

    let totals: LibraryTotals
    /// Exact: consecutive days with plays counted back from today (or yesterday), no lower bound.
    let streak: Int
    /// The last seven calendar days ending today, oldest first, empty days included.
    let lastSevenDays: [Day]
    /// Plays by time of day over the last 30 calendar days.
    let timeOfDay: [TimeOfDay]
    let topArtists: [TopArtist]
    let topAlbums: [TopAlbum]
    let topTracks: [TopTrack]
}

extension ScrobbleStatsManager {
    func statsSnapshot(now: Date = Date(), calendar: Calendar = .current) -> LocalStatsSnapshot {
        let records = allRecords()
        let today = calendar.startOfDay(for: now)
        let weekStart = calendar.date(byAdding: .day, value: -6, to: today)!
        let monthStart = calendar.date(byAdding: .day, value: -29, to: today)!
        var perDay: [Date: Int] = [:]
        var parts = [0, 0, 0, 0]
        for record in records where record.timestamp <= now {
            let day = calendar.startOfDay(for: record.timestamp)
            if day >= weekStart { perDay[day, default: 0] += 1 }
            guard day >= monthStart else { continue }
            switch calendar.component(.hour, from: record.timestamp) {
            case 6..<12: parts[0] += 1
            case 12..<18: parts[1] += 1
            case 18..<24: parts[2] += 1
            default: parts[3] += 1
            }
        }
        let week = (0..<7).map { offset -> LocalStatsSnapshot.Day in
            let day = calendar.date(byAdding: .day, value: offset, to: weekStart)!
            return .init(date: day, count: perDay[day] ?? 0)
        }
        return LocalStatsSnapshot(
            totals: libraryTotals(),
            streak: listeningStreak(now: now, calendar: calendar),
            lastSevenDays: week,
            timeOfDay: [
                .init(name: "Morning", icon: "sun.max", count: parts[0]),
                .init(name: "Afternoon", icon: "sun.haze", count: parts[1]),
                .init(name: "Evening", icon: "moon.stars", count: parts[2]),
                .init(name: "Night", icon: "moon.zzz", count: parts[3])
            ],
            topArtists: topArtists(for: .sevenDays, limit: 5, now: now, calendar: calendar),
            topAlbums: topAlbums(for: .sevenDays, limit: 5, now: now, calendar: calendar),
            topTracks: topTracks(for: .sevenDays, limit: 5, now: now, calendar: calendar))
    }
}

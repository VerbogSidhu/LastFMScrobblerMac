import Foundation

/// A complete report over plays stored on this Mac, for one fixed interval. Preview limits never affect totals.
struct ListeningReport: Identifiable {
    let id = UUID()
    let period: TimePeriod
    let generatedAt: Date
    let totalScrobbles: Int
    let uniqueArtists: Int
    let uniqueAlbums: Int
    let uniqueTracks: Int
    let topArtists: [(name: String, count: Int)]
    let topAlbums: [(name: String, artist: String, count: Int)]
    let topTracks: [(name: String, artist: String, count: Int)]
    /// Chart buckets are hourly today, daily in short periods, monthly/yearly in long periods.
    let scrobblesPerDay: [(date: Date, count: Int)]
    let chartUnit: Calendar.Component
    let range: DateInterval
    let peakDay: (date: Date, count: Int)?
    let averagePerDay: Double

    /// Builds a report from locally stored plays. Pure and `Sendable`-friendly: pass in
    /// `ScrobbleStatsManager.allRecords()` and call it from any actor or a detached task.
    static func generate(records: [ScrobbleRecord], period: TimePeriod, now: Date = Date(),
                         calendar: Calendar = .current) async throws -> ListeningReport {
        let range = period.dateRange(endingAt: now, calendar: calendar)
        var tracks: [RecentTrack] = []
        for (index, record) in records.enumerated() {
            if index.isMultiple(of: 500) { try Task.checkCancellation() }
            guard record.timestamp >= range.start && record.timestamp <= range.end else { continue }
            tracks.append(RecentTrack(record: record))
        }
        return try build(tracks: tracks, period: period, range: range, calendar: calendar)
    }

    /// Names compare like `ScrobbleStatsManager`'s queries: trimmed and case-insensitive. The
    /// spelling shown is the most recently played one.
    private struct Tally {
        var name: String
        var artist: String
        var count: Int
        var latest: Date
        let sortName: String
        let sortArtist: String
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func add(_ tallies: inout [String: Tally], name: String, artist: String, date: Date) {
        let sortName = normalized(name)
        guard !sortName.isEmpty else { return }
        let sortArtist = normalized(artist)
        let key = sortName + "\u{1F}" + sortArtist
        if var existing = tallies[key] {
            existing.count += 1
            if date > existing.latest { existing.latest = date; existing.name = name; existing.artist = artist }
            tallies[key] = existing
        } else {
            tallies[key] = Tally(name: name, artist: artist, count: 1, latest: date, sortName: sortName, sortArtist: sortArtist)
        }
    }

    private static func ranked(_ tallies: [String: Tally]) -> [Tally] {
        tallies.values.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.sortName != $1.sortName { return $0.sortName < $1.sortName }
            return $0.sortArtist < $1.sortArtist
        }
    }

    static func build(tracks: [RecentTrack], period: TimePeriod, range: DateInterval,
                      calendar: Calendar = .current) throws -> ListeningReport {
        var artists: [String: Tally] = [:]
        var albums: [String: Tally] = [:]
        var titles: [String: Tally] = [:]
        var daily: [Date: Int] = [:]
        var timestamps: [Date] = []
        for (index, track) in tracks.enumerated() {
            if index.isMultiple(of: 200) { try Task.checkCancellation() }
            guard !track.nowPlaying, let date = track.playedAt else { continue }
            guard date >= range.start && date <= range.end else { continue }
            timestamps.append(date)
            add(&artists, name: track.artist, artist: "", date: date)
            add(&albums, name: track.album, artist: track.artist, date: date)
            add(&titles, name: track.name, artist: track.artist, date: date)
            daily[calendar.startOfDay(for: date), default: 0] += 1
        }
        let start = period == .allTime ? calendar.startOfDay(for: timestamps.min() ?? range.end) : range.start
        let chartRange = DateInterval(start: start, end: range.end)
        let dayCount = max(1, (calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: range.end)).day ?? 0) + 1)
        let unit: Calendar.Component
        if period == .day { unit = .hour }
        else if dayCount <= 366 { unit = .day }
        else {
            let months = (calendar.dateComponents([.month], from: calendar.dateInterval(of: .month, for: start)!.start, to: calendar.dateInterval(of: .month, for: range.end)!.start).month ?? 0) + 1
            unit = months <= 366 ? .month : .year
        }
        var buckets: [Date: Int] = [:]
        for date in timestamps {
            let bucket = calendar.dateInterval(of: unit, for: date)!.start
            buckets[bucket, default: 0] += 1
        }
        var filled: [(date: Date, count: Int)] = []
        var date = calendar.dateInterval(of: unit, for: start)!.start
        let end = calendar.dateInterval(of: unit, for: range.end)!.start
        while date <= end {
            try Task.checkCancellation()
            filled.append((date: date, count: buckets[date] ?? 0))
            guard let next = calendar.date(byAdding: unit, value: 1, to: date), next > date else { break }
            date = next
        }
        let peak = daily.sorted { lhs, rhs in lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value }.first
        return ListeningReport(period: period, generatedAt: range.end, totalScrobbles: timestamps.count,
            uniqueArtists: artists.count, uniqueAlbums: albums.count, uniqueTracks: titles.count,
            topArtists: ranked(artists).prefix(10).map { (name: $0.name, count: $0.count) },
            topAlbums: ranked(albums).prefix(10).map { (name: $0.name, artist: $0.artist, count: $0.count) },
            topTracks: ranked(titles).prefix(10).map { (name: $0.name, artist: $0.artist, count: $0.count) },
            scrobblesPerDay: filled,
            chartUnit: unit, range: chartRange, peakDay: peak.map { (date: $0.key, count: $0.value) },
            averagePerDay: Double(timestamps.count) / Double(dayCount))
    }

    /// Format the report as a shareable text string.
    func formattedText() -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        
        var text = "📊 Listening Report — \(period.rawValue)\n"
        text += "\(formatter.string(from: range.start)) – \(formatter.string(from: range.end))\n"
        text += "Generated \(formatter.string(from: generatedAt)) · Average includes today.\n\n"
        text += "🔢 \(totalScrobbles) scrobbles · \(uniqueArtists) artists · \(uniqueAlbums) albums · \(uniqueTracks) tracks\n"
        text += "📈 Avg \(String(format: "%.1f", averagePerDay))/day"
        
        if let peak = peakDay, peak.count > 0 {
            let dayStr = formatter.string(from: peak.date)
            text += " · Peak: \(peak.count) on \(dayStr)"
        }
        
        text += "\n\n"
        
        if !topArtists.isEmpty {
            text += "🎵 Top Artists\n"
            for (i, artist) in topArtists.prefix(5).enumerated() {
                text += "  \(i + 1). \(artist.name) (\(artist.count))\n"
            }
            text += "\n"
        }
        
        if !topAlbums.isEmpty {
            text += "💿 Top Albums\n"
            for (i, album) in topAlbums.prefix(5).enumerated() {
                text += "  \(i + 1). \(album.name) — \(album.artist) (\(album.count))\n"
            }
            text += "\n"
        }
        
        if !topTracks.isEmpty {
            text += "🎶 Top Tracks\n"
            for (i, track) in topTracks.prefix(5).enumerated() {
                text += "  \(i + 1). \(track.name) — \(track.artist) (\(track.count))\n"
            }
        }
        
        return text
    }
}

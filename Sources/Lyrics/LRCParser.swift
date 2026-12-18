import Foundation

/// One line of lyrics with the time (in seconds) it starts.
struct LyricLine: Equatable, Hashable, Codable, Sendable {
    let time: TimeInterval
    let text: String
}

enum LRCParser {
    /// Parses LRC text such as "[01:02.34] Some line". Handles several timestamps
    /// on one line, the [offset:] tag, and strips enhanced word tags like <01:02.50>.
    static func parse(_ lrc: String) -> [LyricLine] {
        var lines: [LyricLine] = []
        var offset: TimeInterval = 0

        for rawLine in lrc.components(separatedBy: .newlines) {
            var rest = Substring(rawLine.trimmingCharacters(in: .whitespaces))
            var stamps: [TimeInterval] = []

            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                if let time = parseTimestamp(tag) {
                    stamps.append(time)
                } else if tag.lowercased().hasPrefix("offset:") {
                    let value = tag.dropFirst("offset:".count).trimmingCharacters(in: .whitespaces)
                    offset = (Double(value) ?? 0) / 1000
                }
                rest = rest[rest.index(after: close)...]
            }

            guard !stamps.isEmpty else { continue }
            let text = cleanText(String(rest))
            for stamp in stamps {
                lines.append(LyricLine(time: stamp, text: text))
            }
        }

        // In LRC, a positive offset makes lyrics show up sooner.
        return lines
            .map { LyricLine(time: max(0, $0.time - offset), text: $0.text) }
            .sorted { $0.time < $1.time }
    }

    /// "mm:ss", "mm:ss.xx", "mm:ss.xxx" or "mm:ss:xx".
    static func parseTimestamp<S: StringProtocol>(_ tag: S) -> TimeInterval? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard parts.allSatisfy({ part in !part.isEmpty && part.allSatisfy { $0.isNumber || $0 == "." } }) else { return nil }
        guard let minutes = Double(parts[0]), let seconds = Double(parts[1]) else { return nil }
        var total = minutes * 60 + seconds
        if parts.count == 3 {
            guard let fraction = Double(parts[2]) else { return nil }
            total += fraction / pow(10, Double(parts[2].count))
        }
        return total
    }

    /// Plain lyrics have no timing, so spread the lines across the song.
    /// Shown with an "approximate" marker so it never pretends to be synced.
    static func estimated(plain: String, duration: TimeInterval) -> [LyricLine] {
        let texts = plain
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !texts.isEmpty, duration > 10 else { return [] }
        let start = duration * 0.06
        let end = duration * 0.94
        let step = (end - start) / Double(texts.count)
        return texts.enumerated().map { index, text in
            LyricLine(time: start + Double(index) * step, text: text)
        }
    }

    private static func cleanText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "<\\d+:\\d+(?:[.:]\\d+)?>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

extension Array where Element == LyricLine {
    /// Index of the last line that has started at `time`, or nil before the first line.
    func lineIndex(at time: TimeInterval) -> Int? {
        var low = 0
        var high = count - 1
        var result: Int?
        while low <= high {
            let mid = (low + high) / 2
            if self[mid].time <= time {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }
}

import Foundation

/// Plain-text log at ~/Library/Logs/LastFM-Lyrics.log (also opens in Console.app).
enum LyricsLog {
    static let url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/LastFM-Lyrics.log")

    private static let queue = DispatchQueue(label: "com.verbog.lastfm.lyrics.log")

    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = .current
        return f
    }()

    /// Starts a fresh log once it passes 1 MB.
    static func start() {
        queue.sync {
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber, size.intValue > 1_000_000 {
                try? fm.removeItem(at: url)
            }
        }
        write("==== Lyrics started ====")
    }

    static func write(_ message: String) {
        let date = Date()
        NSLog("LastFM Lyrics: %@", message)
        queue.async {
            let line = "\(formatter.string(from: date))  \(message)\n"
            let data = Data(line.utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }
}

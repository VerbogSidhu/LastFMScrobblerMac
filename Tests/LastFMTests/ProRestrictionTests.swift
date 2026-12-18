import Foundation
import Testing

/// Since December 2026 Last.fm answers every API method except four with "Pro Required".
/// This guard keeps a read or write method from sneaking back into the app.
struct ProRestrictionTests {
    private static let allowed: Set<String> = ["auth.getToken", "auth.getSession", "track.scrobble", "track.updateNowPlaying"]

    private static var sourcesDirectory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
    }

    @Test func sourcesNameOnlyTheFourFreeAPIMethods() throws {
        let methodName = try Regex(#"\b(album|artist|auth|chart|geo|library|tag|tasteometer|track|user)\.(get|love|unlove|add|remove|search|scrobble|updateNowPlaying|ban|unban|share)[A-Za-z]*"#)
        let files = try #require(FileManager.default.enumerator(at: Self.sourcesDirectory, includingPropertiesForKeys: nil))
        var scanned = 0
        var offenders: [String] = []
        for case let url as URL in files where url.pathExtension == "swift" {
            scanned += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            for match in text.matches(of: methodName) {
                let name = String(text[match.range])
                if !Self.allowed.contains(name) { offenders.append("\(url.lastPathComponent): \(name)") }
            }
        }
        #expect(scanned > 20, "The scan must actually find the sources")
        #expect(offenders.isEmpty, "Pro-only Last.fm methods: \(offenders)")
    }

    @Test func theServiceCallsExactlyTheFreeMethods() throws {
        let text = try String(contentsOf: Self.sourcesDirectory.appendingPathComponent("Services/ScrobbleService.swift"), encoding: .utf8)
        for method in Self.allowed { #expect(text.contains("\"\(method)\"")) }
    }
}

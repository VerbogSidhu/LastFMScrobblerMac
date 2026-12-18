import AppKit
import Foundation

/// Reads Cider (a third-party Apple Music client) through its local REST API:
/// `GET http://127.0.0.1:10767/api/v1/playback/now-playing` and `/is-playing`.
/// The API has to be turned on in Cider, and it can require an app token, sent in an
/// `apptoken` header. Like MusicBridge, everything here runs on a background queue.
final class CiderBridge: NowPlayingSource, @unchecked Sendable {
    let id = "cider"
    let displayName = "Cider"

    /// Error codes in PlayerSnapshot.errorCode. Negative AppleScript-style numbers are
    /// taken by MusicBridge, so these are made up and only mean something here.
    static let apiOff = 9001        // nothing listening on the port
    static let unauthorized = 9002  // 401/403: token missing or wrong
    static let badReply = 9003      // answered, but not with what we expected

    static let tokenDefaultsKey = "lyrics_ciderAppToken"
    static let portDefaultsKey = "lyrics_ciderPort"
    static let defaultPort = 10767

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5
        config.timeoutIntervalForResource = 2.0
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.connectionProxyDictionary = [:] // localhost, never through a proxy
        return URLSession(configuration: config)
    }()

    /// GUESS: Cider's bundle id isn't documented anywhere I could find, so this matches
    /// on the app name or "cider" in the bundle id. If Cider is open but this says no,
    /// the API call below still decides, so the worst case is a missed auto-switch.
    var isRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            let name = app.localizedName?.lowercased() ?? ""
            let bundle = app.bundleIdentifier?.lowercased() ?? ""
            return name == "cider" || name.hasPrefix("cider ") || bundle.contains("cider")
        }
    }

    private var baseURL: String {
        let port = UserDefaults.standard.integer(forKey: Self.portDefaultsKey)
        return "http://127.0.0.1:\(port > 0 ? port : Self.defaultPort)/api/v1/playback"
    }

    func snapshot() -> PlayerSnapshot {
        let nowPlaying = get("/now-playing")
        if let failure = nowPlaying.failure { return failure }

        // 204/404 or no `info` means Cider is open with nothing loaded.
        guard nowPlaying.status != 204, nowPlaying.status != 404,
              let body = nowPlaying.json, let info = body["info"] as? [String: Any] else {
            return PlayerSnapshot(state: .stopped, track: nil, position: 0, method: "Cider API")
        }

        let title = info["name"] as? String ?? ""
        let durationMs = (info["durationInMillis"] as? NSNumber)?.doubleValue ?? 0
        let position = (info["currentPlaybackTime"] as? NSNumber)?.doubleValue ?? 0
        let playParams = info["playParams"] as? [String: Any]
        let trackID = (playParams?["id"] as? String) ?? (info["songId"] as? String) ?? ""

        // is-playing is the documented source of truth for play/pause. If it fails,
        // fall back to `isPlaying` inside now-playing (older Cider builds had it).
        var playing = info["isPlaying"] as? Bool
        let isPlaying = get("/is-playing")
        if isPlaying.failure == nil, let flag = isPlaying.json?["is_playing"] as? Bool {
            playing = flag
        }

        let track = title.isEmpty ? nil : TrackInfo(
            persistentID: trackID,
            title: title,
            artist: info["artistName"] as? String ?? "",
            album: info["albumName"] as? String ?? "",
            duration: durationMs / 1000
        )
        return PlayerSnapshot(
            state: (playing ?? false) ? .playing : .paused,
            track: track,
            position: position,
            method: "Cider API"
        )
    }

    // MARK: HTTP

    private struct Reply {
        var status: Int = 0
        var json: [String: Any]?
        var failure: PlayerSnapshot?
    }

    /// Holds the reply while URLSession's callback fills it in. The semaphore below
    /// makes sure only one side touches it at a time.
    private final class ReplyBox: @unchecked Sendable {
        var reply = Reply()
    }

    /// A plain blocking GET. Fine here: we're on the controller's background queue and
    /// the timeout is one second.
    private func get(_ path: String) -> Reply {
        guard let url = URL(string: baseURL + path) else {
            return Reply(failure: fail(Self.badReply, "Bad Cider URL"))
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let token = UserDefaults.standard.string(forKey: Self.tokenDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "apptoken")
        }

        let done = DispatchSemaphore(value: 0)
        let box = ReplyBox()
        let task = session.dataTask(with: request) { data, response, error in
            defer { done.signal() }
            if let error = error as? URLError {
                switch error.code {
                case .cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .timedOut:
                    box.reply.failure = self.fail(Self.apiOff, "Cider's API isn't answering (\(error.code.rawValue))")
                default:
                    box.reply.failure = self.fail(Self.apiOff, error.localizedDescription)
                }
                return
            }
            if let error {
                box.reply.failure = self.fail(Self.apiOff, error.localizedDescription)
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            box.reply.status = status
            if status == 401 || status == 403 {
                box.reply.failure = self.fail(Self.unauthorized, "Cider refused the app token (HTTP \(status))")
                return
            }
            if status == 204 || status == 404 { return }
            guard (200..<300).contains(status) else {
                box.reply.failure = self.fail(Self.badReply, "Cider answered HTTP \(status)")
                return
            }
            if let data, !data.isEmpty {
                box.reply.json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            }
        }
        task.resume()
        if done.wait(timeout: .now() + 2.5) == .timedOut {
            task.cancel()
            return Reply(failure: fail(Self.apiOff, "Cider's API timed out"))
        }
        return box.reply
    }

    private func fail(_ code: Int, _ message: String) -> PlayerSnapshot {
        PlayerSnapshot(state: .stopped, track: nil, position: 0, errorCode: code, errorMessage: message, method: "Cider API")
    }
}

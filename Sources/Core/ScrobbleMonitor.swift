import Foundation
import SwiftUI
import CryptoKit

/// The monitor owns scheduling; the detector owns Apple Music integration.
protocol MusicDetecting: Sendable {
    var lastError: String? { get }
    func getCurrentTrack() -> MusicTrackInfo?
    func getArtwork(for track: MusicTrackInfo) -> String?
    func getSoundVolume() -> Int
    func playPause()
    func nextTrack()
    func previousTrack()
    func setPlayerPosition(_ seconds: Double)
    func setSoundVolume(_ volume: Int)
}

extension MusicDetector: MusicDetecting {}

/// UI state is main-actor owned; all Apple Events execute on one serial queue.
@MainActor
final class ScrobbleMonitor: ObservableObject {
    @Published private(set) var isScrobbling = false
    @Published private(set) var lastScrobbledTrack: String?
    @Published private(set) var currentTrackName: String?
    @Published private(set) var currentArtist: String?
    @Published private(set) var currentAlbumArt: String?
    @Published private(set) var currentAlbumName: String?
    @Published private(set) var currentPosition = 0
    @Published private(set) var currentDuration = 0
    @Published private(set) var accumulatedSeconds = 0.0
    @Published private(set) var scrobbleThresholdSeconds = 0.0
    @Published private(set) var hasCurrentTrackScrobbled = false
    @Published private(set) var justScrobbled = false
    @Published private(set) var isPlaying = false
    @Published private(set) var isPaused = false
    @Published private(set) var queuedScrobbleCount = 0
    @Published private(set) var soundVolume = 100
    @Published private(set) var authStatus: AuthStatus = .notAuthenticated
    @Published private(set) var authenticatedUsername: String?
    @Published private(set) var lastError: String?
    @Published private(set) var scrobbleLog: [ScrobbleLogEntry] = []
    @Published private(set) var debugLog: [String] = []
    /// When `currentPosition` was read; Discord needs it to work out when the track started.
    private(set) var positionSampledAt = Date()
    weak var statsManager: ScrobbleStatsManager?

    struct ScrobbleLogEntry: Identifiable {
        let id = UUID()
        let track: String
        let artist: String
        let timestamp: Date
    }
    enum AuthStatus { case notAuthenticated, awaitingAuthorization, authenticated }
    private let detector: any MusicDetecting
    private let credentials: CredentialStore
    private let offlineQueue: OfflineScrobbleQueue
    private let service: ScrobbleService
    private let defaults: UserDefaults
    private let pollQueue = DispatchQueue(label: "com.lastfmscrobbler.poll", qos: .utility)
    private var pollTimer: Timer?
    private var musicPlayerObserver: NSObjectProtocol?
    private var playback = PlaybackSession()
    private var monitorGeneration = UUID()
    private var trackGeneration = UUID()
    private var authorizationGeneration = UUID()
    private var pollInFlight = false
    private var flushTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var nowPlayingTask: Task<Void, Never>?
    private var pendingCurrentID: UUID?
    private var nextFlush = Date.distantPast
    private var flushFailures = 0
    private var lastNowPlayingAttempt = Date.distantPast
    private var nextArtworkAttempt = Date.distantPast
    /// The account name Last.fm itself returned with this session (auth.getSession). Plays are
    /// scoped to it. It is nil when the stored name's origin is unknown, e.g. a legacy
    /// preference the user may have typed; plays then stay scoped to the session key's
    /// fingerprint, which can only ever be delivered through that same session.
    private var trustedUsername: String?
    private var queueAccount: String? { trustedUsername ?? sessionScope }
    private var sessionScope: String? { sessionKey.map(Self.scope(for:)) }

    private static func scope(for sessionKey: String) -> String {
        "session:" + SHA256.hash(data: Data(sessionKey.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    init(detector: any MusicDetecting = MusicDetector(), credentials: CredentialStore = .shared,
         queue: OfflineScrobbleQueue = OfflineScrobbleQueue(), service: ScrobbleService? = nil,
         defaults: UserDefaults = .standard) {
        self.detector = detector; self.credentials = credentials; offlineQueue = queue
        self.service = service ?? ScrobbleService(credentialStore: credentials)
        self.defaults = defaults
    }

    var sessionKey: String? { credentials.sessionKey }
    var scrobbleProgress: Double {
        if hasCurrentTrackScrobbled { return 1 }
        guard scrobbleThresholdSeconds > 0 else { return 0 }
        return min(1, max(0, accumulatedSeconds / scrobbleThresholdSeconds))
    }

    func setup(apiKey: String = "", apiSecret: String = "") {
        do {
            try credentials.migrateLegacyDefaults()
            if !apiKey.isEmpty || !apiSecret.isEmpty { try credentials.saveCredentials(apiKey: apiKey, apiSecret: apiSecret) }
            // No network check: Last.fm returns the account name together with the session key
            // (auth.getSession), and CredentialStore keeps the two together.
            authenticatedUsername = credentials.username
            trustedUsername = credentials.authenticatedUsername
            let hasSession = sessionKey != nil
            if hasSession && authenticatedUsername == nil {
                // Without an account name queued plays cannot be tied to an account, so none are sent.
                authStatus = .notAuthenticated
                lastError = "Reconnect your Last.fm account in Settings to deliver your queued plays."
            } else {
                authStatus = hasSession && service.isConfigured ? .authenticated : .notAuthenticated
            }
            if let username = authenticatedUsername { defaults.set(username, forKey: "lastfm_username") }
            if authStatus == .authenticated, let scope = queueAccount {
                // Plays parked under the session fingerprint belong to this account.
                if let name = trustedUsername, let parked = sessionScope { try offlineQueue.rebind(from: parked, to: name) }
                try offlineQueue.bindLegacyItems(to: scope)
            }
            queuedScrobbleCount = offlineQueue.count
            if let error = offlineQueue.loadError { lastError = "Pending plays could not be loaded: \(error.localizedDescription)" }
            flushOfflineQueue()
        } catch { lastError = error.localizedDescription; authStatus = .notAuthenticated }
    }

    func saveCredentials(apiKey: String, apiSecret: String) {
        authorizationGeneration = UUID()
        do {
            let oldKey = credentials.apiKey
            try credentials.saveCredentials(apiKey: apiKey, apiSecret: apiSecret)
            if oldKey != apiKey || sessionKey == nil { stopMonitoring(); playback.clear() }
            lastError = nil
            setup()
        } catch { lastError = error.localizedDescription }
    }

    func authenticate() async {
        let attempt = UUID(); authorizationGeneration = attempt
        authStatus = .awaitingAuthorization; lastError = nil
        let previousKey = sessionKey; let previousName = trustedUsername
        do {
            let token = try await service.getRequestToken()
            try Task.checkCancellation()
            guard authorizationGeneration == attempt else { return }
            service.openAuthorization(token: token)
            for _ in 0..<60 {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                guard authorizationGeneration == attempt else { return }
                do {
                    let result = try await service.getAuthenticatedSession(token: token)
                    guard authorizationGeneration == attempt else { return }
                    try credentials.saveSession(key: result.key, username: result.name)
                    authenticatedUsername = result.name
                    trustedUsername = result.name
                    defaults.set(result.name, forKey: "lastfm_username")
                    authStatus = .authenticated
                    if let previousKey, previousKey == result.key {
                        // The same key is the same account: carry its parked plays over to the name.
                        try offlineQueue.rebind(from: Self.scope(for: previousKey), to: result.name)
                        if let previousName { try offlineQueue.rebind(from: previousName, to: result.name) }
                    }
                    try offlineQueue.bindLegacyItems(to: result.name)
                    queuedScrobbleCount = offlineQueue.count
                    flushOfflineQueue()
                    return
                } catch ScrobbleError.apiError(let code, _) where code == 14 { continue }
            }
            throw ScrobbleError.noSession
        } catch {
            guard authorizationGeneration == attempt else { return }
            authStatus = .notAuthenticated
            lastError = error is CancellationError ? nil : error.localizedDescription
        }
    }

    func disconnect() {
        authorizationGeneration = UUID()
        stopMonitoring(); flushTask?.cancel(); playback.clear()
        trustedUsername = nil
        do {
            try credentials.clear()
            authenticatedUsername = nil; authStatus = .notAuthenticated
            lastError = nil
        } catch { lastError = error.localizedDescription }
    }
    func resetCredentials() {
        disconnect()
        defaults.set(false, forKey: "lastfm_setup_complete")
    }

    func startMonitoring() {
        guard authStatus == .authenticated, sessionKey != nil else {
            lastError = "Connect your Last.fm account in Settings to start scrobbling."; return
        }
        guard !isScrobbling else { reconfigurePolling(); return }
        isScrobbling = true
        monitorGeneration = UUID()
        playback.suspend()
        reconfigurePolling()
        if musicPlayerObserver == nil {
            musicPlayerObserver = DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name("com.apple.Music.playerInfo"), object: nil, queue: .main
            ) { [weak self] _ in Task { @MainActor in self?.poll() } }
        }
        if currentAlbumArt == nil, let track = playback.track { requestArtwork(track) }
        poll()
        flushOfflineQueue()
    }

    func reconfigurePolling() {
        pollTimer?.invalidate(); pollTimer = nil
        guard isScrobbling else { return }
        playback.suspend()
        let interval = pollInterval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    func stopMonitoring() {
        pollTimer?.invalidate(); pollTimer = nil
        if let observer = musicPlayerObserver { DistributedNotificationCenter.default().removeObserver(observer) }
        musicPlayerObserver = nil
        isScrobbling = false; isPlaying = false; isPaused = false
        currentTrackName = nil; currentArtist = nil; currentAlbumName = nil; currentAlbumArt = nil
        currentPosition = 0
        monitorGeneration = UUID(); pollInFlight = false
        artworkTask?.cancel(); nowPlayingTask?.cancel()
        playback.suspend()
    }

    private var pollInterval: Double { validPreference("scrobble_poll_interval", range: 2...15, fallback: 5) }
    private func validPreference(_ key: String, range: ClosedRange<Double>, fallback: Double) -> Double {
        let value = defaults.double(forKey: key)
        return range.contains(value) ? value : fallback
    }
    private func threshold(for duration: Int) -> Double {
        switch defaults.string(forKey: "scrobble_threshold") {
        case "half": return Double(duration) / 2
        case "fourMinutes": return 240
        default: return min(Double(duration) / 2, 240)
        }
    }

    private func update<Value: Equatable>(_ key: ReferenceWritableKeyPath<ScrobbleMonitor, Value>, _ value: Value) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    private func poll() {
        guard isScrobbling, !pollInFlight else { return }
        pollInFlight = true
        let generation = monitorGeneration
        let detector = detector
        Task {
            let result: (MusicTrackInfo?, String?, Int) = await withCheckedContinuation { continuation in
                pollQueue.async {
                    let track = detector.getCurrentTrack()
                    continuation.resume(returning: (track, detector.lastError, detector.getSoundVolume()))
                }
            }
            guard generation == monitorGeneration, isScrobbling else { return }
            pollInFlight = false
            if let error = result.1 { lastError = error; return }
            update(\.soundVolume, result.2)
            processSample(result.0, now: Date(), uptime: ProcessInfo.processInfo.systemUptime)
            flushOfflineQueue()
        }
    }

    /// The same transition path is used by real samples and deterministic regression tests.
    func processSample(_ info: MusicTrackInfo?, now: Date, uptime: TimeInterval) {
        guard isScrobbling else { return }
        guard let info else {
            playback.clear(); trackGeneration = UUID()
            artworkTask?.cancel(); nowPlayingTask?.cancel()
            currentTrackName = nil; currentArtist = nil; currentAlbumName = nil; currentAlbumArt = nil
            currentPosition = 0; currentDuration = 0; accumulatedSeconds = 0
            hasCurrentTrackScrobbled = false; justScrobbled = false; isPlaying = false; isPaused = false
            return
        }
        let changed = playback.observe(info, now: now, uptime: uptime, pollInterval: pollInterval)
        if changed {
            trackGeneration = UUID(); pendingCurrentID = nil
            nowPlayingTask?.cancel(); artworkTask?.cancel()
            currentAlbumArt = nil; justScrobbled = false
            hasCurrentTrackScrobbled = false
            nextArtworkAttempt = .distantPast
            lastNowPlayingAttempt = .distantPast
            requestArtwork(info)
        }
        update(\.currentTrackName, info.name); update(\.currentArtist, info.artist); update(\.currentAlbumName, info.album)
        positionSampledAt = now
        update(\.currentPosition, info.playerPosition); update(\.currentDuration, info.duration)
        update(\.accumulatedSeconds, playback.listened)
        update(\.scrobbleThresholdSeconds, threshold(for: info.duration))
        update(\.isPlaying, info.playerState == "playing"); update(\.isPaused, info.playerState == "paused")
        if !isPlaying { nowPlayingTask?.cancel() }
        if currentAlbumArt == nil, artworkTask == nil, now >= nextArtworkAttempt { requestArtwork(info) }
        if isPlaying && now.timeIntervalSince(lastNowPlayingAttempt) >= validPreference("scrobble_nowplaying_refresh", range: 30...300, fallback: 60) {
            lastNowPlayingAttempt = now
            sendNowPlaying(info)
        }
        let minDuration = validPreference("scrobble_min_duration", range: 30...120, fallback: 30)
        if !playback.submitted, isPlaying, Double(info.duration) > minDuration,
           playback.listened >= threshold(for: info.duration), let start = playback.startedAt {
            do {
                let pending = try offlineQueue.enqueue(track: info.name, artist: info.artist, album: info.album,
                    duration: info.duration, timestamp: Int(start.timeIntervalSince1970), account: queueAccount)
                pendingCurrentID = pending.id
                playback.markSubmitted()
                queuedScrobbleCount = offlineQueue.count
                flushOfflineQueue()
            } catch { lastError = "Could not save this play for delivery: \(error.localizedDescription)" }
        }
    }

    private func requestArtwork(_ info: MusicTrackInfo) {
        let token = trackGeneration
        let monitoring = monitorGeneration
        let detector = detector
        artworkTask = Task {
            defer {
                if token == trackGeneration, monitoring == monitorGeneration {
                    artworkTask = nil
                    nextArtworkAttempt = Date().addingTimeInterval(15)
                }
            }
            let local: String? = await withCheckedContinuation { continuation in
                pollQueue.async { continuation.resume(returning: detector.getArtwork(for: info)) }
            }
            guard !Task.isCancelled, token == trackGeneration, monitoring == monitorGeneration else { return }
            if let local { currentAlbumArt = local; return }
            let fallback = await ArtistImageService.shared.fetchAlbumCover(artist: info.artist, album: info.album, track: info.name)
            guard !Task.isCancelled, token == trackGeneration, monitoring == monitorGeneration else { return }
            currentAlbumArt = fallback
        }
    }

    func forceNowPlayingUpdate() {
        guard isScrobbling, isPlaying, let info = playback.track else { return }
        sendNowPlaying(info)
    }
    private func sendNowPlaying(_ info: MusicTrackInfo) {
        guard isScrobbling, isPlaying || info.playerState == "playing", let key = sessionKey else { return }
        let token = trackGeneration; let monitoring = monitorGeneration
        nowPlayingTask?.cancel()
        nowPlayingTask = Task {
            do {
                try Task.checkCancellation()
                guard token == trackGeneration, monitoring == monitorGeneration else { return }
                _ = try await service.updateNowPlaying(track: info.name, artist: info.artist, album: info.album, duration: info.duration, sessionKey: key)
            } catch {
                guard !Task.isCancelled, token == trackGeneration else { return }
                handle(error)
            }
        }
    }

    func queueOfflineScrobble(track: String, artist: String, album: String, duration: Int, timestamp: Int) {
        do {
            try offlineQueue.enqueue(track: track, artist: artist, album: album, duration: duration, timestamp: timestamp, account: queueAccount)
            queuedScrobbleCount = offlineQueue.count
        } catch { lastError = error.localizedDescription }
    }
    func loadOfflineQueue() { queuedScrobbleCount = offlineQueue.count }

    /// A user-requested retry: skips the backoff wait that follows failed deliveries.
    @discardableResult
    func retryQueuedPlays() -> Task<Void, Never>? {
        nextFlush = .distantPast
        flushOfflineQueue()
        return flushTask
    }

    func flushOfflineQueue() {
        guard flushTask == nil, Date() >= nextFlush, authStatus == .authenticated,
              let key = sessionKey, let account = queueAccount else { return }
        let items = offlineQueue.items.filter { $0.account?.caseInsensitiveCompare(account) == .orderedSame }
        guard !items.isEmpty else { return }
        flushTask = Task {
            defer { flushTask = nil; queuedScrobbleCount = offlineQueue.count }
            for item in items {
                guard !Task.isCancelled, key == sessionKey, queueAccount == account else { return }
                do {
                    try await service.scrobble(track: item.track, artist: item.artist, album: item.album,
                        duration: item.duration, timestamp: item.timestamp, sessionKey: key)
                    // Accepted is an account-scoped durable event, even if playback moved on.
                    try offlineQueue.remove(id: item.id)
                    statsManager?.recordScrobble(track: item.track, artist: item.artist, album: item.album,
                        timestamp: Date(timeIntervalSince1970: Double(item.timestamp)))
                    lastScrobbledTrack = "\(item.track) — \(item.artist)"
                    scrobbleLog.insert(ScrobbleLogEntry(track: item.track, artist: item.artist,
                        timestamp: Date(timeIntervalSince1970: Double(item.timestamp))), at: 0)
                    scrobbleLog = Array(scrobbleLog.prefix(20))
                    if item.id == pendingCurrentID { hasCurrentTrackScrobbled = true; justScrobbled = true }
                    flushFailures = 0; nextFlush = .distantPast
                    lastError = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    handle(error)
                    if let failure = error as? ScrobbleError, !failure.isRetryable, !failure.isAuthenticationError,
                       !failure.isProRequired {
                        // An explicit rejection is final, never a successful local scrobble.
                        // Pro-required (33) is a service policy: the play stays queued and is retried.
                        do { try offlineQueue.remove(id: item.id) }
                        catch { lastError = error.localizedDescription; return }
                        continue
                    }
                    flushFailures += 1
                    nextFlush = Date().addingTimeInterval(min(300, pow(2, Double(min(flushFailures, 6))) * 5))
                    return
                }
            }
        }
    }

    private func handle(_ error: Error) {
        lastError = error.localizedDescription
        log(error.localizedDescription)
        if let failure = error as? ScrobbleError, failure.isAuthenticationError {
            authStatus = .notAuthenticated
            stopMonitoring()
        }
    }
    private func log(_ message: String) {
        debugLog.insert(message, at: 0)
        debugLog = Array(debugLog.prefix(50))
    }

    private func control(_ action: @escaping (any MusicDetecting) -> Void) {
        let detector = detector
        pollQueue.async { action(detector) }
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            poll()
            try? await Task.sleep(nanoseconds: 500_000_000)
            poll()
        }
    }
    func togglePlayPause() { control { $0.playPause() } }
    func nextTrack() { control { $0.nextTrack() } }
    func previousTrack() { control { $0.previousTrack() } }
    func seekTo(position: Double) {
        playback.seek(); positionSampledAt = Date(); currentPosition = max(0, Int(position))
        control { $0.setPlayerPosition(position) }
    }
    func setVolume(_ volume: Int) { soundVolume = max(0, min(100, volume)); control { $0.setSoundVolume(volume) } }
    func manualScrobble(track: String, artist: String, album: String, timestamp: Date) async throws {
        guard authStatus == .authenticated, let key = sessionKey else { throw ScrobbleError.noSession }
        try await service.scrobble(track: track, artist: artist, album: album, duration: 180,
            timestamp: Int(timestamp.timeIntervalSince1970), sessionKey: key)
        statsManager?.recordScrobble(track: track, artist: artist, album: album, timestamp: timestamp)
        scrobbleLog.insert(ScrobbleLogEntry(track: track, artist: artist, timestamp: timestamp), at: 0)
    }
}

import AppKit
import SwiftUI

/// Monotonic clock (seconds since boot). Unlike `Date()`, it never jumps when the
/// system time syncs, so the lyrics clock can't hiccup.
enum LyricsClock {
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// Watches Apple Music, loads lyrics, and works out which line is current.
@MainActor
final class LyricsController: ObservableObject {
    enum Status: Equatable {
        case idle, searching, synced, estimated, instrumental, noLyrics, offline

        var label: String {
            switch self {
            case .idle: return "Nothing playing"
            case .searching: return "Looking for lyrics…"
            case .synced: return "Synced lyrics"
            case .estimated: return "Unsynced lyrics (timing is a guess)"
            case .instrumental: return "Instrumental"
            case .noLyrics: return "No lyrics found"
            case .offline: return "Couldn't reach the lyrics service"
            }
        }
    }

    @Published private(set) var playback: PlaybackState = .notRunning
    @Published private(set) var track: TrackInfo?
    @Published private(set) var lines: [LyricLine] = []
    @Published private(set) var currentIndex: Int?
    @Published private(set) var status: Status = .idle
    @Published private(set) var source: String?
    @Published private(set) var needsPermission = false
    /// Any other AppleScript error number, for the status card and log.
    @Published private(set) var scriptError: Int?
    @Published private(set) var trackOffset: Double = 0
    /// True once Music has been paused or stopped for a moment (not on a quick pause and play).
    @Published private(set) var isIdle = false
    /// True after the first song shows up, so "Waiting for Apple Music" only shows before that.
    @Published private(set) var hasSeenTrack = false
    /// After a failed read, wait a few seconds before asking Music again, so a busy
    /// or stuck Music can't keep freezing the app once a second.
    private var pollPausedUntil = Date.distantPast
    private var idleTask: Task<Void, Never>?
    /// Short enough that pausing feels instant, long enough that a quick pause/play
    /// (or a track change, which briefly reports "paused") doesn't flicker the card.
    private static let idleDelay: UInt64 = 450_000_000

    let settings: OverlaySettings
    private let bridge = MusicBridge()
    private let provider = LyricsProvider()

    private var anchorPosition: TimeInterval = 0
    /// Monotonic time (seconds since boot) when `anchorPosition` was true.
    private var anchorTime = LyricsClock.now
    /// Music is asked for its position on this queue, never on the main thread, so a slow
    /// or busy Music can't freeze the animations.
    private let bridgeQueue = DispatchQueue(label: "com.verbog.lastfm.lyrics.music", qos: .userInteractive)
    private var pollInFlight = false
    /// When Music last broadcast a play/pause/skip. A poll that started before this is stale.
    private var lastPlayerInfoAt: TimeInterval = 0
    /// One-shot timer that fires exactly when the next line starts.
    private var lineTimer: Timer?
    private var permissionRequestInFlight = false
    private var lastPermissionCheck = Date.distantPast
    /// Result of the last Automation permission check (0 means allowed).
    @Published private(set) var permissionStatus: OSStatus?
    private var launchObserver: NSObjectProtocol?
    private var pollTimer: Timer?
    private var lyricsTask: Task<Void, Never>?
    private var retryAfter: Date?
    private var playerInfoObserver: NSObjectProtocol?
    /// True while AppleScript answers. When it doesn't, Music's own notifications keep things going.
    private var scriptWorking = false
    private var lastLoggedError: Int?
    private var lastLoggedPlayback: PlaybackState?
    private var lastLoggedMethod = ""
    private var lastLoggedFailures: [String] = []

    /// Start each line's move a touch early so it has settled by the time it's sung.
    private static let lead: TimeInterval = 0.12

    init(settings: OverlaySettings) {
        self.settings = settings
    }

    var isPlaying: Bool { playback == .playing }

    var playbackPosition: TimeInterval {
        isPlaying ? anchorPosition + (LyricsClock.now - anchorTime) : anchorPosition
    }

    func start() {
        // Music posts this on play, pause, skip and track change. It needs no permission.
        playerInfoObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let info = notification.userInfo
            MainActor.assumeIsolated { self?.handlePlayerInfo(info) }
        }

        // Polling catches seeks and keeps the clock honest. It runs off the main thread,
        // so it can afford to be frequent. Line changes don't wait for it: they fire from
        // a precise one-shot timer (see scheduleNextLine).
        let poll = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollNow() }
        }
        poll.tolerance = 0.1
        RunLoop.main.add(poll, forMode: .common)
        pollTimer = poll

        // Ask for permission as soon as Music opens.
        launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == MusicBridge.bundleID else { return }
            MainActor.assumeIsolated {
                LyricsLog.write("Music launched")
                self?.checkPermission(ask: true)
            }
        }

        LyricsLog.write("Watching Apple Music (running: \(bridge.isMusicRunning))")
        checkPermission(ask: true)
        pollNow()
    }

    // MARK: - Commands from the menu

    func nudge(by seconds: Double) {
        guard let track else { return }
        trackOffset = ((trackOffset + seconds) * 100).rounded() / 100
        settings.setOffset(trackOffset, for: track.key)
        updateIndex()
    }

    func resetNudge() {
        guard let track else { return }
        trackOffset = 0
        settings.setOffset(0, for: track.key)
        updateIndex()
    }

    /// From the menu. macOS shows its prompt only once, so after a "Don't Allow"
    /// this opens System Settings instead.
    func requestPermission() {
        if permissionStatus == OSStatus(MusicBridge.notAuthorized) {
            openAutomationSettings()
        } else if !bridge.isMusicRunning {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Music.app"))
        } else {
            checkPermission(ask: true)
        }
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    func reloadLyrics() {
        guard let track else { return }
        loadLyrics(for: track, forceRefresh: true)
    }

    func clearCache() {
        Task {
            await provider.clearCache()
            reloadLyrics()
        }
    }

    // MARK: - Apple Music

    private func checkPermission(ask: Bool) {
        guard !permissionRequestInFlight, bridge.isMusicRunning else { return }
        permissionRequestInFlight = true
        lastPermissionCheck = Date()
        Task {
            let status = await MusicBridge.checkPermission(ask: ask)
            permissionRequestInFlight = false
            if status != permissionStatus {
                LyricsLog.write("Automation permission for Music: \(status) (0 allowed, -1743 denied, -1744 not asked yet, -600 Music not running)")
            }
            permissionStatus = status
            needsPermission = status == OSStatus(MusicBridge.notAuthorized) || status == -1744
            if status == 0 { pollNow() }
        }
    }

    private func pollNow() {
        // With the card hidden there's nothing to time, so don't ask Music twice a second.
        // The 0.5 s timer picks things straight back up when the card is shown again.
        guard settings.isVisible else { return }
        guard bridge.isMusicRunning else {
            scriptWorking = false
            scriptError = nil
            apply(PlayerSnapshot(state: .notRunning, track: nil, position: 0))
            return
        }
        guard permissionStatus == 0 else {
            // No access yet: keep asking quietly so a change in System Settings is picked up.
            if Date().timeIntervalSince(lastPermissionCheck) > 3 {
                checkPermission(ask: permissionStatus != OSStatus(MusicBridge.notAuthorized))
            }
            updateIndex()
            return
        }
        guard Date() >= pollPausedUntil else {
            updateIndex()
            return
        }
        guard !pollInFlight else { return }
        pollInFlight = true
        let bridge = self.bridge
        bridgeQueue.async { [weak self] in
            // Music answers somewhere between asking and hearing back, so the position
            // it reports is treated as true at the midpoint. That cancels most of the
            // Apple event round trip, which used to make lyrics land late.
            let asked = LyricsClock.now
            let snapshot = bridge.snapshot()
            let answered = LyricsClock.now
            let failures = bridge.lastFailures
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pollInFlight = false
                    // Music changed state while this answer was on its way; it's out of
                    // date (it could say "playing" just after you paused), so ask again.
                    if asked < self.lastPlayerInfoAt {
                        self.pollNow()
                        return
                    }
                    self.finishPoll(snapshot, failures: failures, sampledAt: (asked + answered) / 2)
                }
            }
        }
    }

    private func finishPoll(_ snapshot: PlayerSnapshot, failures: [String], sampledAt: TimeInterval) {
        if failures != lastLoggedFailures {
            for failure in failures { LyricsLog.write("Reader failed: \(failure)") }
            lastLoggedFailures = failures
        }
        if snapshot.errorCode == nil, snapshot.state != .notRunning, snapshot.method != lastLoggedMethod {
            LyricsLog.write("Reading Music position with \(snapshot.method)")
            lastLoggedMethod = snapshot.method
        }
        handleScript(snapshot, sampledAt: sampledAt)
    }

    private func handleScript(_ snapshot: PlayerSnapshot, sampledAt: TimeInterval) {
        if let code = snapshot.errorCode {
            if code != lastLoggedError {
                LyricsLog.write("Music script error \(code): \(snapshot.errorMessage ?? "no message")")
                lastLoggedError = code
            }
            scriptWorking = false
            if code != MusicBridge.notAuthorized {
                pollPausedUntil = Date().addingTimeInterval(4)
            }
            if code == MusicBridge.notAuthorized {
                permissionStatus = OSStatus(code)
                needsPermission = true
            }
            scriptError = code == MusicBridge.notAuthorized ? nil : code
            // Keep whatever the notifications told us; just keep the line moving.
            updateIndex()
            return
        }
        if lastLoggedError != nil {
            LyricsLog.write("Music script working again")
            lastLoggedError = nil
        }
        scriptWorking = true
        needsPermission = false
        scriptError = nil
        apply(snapshot, sampledAt: sampledAt)
    }

    /// Fallback when AppleScript isn't allowed or isn't answering: Music's broadcast
    /// has the song and play state but no position, so timing starts from when the
    /// song started (or resumed).
    private func handlePlayerInfo(_ info: [AnyHashable: Any]?) {
        lastPlayerInfoAt = LyricsClock.now
        defer { pollNow() }
        guard let info else { return }
        let stateText = (info["Player State"] as? String ?? "").lowercased()
        // The broadcast arrives the instant you hit pause or play, well before the next
        // poll, so use it for the play state right away (this is what hides the card).
        if scriptWorking, track != nil {
            switch stateText {
            case "playing": if playback != .playing { anchorTime = LyricsClock.now; setPlayback(.playing); updateIndex() }
            case "paused":
                if playback == .playing { anchorPosition = playbackPosition; anchorTime = LyricsClock.now }
                setPlayback(.paused); updateIndex()
            default: break
            }
        }
        let title = info["Name"] as? String ?? ""
        LyricsLog.write("Music notification: \(stateText) \"\(title)\"")
        // When a full reader works it already knows the song. The position-only
        // reader doesn't, so the notification supplies the song name there.
        guard !scriptWorking || lastLoggedMethod == "AppleScript (position only)" else { return }

        let state: PlaybackState
        switch stateText {
        case "playing": state = .playing
        case "paused": state = .paused
        default: state = .stopped
        }
        let totalTime = (info["Total Time"] as? NSNumber)?.doubleValue ?? 0
        let newTrack = TrackInfo(
            persistentID: (info["PersistentID"] as? NSNumber)?.stringValue ?? "",
            title: title,
            artist: info["Artist"] as? String ?? "",
            album: info["Album"] as? String ?? "",
            duration: totalTime / 1000
        )
        let position = newTrack.key == track?.key ? playbackPosition : 0
        apply(PlayerSnapshot(state: state, track: title.isEmpty ? nil : newTrack, position: position), sampledAt: LyricsClock.now)
    }

    private func apply(_ snapshot: PlayerSnapshot, sampledAt: TimeInterval = LyricsClock.now) {
        let isActive = snapshot.state == .playing || snapshot.state == .paused
        // Some readers only know the position; keep the song we already have.
        let resolvedTrack = snapshot.track ?? (isActive ? track : nil)
        guard isActive, let newTrack = resolvedTrack else {
            setPlayback(snapshot.state == .notRunning ? .notRunning : .stopped)
            clearTrack()
            return
        }

        if newTrack.key != track?.key {
            LyricsLog.write("Now \(snapshot.state == .playing ? "playing" : "paused"): \(newTrack.title) by \(newTrack.artist) at \(Int(snapshot.position))s")
            track = newTrack
            hasSeenTrack = true
            trackOffset = settings.offset(for: newTrack.key)
            anchorPosition = measuredPosition(snapshot, sampledAt: sampledAt)
            anchorTime = LyricsClock.now
            setPlayback(snapshot.state)
            loadLyrics(for: newTrack)
        } else {
            let stateChanged = snapshot.state != playback
            let measured = measuredPosition(snapshot, sampledAt: sampledAt)
            let drift = measured - playbackPosition
            if stateChanged || abs(drift) > 0.3 {
                // A seek, or play/pause: jump straight to the truth.
                anchorPosition = measured
                anchorTime = LyricsClock.now
            } else if abs(drift) > 0.015 {
                // Small wobble from Apple event timing: ease toward the truth instead of
                // snapping, so the clock never jitters back and forth.
                anchorPosition = playbackPosition + drift * 0.4
                anchorTime = LyricsClock.now
            }
            if stateChanged { setPlayback(snapshot.state) }
            if newTrack.duration > 0, track?.duration == 0 {
                track = newTrack
            }
        }

        if status == .offline, let retryAfter, Date() > retryAfter, let track {
            loadLyrics(for: track)
        }
        updateIndex()
    }

    /// Where Music is right now, given a position it reported at `sampledAt`.
    private func measuredPosition(_ snapshot: PlayerSnapshot, sampledAt: TimeInterval) -> TimeInterval {
        snapshot.state == .playing ? snapshot.position + max(0, LyricsClock.now - sampledAt) : snapshot.position
    }

    private func setPlayback(_ state: PlaybackState) {
        if playback != state {
            playback = state
            idleTask?.cancel()
            if state == .playing {
                isIdle = false
            } else {
                idleTask = Task {
                    try? await Task.sleep(nanoseconds: Self.idleDelay)
                    guard !Task.isCancelled else { return }
                    isIdle = true
                }
            }
        }
        if lastLoggedPlayback != state {
            LyricsLog.write("Playback: \(state)")
            lastLoggedPlayback = state
        }
    }

    private func clearTrack() {
        guard track != nil else { return }
        lyricsTask?.cancel()
        lineTimer?.invalidate()
        withAnimation(Motion.line) {
            track = nil
            lines = []
            currentIndex = nil
            status = .idle
            source = nil
        }
    }

    // MARK: - Lyrics

    private func loadLyrics(for track: TrackInfo, forceRefresh: Bool = false) {
        lyricsTask?.cancel()
        withAnimation(Motion.line) {
            lines = []
            currentIndex = nil
            source = nil
            status = .searching
        }
        retryAfter = nil

        lyricsTask = Task {
            let result = await provider.lyrics(for: track, forceRefresh: forceRefresh)
            guard !Task.isCancelled, self.track?.key == track.key else { return }
            applyLyrics(result, for: track)
        }
    }

    private func applyLyrics(_ result: LookupResult, for track: TrackInfo) {
        withAnimation(Motion.line) {
            setLyrics(result, for: track)
        }
        LyricsLog.write("Lyrics for \(track.title): \(status.label), \(lines.count) lines")
        updateIndex()
    }

    private func setLyrics(_ result: LookupResult, for track: TrackInfo) {
        switch result {
        case .found(let payload):
            source = payload.source
            let parsed = LRCParser.parse(payload.synced ?? "")
            let estimated = LRCParser.estimated(plain: payload.plain ?? "", duration: track.duration)
            if !parsed.isEmpty {
                lines = parsed
                status = .synced
            } else if payload.instrumental {
                lines = []
                status = .instrumental
            } else if !estimated.isEmpty {
                lines = estimated
                status = .estimated
            } else {
                lines = []
                status = .noLyrics
            }
        case .notFound:
            lines = []
            status = .noLyrics
        case .failed:
            lines = []
            status = .offline
            retryAfter = Date().addingTimeInterval(30)
        }
    }

    private func updateIndex() {
        guard !lines.isEmpty else {
            lineTimer?.invalidate()
            if currentIndex != nil { currentIndex = nil }
            return
        }
        let index = lines.lineIndex(at: playbackPosition + trackOffset + Self.lead)
        if index != currentIndex {
            // The next line glides up; a seek of more than one line uses a quicker move.
            let isNextLine = index == (currentIndex ?? -1) + 1
            withAnimation(isNextLine ? Motion.line : Motion.jump) {
                currentIndex = index
            }
        }
        scheduleNextLine()
    }

    /// Fires a timer at the exact moment the next line starts, instead of checking
    /// a few times a second. Rescheduled on every poll, seek, play and nudge.
    private func scheduleNextLine() {
        lineTimer?.invalidate()
        lineTimer = nil
        guard isPlaying else { return }
        let next = (currentIndex ?? -1) + 1
        guard next < lines.count else { return }
        let now = playbackPosition + trackOffset + Self.lead
        let wait = max(0.005, lines[next].time - now)
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateIndex() }
        }
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
        lineTimer = timer
    }

    // MARK: - What the overlay shows

    /// The big line. Before the first line it's a music note.
    var currentText: String {
        guard let index = currentIndex, index < lines.count else { return "♪" }
        let text = lines[index].text
        return text.isEmpty ? "♪" : text
    }

    /// The upcoming line, shown smaller and dimmer.
    var nextText: String? {
        guard !lines.isEmpty else { return nil }
        let nextIndex = (currentIndex ?? -1) + 1
        guard nextIndex < lines.count else { return nil }
        let text = lines[nextIndex].text
        return text.isEmpty ? nil : text
    }

    /// What the card says when there are no lyric lines to show.
    var placeholder: (title: String, detail: String?) {
        if needsPermission && track == nil {
            return ("Allow Last.fm to control Music", "Settings > Lyrics > Allow Access to Music")
        }
        if let code = scriptError, track == nil {
            return ("Can't read Apple Music", Self.describe(code))
        }
        guard let track else {
            switch playback {
            case .notRunning: return ("Waiting for Apple Music", "Open Music and play a song")
            default: return ("Nothing playing", "Play a song in Music")
            }
        }
        let detail: String
        switch status {
        case .searching: detail = "Looking for lyrics…"
        case .noLyrics: detail = "No lyrics found for this song"
        case .offline: detail = "Can't reach the lyrics service right now"
        case .instrumental: detail = "Instrumental"
        default: detail = track.artist
        }
        return (track.title, detail)
    }

    /// Small footer under the lyrics, if any.
    var footnote: String? {
        if status == .estimated { return "approximate timing" }
        if needsPermission { return "allow Music access for exact timing" }
        if scriptError != nil { return "Music isn't answering, timing may drift" }
        return nil
    }

    static func describe(_ code: Int) -> String {
        switch code {
        case -1712: return "Music didn't answer (error -1712). Look for a permission prompt."
        case -600: return "Music isn't responding (error -600)"
        case -1728, -1719: return "Music has no current track (error \(code))"
        case -1: return "The Music script didn't load. Check the log."
        default: return "AppleScript error \(code). Check the log."
        }
    }
}

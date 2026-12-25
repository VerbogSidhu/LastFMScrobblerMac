import AppKit
import SwiftUI

/// Monotonic clock (seconds since boot). Unlike `Date()`, it never jumps when the
/// system time syncs, so the lyrics clock can't hiccup.
enum LyricsClock {
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// Watches Apple Music or Cider, loads lyrics, and works out which line is current.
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

        /// With "Hide when there are no lyrics" on, the card stays hidden in these states:
        /// nothing was found, it's an instrumental, or we're still looking (so a song
        /// without lyrics doesn't flash "Looking for lyrics…" before vanishing).
        /// Offline stays visible so you know why nothing shows.
        var hidesCardWithoutLyrics: Bool {
            switch self {
            case .noLyrics, .instrumental, .searching: return true
            case .idle, .synced, .estimated, .offline: return false
            }
        }

        /// True when the lines are plain lyrics spread across the song at guessed times.
        /// With "Hide when timing is approximate" on, the card stays hidden in this state.
        var hasApproximateTiming: Bool { self == .estimated }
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
    /// Which player the overlay is following right now: "music" or "cider".
    @Published private(set) var activeSourceID: String?
    /// CiderBridge error code (apiOff, unauthorized, badReply) while Cider is the source.
    @Published private(set) var ciderError: Int?
    /// Last thing Music told us about playing, from its broadcast or a poll. In
    /// Automatic mode this decides whether Music should take over from a paused Cider.
    private var musicSaysPlaying = false
    private var ciderPausedUntil = Date.distantPast
    /// When Cider first gave a bad answer (error, or nothing loaded) in the current run
    /// of bad answers. Short blips are ignored so the card doesn't clear and reload.
    private var ciderBadSince: Date?
    /// Consecutive "paused" answers from Cider while we think it's playing. Cider's
    /// is-playing can blink false while buffering, so one answer isn't enough.
    private var ciderPausedVotes = 0
    /// How coarse Cider's reported position is. MusicKit JS hands back whole seconds,
    /// so until a fractional value shows up we assume 1 s steps (see apply).
    private var ciderPositionStep: TimeInterval = 1.0
    /// How long Cider may misbehave before we believe it (or switch to Music).
    private static let ciderGrace: TimeInterval = 3
    private var lastLoggedCiderError: Int?
    /// After a failed read, wait a few seconds before asking Music again, so a busy
    /// or stuck Music can't keep freezing the app once a second.
    private var pollPausedUntil = Date.distantPast
    private var idleTask: Task<Void, Never>?
    /// Short enough that pausing feels instant, long enough that a quick pause/play
    /// (or a track change, which briefly reports "paused") doesn't flicker the card.
    private static let idleDelay: UInt64 = 450_000_000

    let settings: OverlaySettings
    private let bridge = MusicBridge()
    private let cider = CiderBridge()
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

        LyricsLog.write("Watching \(settings.player.label) (Music running: \(bridge.isMusicRunning), Cider running: \(cider.isRunning))")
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

    /// From the Player picker in Settings > Lyrics.
    func setPlayer(_ choice: PlayerChoice) {
        guard settings.player != choice else { return }
        settings.player = choice
        LyricsLog.write("Player set to \(choice.label)")
        ciderPausedUntil = .distantPast
        pollNow()
    }

    /// From the Cider app token field in Settings > Lyrics.
    func setCiderToken(_ token: String) {
        settings.ciderToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        ciderPausedUntil = .distantPast
        lastLoggedCiderError = nil
        pollNow()
    }

    /// Name of the player we're following, or what we're waiting for.
    var activeSourceName: String {
        switch activeSourceID {
        case "cider": return cider.displayName
        case "music": return bridge.displayName
        default: return settings.player == .auto ? "Apple Music or Cider" : settings.player.label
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

    // MARK: - Picking a player

    /// Routes each poll. Automatic: if Cider is open, ask it first (it's a cheap local
    /// HTTP call with no permission prompt) and use Music only when Cider isn't playing
    /// and Music might be. Forced choices read only that player.
    private func pollNow() {
        // With the card hidden there's nothing to time, so don't ask either player twice
        // a second. The 0.5 s timer picks things straight back up when the card is shown.
        guard settings.isVisible else { return }
        switch settings.player {
        case .music:
            pollMusic()
        case .cider:
            pollCider(fallBackToMusic: false)
        case .auto:
            if cider.isRunning {
                pollCider(fallBackToMusic: true)
            } else {
                pollMusic()
            }
        }
    }

    private func setActiveSource(_ id: String) {
        guard activeSourceID != id else { return }
        LyricsLog.write("Following \(id == "cider" ? cider.displayName : bridge.displayName)")
        activeSourceID = id
        lastLoggedMethod = ""
        if id == "cider" {
            scriptWorking = false
            scriptError = nil
        } else {
            ciderError = nil
            lastLoggedCiderError = nil
        }
    }

    /// In Automatic mode, whether Music should win over what Cider just reported.
    private func shouldPreferMusic(over snapshot: PlayerSnapshot) -> Bool {
        guard bridge.isMusicRunning else { return false }
        if snapshot.errorCode == nil, snapshot.state == .playing { return false }
        // Already on Cider: only hand over when Music is actually playing, or Cider has
        // been unusable for a few seconds. Switching on every blip made the lyrics
        // flip between the two players.
        if activeSourceID == "cider" {
            if musicSaysPlaying { return true }
            if snapshot.errorCode == nil, snapshot.track != nil { return false }
            guard let since = ciderBadSince else { return false }
            return Date().timeIntervalSince(since) > Self.ciderGrace
        }
        return true
    }

    // MARK: - Cider

    private func pollCider(fallBackToMusic: Bool) {
        guard Date() >= ciderPausedUntil else {
            if fallBackToMusic, bridge.isMusicRunning, activeSourceID != "cider" {
                pollMusic()
            } else {
                updateIndex()
            }
            return
        }
        guard !pollInFlight else { return }
        pollInFlight = true
        let cider = self.cider
        bridgeQueue.async { [weak self] in
            let asked = LyricsClock.now
            let snapshot = cider.snapshot()
            let answered = LyricsClock.now
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pollInFlight = false
                    let bad = snapshot.errorCode != nil || snapshot.track == nil
                    if bad {
                        if self.ciderBadSince == nil { self.ciderBadSince = Date() }
                    } else {
                        self.ciderBadSince = nil
                    }
                    if fallBackToMusic, self.shouldPreferMusic(over: snapshot) {
                        self.pollMusic()
                        return
                    }
                    self.finishCiderPoll(snapshot, sampledAt: (asked + answered) / 2)
                }
            }
        }
    }

    private func finishCiderPoll(_ snapshot: PlayerSnapshot, sampledAt: TimeInterval) {
        let wasCider = activeSourceID == "cider"
        setActiveSource("cider")
        // A short run of bad answers while a Cider song is showing: keep the song and
        // keep the clock running rather than clearing the card and reloading lyrics.
        if wasCider, track != nil, let since = ciderBadSince,
           Date().timeIntervalSince(since) <= Self.ciderGrace {
            if let code = snapshot.errorCode, code != lastLoggedCiderError {
                LyricsLog.write("Cider blip \(code): \(snapshot.errorMessage ?? "no message"), keeping the song")
                lastLoggedCiderError = code
            }
            updateIndex()
            return
        }
        if let code = snapshot.errorCode {
            if code != lastLoggedCiderError {
                LyricsLog.write("Cider error \(code): \(snapshot.errorMessage ?? "no message")")
                lastLoggedCiderError = code
            }
            let open = cider.isRunning
            // Closed Cider isn't an error, it's just closed.
            ciderError = open ? code : nil
            // Don't hammer a port nobody is listening on.
            if code == CiderBridge.apiOff { ciderPausedUntil = Date().addingTimeInterval(2) }
            apply(PlayerSnapshot(state: open ? .stopped : .notRunning, track: nil, position: 0))
            return
        }
        if lastLoggedCiderError != nil {
            LyricsLog.write("Cider API working again")
            lastLoggedCiderError = nil
        }
        ciderError = nil
        if snapshot.method != lastLoggedMethod {
            LyricsLog.write("Reading position with \(snapshot.method)")
            lastLoggedMethod = snapshot.method
        }
        var snapshot = snapshot
        // Debounce pauses: believe "paused" on the second answer in a row, unless it's
        // a different song (then there's nothing to protect).
        if snapshot.state == .paused, playback == .playing, snapshot.track?.key == track?.key {
            ciderPausedVotes += 1
            if ciderPausedVotes < 2 { snapshot.state = .playing }
        } else {
            ciderPausedVotes = 0
        }
        // Learn the position's resolution: one fractional value means it isn't whole seconds.
        if snapshot.position.truncatingRemainder(dividingBy: 1) > 0.001, ciderPositionStep != 0.1 {
            LyricsLog.write("Cider reports fractional positions")
            ciderPositionStep = 0.1
        }
        apply(snapshot, sampledAt: sampledAt, positionStep: ciderPositionStep)
    }

    // MARK: - Apple Music polling

    private func pollMusic() {
        setActiveSource("music")
        guard bridge.isMusicRunning else {
            musicSaysPlaying = false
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
        if snapshot.errorCode == nil { musicSaysPlaying = snapshot.state == .playing }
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
        musicSaysPlaying = stateText == "playing"
        // While following Cider, Music's broadcasts only matter for switching over,
        // which the poll in the defer above decides.
        guard activeSourceID != "cider" else { return }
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

    /// `positionStep`: how coarse the reported position is. 0 for Music (exact). For
    /// Cider it's about 1 s: a reported 42 means "somewhere in 42.0 to 43.0", so the
    /// clock is only corrected when it leaves that window. Snapping to every coarse
    /// value used to drag the clock back and forth across line boundaries.
    private func apply(_ snapshot: PlayerSnapshot, sampledAt: TimeInterval = LyricsClock.now, positionStep: TimeInterval = 0) {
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
            anchorPosition = measuredPosition(snapshot, sampledAt: sampledAt) + positionStep / 2
            anchorTime = LyricsClock.now
            setPlayback(snapshot.state)
            loadLyrics(for: newTrack)
        } else if positionStep > 0 {
            let stateChanged = snapshot.state != playback
            let low = measuredPosition(snapshot, sampledAt: sampledAt)
            // Plus a little slack for Cider's own update lag (its value trails the music).
            let high = low + positionStep + 0.25
            let now = playbackPosition
            if abs(now - low) > 2.5 && abs(now - high) > 2.5 {
                // A real seek.
                anchorPosition = low + positionStep / 2
                anchorTime = LyricsClock.now
            } else if now < low - 0.05 {
                // Behind the window: catch up to its start.
                anchorPosition = low
                anchorTime = LyricsClock.now
            } else if now > high + 0.05 {
                // Ahead of the window: drop back to its end, no further.
                anchorPosition = high
                anchorTime = LyricsClock.now
            } else if stateChanged {
                // Play/pause inside the window: freeze or restart where we are.
                anchorPosition = now
                anchorTime = LyricsClock.now
            }
            if stateChanged { setPlayback(snapshot.state) }
            if newTrack.duration > 0, track?.duration == 0 {
                track = newTrack
            }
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
        if activeSourceID == "cider" {
            if let code = ciderError, track == nil {
                return Self.describeCider(code)
            }
            if track == nil {
                if playback == .notRunning { return ("Waiting for Cider", "Open Cider and play a song") }
                return ("Nothing playing", "Play a song in Cider")
            }
        }
        if needsPermission && track == nil {
            return ("Allow Last.fm to control Music", "Settings > Lyrics > Allow Access to Music")
        }
        if let code = scriptError, track == nil {
            return ("Can't read Apple Music", Self.describe(code))
        }
        guard let track else {
            switch playback {
            case .notRunning:
                if settings.player == .auto { return ("Waiting for Apple Music or Cider", "Open one and play a song") }
                return ("Waiting for Apple Music", "Open Music and play a song")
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
        if activeSourceID == "cider" { return nil }
        if needsPermission { return "allow Music access for exact timing" }
        if scriptError != nil { return "Music isn't answering, timing may drift" }
        return nil
    }

    /// What to show when Cider is open but its API isn't usable.
    /// GUESS: the setting names below come from Cider 2's docs and forum posts; check
    /// them against your Cider version.
    static func describeCider(_ code: Int) -> (title: String, detail: String?) {
        switch code {
        case CiderBridge.apiOff:
            return ("Cider's API is off", "Turn it on in Cider > Settings > Connectivity")
        case CiderBridge.unauthorized:
            return ("Cider wants an app token", "Settings > Lyrics > Cider app token")
        default:
            return ("Can't read Cider", "Unexpected reply from Cider's API. Check the lyrics log.")
        }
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

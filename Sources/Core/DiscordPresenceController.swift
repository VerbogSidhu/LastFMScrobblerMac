import Combine
import Foundation

/// Mirrors the monitor's current track to Discord. Off until the user turns it on.
@MainActor
final class DiscordPresenceController: ObservableObject {
    enum Status: Equatable { case off, needsApplicationID, waiting, sent(String), failed(String) }

    @Published private(set) var status: Status = .off
    @Published private(set) var isEnabled: Bool
    @Published private(set) var applicationID: String

    typealias ArtworkLookup = @Sendable (_ artist: String, _ album: String, _ track: String) async -> String?

    private let defaults: UserDefaults
    private let makeTransport: @MainActor () -> DiscordPresenceTransport?
    private let lookUpArtwork: ArtworkLookup
    private let updateDelay: TimeInterval
    private let resendInterval: TimeInterval
    private var transport: DiscordPresenceTransport?
    private weak var monitor: ScrobbleMonitor?
    private var subscription: AnyCancellable?
    private var callbackTimer: Timer?
    private var shown: DiscordPresence?
    private var lastSent = Date.distantPast
    private var updateID = 0
    private var artworkTask: Task<Void, Never>?
    private var artworkKey: [String]?
    private var artworkURL: String?

    init(defaults: UserDefaults = .standard,
         updateDelay: TimeInterval = 1,
         resendInterval: TimeInterval = 30,
         makeTransport: @escaping @MainActor () -> DiscordPresenceTransport? = { DiscordSDK.makeTransport() },
         lookUpArtwork: @escaping ArtworkLookup = { artist, album, track in
             // A release online catalogs do not carry yet uses its bundled cover instead.
             if let local = LocalCoverService.url(artist: artist, album: album, title: track) { return local }
             // Not through ArtworkResolver: it drops the song title, which same-named releases need.
             return await ArtistImageService.shared.fetchAlbumCover(artist: artist, album: album, track: track)
         }) {
        self.defaults = defaults
        self.updateDelay = updateDelay
        self.resendInterval = resendInterval
        self.makeTransport = makeTransport
        self.lookUpArtwork = lookUpArtwork
        isEnabled = defaults.bool(forKey: "discord_presence_enabled")
        applicationID = defaults.string(forKey: "discord_application_id") ?? ""
    }

    deinit { callbackTimer?.invalidate() }

    /// Application IDs are Discord snowflakes: 17 to 20 digits.
    static func parseApplicationID(_ value: String) -> UInt64? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (17...20).contains(trimmed.count), trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return UInt64(trimmed)
    }

    func start(monitor: ScrobbleMonitor) {
        self.monitor = monitor
        // Waiting for a quiet moment also keeps fast skipping under Discord's update rate limit.
        subscription = monitor.objectWillChange
            .debounce(for: .seconds(updateDelay), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
        refresh()
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        defaults.set(enabled, forKey: "discord_presence_enabled")
        refresh()
    }

    func setApplicationID(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != applicationID else { return }
        applicationID = trimmed
        defaults.set(trimmed, forKey: "discord_application_id")
        clear()
        refresh()
    }

    func refresh() {
        guard let monitor else { return }
        guard isEnabled else { stop(.off); return }
        guard let id = Self.parseApplicationID(applicationID) else { stop(.needsApplicationID); return }
        guard monitor.isPlaying, let title = monitor.currentTrackName,
              var presence = DiscordPresence(title: title, artist: monitor.currentArtist ?? "",
                                             position: monitor.currentPosition,
                                             duration: monitor.currentDuration, sampledAt: monitor.positionSampledAt)
        else { clear(); setStatus(.waiting); return }

        presence.artworkURL = artwork(for: monitor, title: title)
        if let shown, presence.isShown(by: shown) {
            // The SDK loses the presence when Discord opens or restarts after it was sent, and does
            // not say so. Sending the same card again now and then brings it back.
            guard Date().timeIntervalSince(lastSent) >= resendInterval else { return }
            presence = shown
        }
        if transport == nil { transport = makeTransport() }
        guard let transport else { setStatus(.failed("This build does not include the Discord Social SDK.")); return }
        startCallbacks()
        shown = presence
        lastSent = Date()
        updateID += 1
        let update = updateID
        transport.update(presence, applicationID: id) { [weak self] error in
            guard let self, update == self.updateID else { return }
            if let error {
                self.shown = nil // The next track or position change tries again.
                self.setStatus(.failed(error))
            } else {
                self.setStatus(.sent(title))
            }
        }
    }

    /// The monitor usually has a cover extracted from Apple Music, a file only this Mac can read.
    /// Discord needs a public address, so look one up; the card is updated when it arrives.
    private func artwork(for monitor: ScrobbleMonitor, title: String) -> String? {
        let artist = monitor.currentArtist ?? "", album = monitor.currentAlbumName ?? ""
        let key = [artist, album, title]
        if key != artworkKey {
            artworkTask?.cancel()
            artworkKey = key
            artworkURL = nil
            let lookUp = lookUpArtwork
            artworkTask = Task { [weak self] in
                let found = DiscordPresence.artwork(await lookUp(artist, album, title))
                guard !Task.isCancelled, let self, self.artworkKey == key, let found else { return }
                self.artworkURL = found
                self.refresh()
            }
        }
        return artworkURL
    }

    private func clear() {
        updateID += 1
        artworkTask?.cancel(); artworkKey = nil; artworkURL = nil
        guard shown != nil else { return }
        shown = nil
        transport?.clear()
    }

    private func stop(_ status: Status) {
        clear()
        callbackTimer?.invalidate(); callbackTimer = nil
        setStatus(status)
    }

    private func setStatus(_ value: Status) { if status != value { status = value } }

    private func startCallbacks() {
        guard callbackTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.transport?.runCallbacks() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        callbackTimer = timer
    }
}

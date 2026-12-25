import SwiftUI
import Combine

/// Everything on screen comes from plays stored on this Mac (`ScrobbleStatsManager`), because
/// Last.fm now answers every read method for non-Pro API keys with an error. Only scrobbling and
/// now-playing updates still talk to Last.fm, through `ScrobbleMonitor`.
@MainActor
final class AppState: ObservableObject {
    /// How many of the newest local plays the Recent tab shows.
    static let recentLimit = 20

    @Published private(set) var recentTracks: [RecentTrack] = []
    @Published private(set) var libraryTotals = LibraryTotals(plays: 0, uniqueArtists: 0, uniqueAlbums: 0, uniqueTracks: 0, earliest: nil)
    @Published var selectedTab: SidebarTab = .recent
    @Published var accentColorName = UserDefaults.standard.string(forKey: "accent_color") ?? "red"
    @Published var inspectorEntity: InspectorEntity?
    @Published var showManualScrobble = false
    @Published var showShareCard = false
    @Published var showSettings = false
    /// True only while a refresh is running.
    @Published private(set) var isLoading = false
    /// Increases on every manual refresh, so open screens re-run their local queries.
    @Published private(set) var refreshGeneration = 0

    let scrobbleMonitor: ScrobbleMonitor
    let statsManager: ScrobbleStatsManager
    /// The picture the user chose for the connected account (Last.fm no longer provides one).
    let profilePictures: ProfilePictureStore
    let discordPresence: DiscordPresenceController
    private let openURL: (URL) -> Void
    /// The floating lyrics card (formerly the separate Lyrics Overlay app).
    let lyricsSettings: OverlaySettings
    let lyrics: LyricsController
    private var lyricsPanel: PanelController?
    private var subscriptions = Set<AnyCancellable>()
    private var refreshTimer: Timer?
    private var totalsTask: Task<Void, Never>?
    /// Plays hidden from the Recent list this session. Nothing is deleted from the stored history.
    private var hiddenRecordIDs = Set<UUID>()
    private var started = false

    var accentColor: Color { DS.Colors.color(for: accentColorName) }

    /// The menu bar and its popover read these straight from the store; they are refreshed when plays
    /// change and by the one-minute tick, so "Today" rolls over at midnight.
    var menuBarTodayCount: Int { statsManager.todayCount }
    var menuBarWeekCount: Int { statsManager.weekCount }
    var menuBarMonthCount: Int { statsManager.monthCount }

    /// Tests pass isolated instances; the app uses the defaults.
    init(scrobbleMonitor: ScrobbleMonitor? = nil,
         statsManager: ScrobbleStatsManager? = nil,
         profilePictures: ProfilePictureStore? = nil,
         discordPresence: DiscordPresenceController? = nil,
         openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        let monitor = scrobbleMonitor ?? ScrobbleMonitor()
        let stats = statsManager ?? ScrobbleStatsManager()
        self.scrobbleMonitor = monitor
        self.statsManager = stats
        self.profilePictures = profilePictures ?? ProfilePictureStore()
        self.discordPresence = discordPresence ?? DiscordPresenceController()
        self.openURL = openURL
        let lyricsSettings = OverlaySettings()
        self.lyricsSettings = lyricsSettings
        lyrics = LyricsController(settings: lyricsSettings)
        monitor.statsManager = stats
        // The monitor changes about every five seconds while playing; nothing here is recomputed for that.
        monitor.objectWillChange
            .debounce(for: .milliseconds(16), scheduler: DispatchQueue.main)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &subscriptions)
        stats.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &subscriptions)
        // `revision` is assigned after the stored plays change, so the queries below see the new data.
        stats.$revision
            .dropFirst()
            .sink { [weak self] _ in self?.reloadLocalData() }
            .store(in: &subscriptions)
        reloadLocalData()
    }

    deinit { refreshTimer?.invalidate() }

    func startup() {
        guard !started else { return }
        started = true
        scrobbleMonitor.setup()
        discordPresence.start(monitor: scrobbleMonitor)
        if scrobbleMonitor.authStatus == .authenticated {
            // Existing installations should not be forced through onboarding again.
            UserDefaults.standard.set(true, forKey: "lastfm_setup_complete")
            scrobbleMonitor.startMonitoring()
        }
        startLyrics()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.statsManager.refreshCounts() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    /// The overlay keeps its own fast Apple Music reader (twice a second) because
    /// lyric timing needs far finer position data than the 5 second scrobble poll.
    private func startLyrics() {
        LyricsLog.start()
        lyricsPanel = PanelController(lyrics: lyrics, settings: lyricsSettings)
        lyrics.start()
    }

    func setAccentColor(_ name: String) {
        accentColorName = name
        UserDefaults.standard.set(name, forKey: "accent_color")
    }

    /// Reads the newest plays now and the library totals in the background.
    @discardableResult
    func reloadLocalData() -> Task<Void, Never> {
        // Hidden plays are skipped, so ask for enough extra rows to still fill the list.
        let records = statsManager.recentRecords(limit: Self.recentLimit + hiddenRecordIDs.count)
        recentTracks = records.filter { !hiddenRecordIDs.contains($0.id) }.prefix(Self.recentLimit).map(RecentTrack.init(record:))
        return reloadLibraryTotals()
    }

    @discardableResult
    func reloadLibraryTotals() -> Task<Void, Never> {
        totalsTask?.cancel()
        let manager = statsManager
        let task = Task { [weak self] in
            let totals = await Task.detached(priority: .utility) { manager.libraryTotals() }.value
            guard !Task.isCancelled else { return }
            self?.libraryTotals = totals
        }
        totalsTask = task
        return task
    }

    /// The refresh button and ⌘R: reloads the local views and counts, and retries plays waiting in the
    /// offline queue. `isLoading` is true only until that work has finished.
    func loadAll() {
        guard !isLoading else { return }
        isLoading = true
        refreshGeneration &+= 1
        statsManager.refreshCounts()
        let totals = reloadLocalData()
        let delivery = scrobbleMonitor.retryQueuedPlays()
        Task { [weak self] in
            await totals.value
            await delivery?.value
            self?.isLoading = false
        }
    }

    /// Hides one play from the Recent list for this session and opens the Last.fm library page, where
    /// the play can be deleted. The play stays in the history stored on this Mac.
    func removeRecentTrack(id: UUID, openLibraryWeb: Bool = true) {
        hiddenRecordIDs.insert(id)
        recentTracks.removeAll { $0.id == id }
        if openLibraryWeb, let url = LastFMLinks.library(username: accountName) { openURL(url) }
    }

    /// The account Last.fm authenticated, or empty when not connected.
    var accountName: String { scrobbleMonitor.authenticatedUsername ?? "" }
}

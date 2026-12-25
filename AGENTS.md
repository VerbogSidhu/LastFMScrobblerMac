# AGENTS.md

> Complete reference manual and instructions for AI agents and engineers working on **LastFMSwift**.

---

## 1. Project Overview

**LastFMSwift** is a native macOS 13+ (Ventura or later) application built in pure SwiftUI and AppKit. It performs lightweight, automatic scrobbling for tracks playing in Apple Music, manages offline queues, and shows recent plays, top charts, stats and reports computed locally from the plays it recorded (Last.fm no longer serves that data to free API keys; see section 10).

- **No Electron, no web wrappers**: 100% native SwiftUI, Apple `Charts`, and system materials.
- **Username**: `verbog` on Last.fm.
- **Bundle Identifier**: `com.verbog.lastfm`.

---

## 2. Build, Run & Deployment Instructions

### Build and package

Use the shared scripts so the compiler, SDK, and local caches stay consistent:

```bash
./scripts/test.sh
./scripts/build-app.sh
```

The scripts prefer the installed Command Line Tools and macOS 26.5 SDK on this development Mac. Explicit `DEVELOPER_DIR` and `SDKROOT` values take priority. On other Macs they use the selected toolchain and SDK.

The default package is an optimized release build at `.build/LastFM.app`, plus a versioned architecture-labeled ZIP, SHA-256 checksum, and build record. `Info.plist` is the source of version/build metadata. The default signature is ad hoc for local testing; Developer ID signing and notarization are separate distribution gates documented in `docs/release-v1.00.md`.

Install or preview the complete packaged app. Do not replace just the executable in an existing signed bundle, because that invalidates its signature.

---

## 3. Modular Codebase Architecture

All source code lives under `Sources/` and is strictly partitioned into domain-specific modules:

```
Sources/
├── App/                         # Application lifecycle & entry points
│   ├── LastFMApp.swift          # @main App entry point & MenuBarExtra definition
│   ├── AppState.swift           # @MainActor ObservableObject coordinating global state
│   ├── SidebarTab.swift         # Sidebar navigation enum
│   └── AppCommands.swift        # Menu commands and keyboard shortcuts
│
├── Core/                        # Hardware, OS integration & background logic
│   ├── MusicDetector.swift      # AppleScript bridge to Apple Music (detect, play/pause, next/prev)
│   ├── ScrobbleMonitor.swift    # Background state machine, polling loop, threshold calculation
│   ├── OfflineScrobbleQueue.swift # JSON disk persistence for offline scrobbles
│   ├── DiskImageCache.swift     # Local filesystem caching for network artwork
│   └── ProfilePictureStore.swift # User-chosen per-account avatar (downscaled local copy, stale-safe; shown by Components/ProfileAvatarView)
│
├── Lyrics/                      # Floating lyrics card (merged from the LyricsOverlay app)
│   ├── LyricsController.swift   # Own fast Music reader (0.5 s poll + playerInfo), line timing
│   ├── MusicBridge.swift        # ScriptingBridge, then AppleScript fallbacks, off the main thread
│   ├── LyricsProvider.swift     # ~/Music/Lyrics .lrc, disk cache, then LRCLIB
│   ├── LRCParser.swift, OverlayPanel.swift, OverlayView.swift, OverlaySettings.swift (lyrics_* defaults), LyricsLog.swift
│
├── Models/                      # Data structures & serialization
│   ├── DomainModels.swift       # App models (RecentTrack, TopArtist, TopAlbum, TopTrack, StatsPeriod)
│   ├── ScrobbleStats.swift      # Local play store (the app's only data source) + local queries: tops, totals, streak, artist/album detail, stats snapshot
│   ├── ListeningReport.swift    # Aggregate report generation from local records
│   └── LastFMLinks.swift        # Last.fm / Apple Music URLs from names
│
├── Services/                    # Networking & API integrations
│   ├── ScrobbleService.swift    # Authenticated API client (MD5 signed: scrobble, now playing, session)
│   ├── ArtistImageService.swift # Deezer artist photos and album covers, cached on disk
│   └── ArtworkResolver.swift    # Deduplicated, rate-limited artwork lookups for visible rows
│
└── UI/                          # User interface presentation layer
    ├── DesignSystem/            # Shared visual primitives & design tokens
    │   ├── DSTokens.swift       # DS.Colors (accent palettes), DS.Fonts, DS.Spacing, DS.Radius
    │   ├── DSComponents.swift   # Card, Buttons, SectionHeader, StatusDot, MediaImage, extensions
    │   ├── DSStateViews.swift   # EmptyState, ErrorBanner, SkeletonCard
    │   ├── SkeletonViews.swift  # Shimmer loading placeholders (rows, cards)
    │   ├── PlayingAnimation.swift # Animated equalizer wave bars
    │   └── CachedAsyncImage.swift # Async image loader with disk/memory cache
    │
    ├── Components/              # Reusable entity cards & rows
    │   ├── TrackRow.swift       # Play row with hover actions (Share, Last.fm, Copy) & context menu
    │   ├── ResolvedMediaImage.swift # Image that fills in through ArtworkResolver
    │   ├── ArtistCard.swift     # Artist grid card with hover elevation & context menu
    │   ├── AlbumCard.swift      # Album grid card with hover elevation & context menu
    │   └── ScrobblerStatusCard.swift # Live scrobble status card & debug log toggle
    │
    ├── Views/                   # Primary screen views
    │   ├── ContentView.swift    # Main window split view layout & title header
    │   ├── SidebarView.swift    # Sidebar navigation with icons & status
    │   ├── NowPlayingHeroView.swift # Floating hero card with scrubber, volume slider, ambient glow & playback controls
    │   ├── EntityInspectorSheet.swift # In-app artist/album inspector from local plays (your scrobbles, top tracks, played tracks)
    │   ├── ManualScrobbleSheet.swift # Backdated manual scrobble submission modal
    │   ├── ShareCardView.swift  # High-res social share card generator (ImageRenderer)
    │   ├── ChartPeriodLoader.swift # Off-main local query for the selected period with stale-result protection
    │   ├── RecentTracksView.swift # Newest 20 local plays
    │   ├── TopArtistsView.swift # Top artists grid with time period pills
    │   ├── TopAlbumsView.swift  # Top albums grid with time period pills
    │   ├── StatsView.swift      # Native Apple Charts from local plays: hover scrub, exact streak, milestones, time of day
    │   ├── ReportsView.swift    # Listening reports & period breakdowns from local plays
    │   ├── MenuBarView.swift    # Menu bar extra popover view with live scrobble countdown and local counts
    │   └── SetupWizardView.swift # Initial Last.fm authentication & onboarding modal
    │
    └── Settings/                # Preference panes
        ├── SettingsContainer.swift
        ├── AccountSettingsView.swift
        ├── AppearanceSettingsView.swift # Accent color, Dock presentation mode & menubar toggles
        ├── ScrobblerSettingsView.swift
        ├── LyricsSettingsView.swift # Lyrics card toggles, per-song timing, troubleshooting
        ├── AdvancedSettingsView.swift
        └── AboutSettingsView.swift
```

---

## 4. Scrobbler Engine & Rules

### Last.fm Scrobble Rules
1. **Duration**: Tracks under 30 seconds are **never** scrobbled.
2. **Threshold**: A track is eligible for scrobbling after playing for **50% of its duration OR 4 minutes (240s)**, whichever is reached first.
3. **Uniqueness**: Exactly **one** scrobble per play.
4. **Timestamp**: Unix timestamp recorded at the moment track started playing.

### Real-Time Skip Detection
- In addition to standard polling (every 5 seconds via `pollTimer`), `ScrobbleMonitor` listens to the macOS distributed notification:
  `DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.Music.playerInfo"), ...)`
- When clicking `nextTrack()` / `previousTrack()`, `ScrobbleMonitor` schedules immediate polls at `+0.25s` and `+0.75s`.
- When `trackID != currentTrackID`:
  1. Publishes new track metadata to `@Published` properties immediately on `@MainActor`.
  2. Sends `updateNowPlaying` to Last.fm. No notifications are posted: lists reload when `ScrobbleStatsManager.revision` changes after an accepted scrobble.

### Playback identity, artwork, and offline resilience
- `ScrobbleMonitor` owns published state on `@MainActor`; AppleScript executes only on its serial `pollQueue`.
- `PlaybackSession` credits observed position advancement bounded by monotonic elapsed time. Initial position, seeks, buffering, and sleep gaps do not count as listened time. Preserve submission state across monitor pause/resume.
- Track identity includes database ID, title, artist, and album. Poll and artwork completions must match the active monitoring/track generation; never check title alone.
- Local artwork uses metadata-hashed v2 files and validates the current Music track while extracting bytes. Remote covers require matching artist AND album; ambiguous song-only results are not accepted. Cached image loads clear their old result and reject late completions.
- Persist every eligible scrobble atomically in `OfflineScrobbleQueue` before sending. Remove accepted events by ID, never replace the queue with a stale snapshot. Queue events are account-scoped; unverified legacy events are temporarily bound to a session fingerprint until identity is verified.
- `ScrobbleService` returns normally only for accepted submissions and throws distinct API/HTTP/ignored errors. Transient errors remain queued with bounded backoff. Authentication errors stop monitoring and request reconnect.
- Credentials use `CredentialStore` / macOS Keychain. Defaults migration deletes plaintext secret/session values only after successful verified writes. Never log secrets, session keys, signatures, or full authenticated responses.
- Run `./scripts/test.sh` for the isolated Swift Testing regression suite; `./scripts/build-app.sh` builds and signs a reproducible app bundle and ZIP. The scripts select the macOS 26.5 SDK on this Mac.

---

## 5. Concurrency & Thread-Safety Rules

1. **AppleScript Execution**: AppleScript commands (`NSAppleScript` / `osascript`) block the calling thread. They **must always** be dispatched on `pollQueue` (`DispatchQueue(label: "com.lastfmscrobbler.poll", qos: .utility)`), **never on the main thread**.
2. **State Locking**: `ScrobbleMonitor` uses an `NSLock` (`withStateLock`) to synchronize reads and writes to variables accessed concurrently by `pollQueue` and background tasks.
3. **UI Updates**: All mutations to `@Published` properties must occur on `DispatchQueue.main` or `@MainActor`.
4. **Swift 6 Compatibility**: Avoid capturing mutable variables across concurrent boundaries. Always capture local immutable copies (`let newName = info?.name`) before entering escaping closures.

---

## 6. UI & Design System Guidelines

- **Design System Tokens**: Access all design tokens through `DS` (`DS.Colors`, `DS.Fonts`, `DS.Spacing`, `DS.Radius`, `DS.Layout`).
- **Dynamic Accent Color**: Always use `appState.accentColor` for user-customizable accent highlights.
- **macOS HIG Adherence**:
  - Use system materials (`.ultraThinMaterial`, `.regularMaterial`) instead of heavy opaque color fills.
  - Media controls (Play/Pause, Prev, Next) use clean, neutral circular backgrounds (`Color.white.opacity(0.12)`) without strong color washes.
  - Hover states should use subtle opacity changes and soft border highlights (`Color.white.opacity(0.08)`).
  - Context menus should be native macOS `.contextMenu` blocks attached to rows and cards.

---

## 7. Useful Diagnostic Commands

```bash
# Check if LastFM process is running
pgrep -fl LastFM

# Check what Apple Music is currently playing
osascript -e 'tell application "Music" to get {name, artist, album, player state} of current track'

# Inspect offline queued scrobbles
cat "$HOME/Library/Application Support/LastFM/offline_scrobbles.json"

# Read app diagnostic crash logs (if any)
ls -lt ~/Library/Logs/DiagnosticReports | grep -i LastFM
```

---

## 8. Advanced UI/UX Features

### 1. macOS System Polish
- **MenuBarExtra Circular Progress Ring**: Custom vector circle with animated `trim(from: 0, to: scrobbleProgress)` in the menubar label.
- **Dock vs. Menu Bar Only**: Preference setting toggling `NSApp.setActivationPolicy(.regular)` vs `.accessory` on the fly.
- **Global Keyboard Accelerators**:
  - `⌘N`: Open Manual Scrobbler sheet
  - `⌘R`: Refresh: reload local lists and counts and retry plays waiting in the offline queue
  - `⌘1`–`⌘5`: Instant tab navigation

### 2. Hero Player Polish
- **Interactive Scrubber Seeking**: Draggable & tappable playback scrubber triggering AppleScript player position seek (`monitor.seekTo(position:)`).
- **Volume Popover**: Native slider bound to Apple Music sound volume (`monitor.setVolume(val)`).
- **Ambient Artwork Backdrop Glow**: Blurred dynamic artwork layer (`.blur(radius: 50).opacity(0.32)`) expanding behind the hero card.

### 3. Interactive Charts & Milestones
- **Apple Charts Hover Scrubbing**: `DragGesture` scrub overlay updating a vertical `RuleMark` and pill badge with exact day and scrobble count.
- **Listening Streak**: Consecutive active listening days counted exactly (no lower bound) backwards from today or yesterday, from local plays.
- **Milestone Countdown**: Visual progress bar to next 500/1,000 scrobbles with estimated arrival based on current weekly pace.

### 4. Drill-Downs & In-App Sheets
- **In-App Entity Inspector**: Sheet for artists and albums built from local plays: your scrobbles, top tracks, and the album's played tracks, plus View on Last.fm and Apple Music links. No bios, tags or listener counts.
- **Manual Scrobbler**: Modal sheet with live validation and backdated timestamp selection.
- **Remove Play & Open Library**: Context menu option that hides the row from Recent for the session (`AppState.removeRecentTrack`) and opens the Last.fm library page. Nothing is deleted from the local history.

### 5. Social Sharing & Haptics
- **ImageRenderer Share Cards**: Renders 1200x1200 Retina artwork cards with one-click copy to clipboard or PNG file export.
- **Native Haptics**: `NSHapticFeedbackManager` triggers on seeking, manual scrobbling, and card copying.

---

## 9. Agent Skills Catalog (`.agents/skills/`)

- `macos-system-integration`: Guide to MenuBarExtra progress rings, activation policies, haptic performer, ImageRenderer, and keyboard shortcuts.
- `domain-entity-inspector`: Guide to the `InspectorEntity` sheet over local plays, manual scrobbler workflow, and delete policy.
- `scrobble-engine`: Background state machine, polling thresholds, and offline resilience.
- `macos-ui-hig`: Design tokens, materials, and typography guidelines.
- `lastfm-workflow`: Build, test, and release procedures.

---

## 10. Last.fm API limits

Since 1 December 2026 Last.fm answers every API method except four with error 33 "Pro Required" (HTTP 403), and creating a new API key needs a Pro subscription (existing keys keep scrobbling). The app may call only:

- `auth.getToken`
- `auth.getSession`
- `track.scrobble`
- `track.updateNowPlaying`

**Never add any other Last.fm API method** (no `user.*`, `artist.*`, `album.*`, `track.love`, `track.getInfo`, ...), and never embed a read-only API key. `ProRestrictionTests` scans `Sources/` and fails on any other method name. Everything shown in the UI comes from plays stored by `ScrobbleStatsManager` (recorded when Last.fm accepts a scrobble), refreshed through its `revision`. Artwork comes from Deezer via `ArtworkResolver`, only for visible rows. There is no love/unlove: Open on Last.fm links let users do it on the website. Local numbers can be lower than the Last.fm profile.

---

## 11. Discord Social SDK

- The SDK is licensed and **must never be committed**. `scripts/setup-discord-sdk.sh` copies it into the git-ignored `Vendor/discord_social_sdk`. The app must keep building without it.
- `Package.swift` adds the `CDiscordSDK` module (`Support/CDiscordSDK`, the SDK's C API) and defines `DISCORD_SOCIAL_SDK` when the library is present. Only `Services/DiscordSocialClient.swift` may import it.
- `Core/DiscordPresenceController.swift` mirrors `ScrobbleMonitor` to Discord; `Models/DiscordPresence.swift` applies Discord's field limits. Rich Presence works without sign-in: never call the SDK's `Connect`.
- Tracks with a bundled cover (`Services/LocalCoverService.swift`, e.g. Push by Jane Remover or any track on status update music by leroy) skip the Deezer lookup. Discord can only load a public https image, so covers in `Resources/` are committed to the public repository and referenced by their `raw.githubusercontent.com` addresses.
- The SDK's success callback means the update was accepted, not that Discord displayed it.

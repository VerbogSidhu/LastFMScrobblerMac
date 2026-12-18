import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var appState: AppState
    @AppStorage("lastfm_setup_complete") private var setupComplete = false

    var body: some View {
        ZStack {
            // Full-window ambient artwork backdrop
            AmbientArtworkBackground(artworkURL: appState.scrobbleMonitor.currentAlbumArt)

            HStack(spacing: 0) {
                SidebarView()
                Rectangle()
                    .fill(DS.Colors.sidebarDivider)
                    .frame(width: 1)
                MainContentView()
            }
        }
        .frame(minWidth: DS.Layout.minWindowWidth, minHeight: DS.Layout.minWindowHeight)
        .background(Color(red: 0.06, green: 0.06, blue: 0.08))
        .sheet(item: $appState.inspectorEntity) { entity in
            EntityInspectorSheet(entity: entity)
                .id(entity.id)
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.showManualScrobble) {
            ManualScrobbleSheet()
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.showShareCard) {
            ShareCardView(
                track: appState.scrobbleMonitor.currentTrackName,
                artist: appState.scrobbleMonitor.currentArtist,
                album: appState.scrobbleMonitor.currentAlbumName,
                artworkURL: appState.scrobbleMonitor.currentAlbumArt
            )
            .environmentObject(appState)
        }
        .sheet(isPresented: Binding(get: { !setupComplete }, set: { if !$0 { setupComplete = true } })) {
            SetupWizardView().environmentObject(appState).interactiveDismissDisabled()
        }
        .onAppear { appState.startup() }
    }
}

// MARK: - Main Content

struct MainContentView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(alignment: .center) {
                Text(headerTitle)
                    .font(DS.Fonts.heading(22))
                    .foregroundStyle(DS.Colors.textPrimary)

                Spacer()

                HStack(spacing: 8) {
                    // Manual Scrobble Button
                    Button {
                        appState.showManualScrobble = true
                        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                            Text("Scrobble")
                                .font(DS.Fonts.bodyMedium(12))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(appState.accentColor, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .disabled(appState.scrobbleMonitor.authStatus != .authenticated)
                    .help("Manual Scrobble (⌘N)")

                    // Refresh Button
                    Button {
                        appState.loadAll()
                        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                    } label: {
                        Group {
                            if appState.isLoading {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 12))
                            }
                        }
                        .foregroundStyle(DS.Colors.textSecondary)
                        .frame(width: 30, height: 30)
                        .background(Color.white.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(appState.isLoading)
                    .accessibilityLabel(appState.isLoading ? "Refreshing library" : "Refresh library")
                    .help("Refresh (⌘R)")
                }
            }
            .padding(.horizontal, DS.Spacing.xxxl)
            .padding(.top, DS.Spacing.xxl)
            .padding(.bottom, DS.Spacing.lg)

            // Content
            ScrollView {
                VStack(spacing: 0) {
                    // Now Playing Hero Banner
                    NowPlayingHeroView()

                    // Tab Content
                    switch appState.selectedTab {
                    case .recent:
                        RecentTracksView()
                    case .artists:
                        TopArtistsView()
                    case .albums:
                        TopAlbumsView()
                    case .stats:
                        StatsView()
                    case .reports:
                        ReportsView()
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .background(Color.clear)
    }

    private var headerTitle: String {
        switch appState.selectedTab {
        case .recent: return "Recently Played"
        case .artists: return "Top Artists"
        case .albums: return "Top Albums"
        case .stats: return "Scrobble Stats"
        case .reports: return "Listening Reports"
        }
    }
}

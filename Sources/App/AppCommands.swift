import SwiftUI

/// Visible menu commands keep the same shortcuts available when the dashboard is closed.
struct AppCommands: Commands {
    @ObservedObject var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                showDashboard()
                appState.showSettings = true
            }
            .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button("Manual Scrobble…") {
                showDashboard()
                appState.showManualScrobble = true
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(appState.scrobbleMonitor.authStatus != .authenticated)
        }
        CommandMenu("Library") {
            Button("Show Dashboard", action: showDashboard)
            Divider()
            Button("Recently Played") { select(.recent) }.keyboardShortcut("1", modifiers: .command)
            Button("Top Artists") { select(.artists) }.keyboardShortcut("2", modifiers: .command)
            Button("Top Albums") { select(.albums) }.keyboardShortcut("3", modifiers: .command)
            Button("Scrobble Stats") { select(.stats) }.keyboardShortcut("4", modifiers: .command)
            Button("Listening Reports") { select(.reports) }.keyboardShortcut("5", modifiers: .command)
            Divider()
            Button("Refresh Library") { appState.loadAll() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(appState.isLoading)
        }
        CommandMenu("Playback") {
            Button(appState.scrobbleMonitor.isPlaying ? "Pause" : "Play") {
                appState.scrobbleMonitor.togglePlayPause()
            }
            Button("Previous Track") { appState.scrobbleMonitor.previousTrack() }
            Button("Next Track") { appState.scrobbleMonitor.nextTrack() }
        }
    }

    private func showDashboard() {
        openWindow(id: "dashboard")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func select(_ tab: SidebarTab) {
        appState.selectedTab = tab
        showDashboard()
    }
}

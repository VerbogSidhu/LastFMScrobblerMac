import SwiftUI

/// Settings for the floating lyrics card. These were the menu items of the old
/// standalone Lyrics Overlay app.
struct LyricsSettingsView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        LyricsSettingsContent(settings: appState.lyricsSettings, lyrics: appState.lyrics)
    }
}

private struct LyricsSettingsContent: View {
    @ObservedObject var settings: OverlaySettings
    @ObservedObject var lyrics: LyricsController
    /// What's typed in the Cider token field, saved on Save or Return.
    @State private var tokenDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxl) {
            VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                SectionHeader(title: "Lyrics Card", icon: "quote.bubble")
                Card {
                    VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                        toggleRow("Show lyrics", "A see-through card in the top-right corner with the current line", $settings.isVisible)
                        Divider().background(DS.Colors.inputBorder)
                        toggleRow("Hide when paused", "Fade the card out when Music pauses or stops", $settings.autoHideWhenPaused)
                        Divider().background(DS.Colors.inputBorder)
                        toggleRow("Hide when there are no lyrics", "Hide the card for songs with no lyrics or instrumentals, and bring it back when a song with lyrics plays", $settings.hideWhenNoLyrics)
                        Divider().background(DS.Colors.inputBorder)
                        toggleRow("Hide when timing is approximate", "Hide the card for unsynced lyrics, where the line timing is only a guess", $settings.hideWhenApproximateTiming)
                        Divider().background(DS.Colors.inputBorder)
                        toggleRow("Show next line", "The upcoming line, smaller and dimmer", $settings.showNextLine)
                        Divider().background(DS.Colors.inputBorder)
                        toggleRow("Lock position", "Clicks pass through the card. Turn off to drag it somewhere else", $settings.clickThrough)
                        Divider().background(DS.Colors.inputBorder)
                        HStack {
                            label("Text size", nil)
                            Spacer()
                            Picker("", selection: $settings.textSize) {
                                ForEach(OverlaySettings.TextSize.allCases) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.segmented).frame(width: 200)
                        }
                        HStack {
                            label("Style", nil)
                            Spacer()
                            Picker("", selection: $settings.style) {
                                ForEach(OverlaySettings.Style.allCases) { Text($0.label).tag($0) }
                            }
                            .frame(width: 200)
                        }
                        HStack {
                            Spacer()
                            SecondaryButton(title: "Move to Top Right", icon: "arrow.up.right") {
                                settings.resetPositionToken += 1
                            }
                        }
                    }
                }
            }

            playerSection

            VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                SectionHeader(title: "This Song", icon: "music.note")
                Card {
                    VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                        if let track = lyrics.track {
                            label("\(track.title) — \(track.artist)", statusLine)
                        } else {
                            label(lyrics.playback == .notRunning ? "\(lyrics.activeSourceName) isn't open" : "Nothing playing", nil)
                        }
                        HStack(spacing: DS.Spacing.sm) {
                            SecondaryButton(title: "0.5s Earlier", icon: "backward") { lyrics.nudge(by: 0.5) }
                            SecondaryButton(title: "0.5s Later", icon: "forward") { lyrics.nudge(by: -0.5) }
                            SecondaryButton(title: "Reset", icon: "arrow.counterclockwise") { lyrics.resetNudge() }
                        }
                        .disabled(lyrics.track == nil)
                        Text(offsetLabel)
                            .font(DS.Fonts.caption(10)).foregroundStyle(DS.Colors.textMuted)
                        SecondaryButton(title: "Reload Lyrics", icon: "arrow.clockwise") { lyrics.reloadLyrics() }
                            .disabled(lyrics.track == nil)
                    }
                }
            }

            VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                SectionHeader(title: "Troubleshooting", icon: "wrench.and.screwdriver")
                Card {
                    VStack(alignment: .leading, spacing: DS.Spacing.md) {
                        if lyrics.needsPermission || (lyrics.permissionStatus != nil && lyrics.permissionStatus != 0) {
                            SecondaryButton(title: "Allow Access to Music…", icon: "lock.open") { lyrics.requestPermission() }
                        }
                        HStack(spacing: DS.Spacing.sm) {
                            SecondaryButton(title: "Open Lyrics Log", icon: "doc.text") { NSWorkspace.shared.open(LyricsLog.url) }
                            SecondaryButton(title: "Clear Lyrics Cache", icon: "trash") { lyrics.clearCache() }
                            SecondaryButton(title: "Automation Settings", icon: "gearshape") { lyrics.openAutomationSettings() }
                        }
                        Text("Lyrics come from .lrc files in ~/Music/Lyrics first, then LRCLIB.")
                            .font(DS.Fonts.caption(10)).foregroundStyle(DS.Colors.textMuted)
                    }
                }
            }
        }
    }

    // MARK: Player (Apple Music or Cider)

    private var playerSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.lg) {
            SectionHeader(title: "Player", icon: "hifispeaker")
            Card {
                VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                    HStack {
                        label("Read from", "Automatic follows Cider while it plays, otherwise Apple Music")
                        Spacer()
                        Picker("", selection: Binding(get: { settings.player }, set: { lyrics.setPlayer($0) })) {
                            ForEach(PlayerChoice.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented).frame(width: 260)
                    }
                    Text("Following: \(lyrics.activeSourceName)")
                        .font(DS.Fonts.caption(10)).foregroundStyle(DS.Colors.textMuted)
                    if let code = lyrics.ciderError {
                        let problem = LyricsController.describeCider(code)
                        label(problem.title, problem.detail)
                    }
                    Divider().background(DS.Colors.inputBorder)
                    VStack(alignment: .leading, spacing: DS.Spacing.md) {
                        label("Cider app token", "Only if Cider asks for one. Make it in Cider > Settings > Connectivity > Manage External Application Access. Leave empty to send none.")
                        HStack(spacing: DS.Spacing.sm) {
                            SecureField("No token", text: $tokenDraft)
                                .textFieldStyle(.plain)
                                .padding(DS.Spacing.md)
                                .background(DS.Colors.inputBackground, in: RoundedRectangle(cornerRadius: DS.Radius.sm))
                                .overlay(
                                    RoundedRectangle(cornerRadius: DS.Radius.sm)
                                        .stroke(DS.Colors.inputBorder, lineWidth: 1)
                                )
                                .onSubmit { lyrics.setCiderToken(tokenDraft) }
                            SecondaryButton(title: "Save", icon: "checkmark") { lyrics.setCiderToken(tokenDraft) }
                                .disabled(tokenDraft == settings.ciderToken)
                        }
                    }
                }
            }
        }
        .onAppear { tokenDraft = settings.ciderToken }
    }

    private func toggleRow(_ title: String, _ detail: String, _ binding: Binding<Bool>) -> some View {
        HStack {
            label(title, detail)
            Spacer()
            Toggle("", isOn: binding).toggleStyle(.switch)
        }
    }

    private func label(_ title: String, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Text(title).font(DS.Fonts.bodyMedium(12)).foregroundStyle(DS.Colors.textPrimary).lineLimit(2)
            if let detail {
                Text(detail).font(DS.Fonts.caption(10)).foregroundStyle(DS.Colors.textMuted)
            }
        }
    }

    private var statusLine: String {
        guard let source = lyrics.source, lyrics.status == .synced || lyrics.status == .estimated else {
            return lyrics.status.label
        }
        return "\(lyrics.status.label) from \(source)"
    }

    private var offsetLabel: String {
        let value = lyrics.trackOffset
        if value == 0 { return "No timing adjustment for this song" }
        return "This song: \(String(format: "%.1f", abs(value)))s \(value > 0 ? "earlier" : "later")"
    }
}

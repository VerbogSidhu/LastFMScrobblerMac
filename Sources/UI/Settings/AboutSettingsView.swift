import SwiftUI

struct AboutSettingsView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxl) {
            // App Info
            VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                HStack(spacing: DS.Spacing.lg) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg))

                    VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                        Text("Last.fm Scrobbler")
                            .font(DS.Fonts.heading(18))
                            .foregroundStyle(DS.Colors.textPrimary)
                        Text(versionDescription)
                            .font(DS.Fonts.body(12))
                            .foregroundStyle(DS.Colors.textSecondary)
                        Text("Auto-scrobble Apple Music to Last.fm")
                            .font(DS.Fonts.caption(11))
                            .foregroundStyle(DS.Colors.textMuted)
                    }
                }
            }

            // Links
            VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                SectionHeader(title: "Links", icon: "link")

                Card {
                    VStack(spacing: 0) {
                        linkRow(icon: "globe", title: "Last.fm", url: "https://www.last.fm")
                        Divider().background(DS.Colors.inputBorder).padding(.horizontal)
                        linkRow(icon: "key", title: "Last.fm API credentials", url: "https://www.last.fm/api/account/create")
                        Divider().background(DS.Colors.inputBorder).padding(.horizontal)
                        linkRow(icon: "chevron.left.forwardslash.chevron.right", title: "Source Code", url: "https://github.com/VerbogSidhu/LastFMScrobblerMac")
                    }
                }
            }

            VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                SectionHeader(title: "Your Data", icon: "lock.shield")

                Card {
                    VStack(alignment: .leading, spacing: DS.Spacing.md) {
                        Text("Your API secret and session are stored in macOS Keychain. Preferences, local listening history, pending scrobbles, and artwork caches stay on this Mac.")
                        Text("Track details are sent to Last.fm for scrobbling. Artwork searches may send artist, album, or track names to Deezer.")
                        Text("Export or clear local listening history in Advanced settings. Your Last.fm history is managed separately on Last.fm.")
                    }
                    .font(DS.Fonts.caption(11))
                    .foregroundStyle(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Credits
            VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                SectionHeader(title: "Credits", icon: "heart")

                Card {
                    VStack(alignment: .leading, spacing: DS.Spacing.md) {
                        Text("Built by VerbogSidhu with SwiftUI for macOS. Open source under the MIT license.")
                            .font(DS.Fonts.caption(11))
                            .foregroundStyle(DS.Colors.textSecondary)
                        Text("Uses the Last.fm API for scrobbling, Apple Music artwork, and Deezer artwork fallbacks. This is an independent app, unaffiliated with Last.fm, Apple, or Deezer.")
                            .font(DS.Fonts.caption(11))
                            .foregroundStyle(DS.Colors.textSecondary)
                    }
                }
            }

            Spacer()
        }
    }

    private var versionDescription: String {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            return "Development build"
        }
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
            return "V\(version)"
        }
        return "V\(version) · Build \(build)"
    }

    private func linkRow(icon: String, title: String, url: String) -> some View {
        Button {
            if let url = URL(string: url) {
                NSWorkspace.shared.open(url)
            }
        } label: {
            HStack {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(appState.accentColor)
                    .frame(width: 20)
                Text(title)
                    .font(DS.Fonts.bodyMedium(12))
                    .foregroundStyle(DS.Colors.textPrimary)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10))
                    .foregroundStyle(DS.Colors.textMuted)
            }
            .padding(.vertical, DS.Spacing.md)
            .padding(.horizontal, DS.Spacing.lg)
        }
        .buttonStyle(.plain)
    }
}

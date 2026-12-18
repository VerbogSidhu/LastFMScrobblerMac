import SwiftUI
import AppKit

/// In-App Inspector modal displaying your plays, top tracks, and played tracks
/// for any Artist or Album, from the plays stored on this Mac.
struct EntityInspectorSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let entity: InspectorEntity

    @State private var artistDetail: LocalArtistDetail?
    @State private var albumDetail: LocalAlbumDetail?
    @State private var isLoading = true

    var body: some View {
        VStack(spacing: 0) {
            // Sheet Header Bar
            HStack {
                Text(sheetTitle)
                    .font(DS.Fonts.caption(11).weight(.semibold))
                    .foregroundStyle(DS.Colors.textSecondary)
                    .textCase(.uppercase)

                Spacer()

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(DS.Colors.textMuted)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, DS.Spacing.xl)
            .padding(.vertical, DS.Spacing.md)
            .background(DS.Colors.cardBackground)

            Divider()

            // Content Area
            if isLoading {
                VStack(spacing: DS.Spacing.lg) {
                    ProgressView()
                        .scaleEffect(1.2)
                    Text("Loading…")
                        .font(DS.Fonts.caption(12))
                        .foregroundStyle(DS.Colors.textMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Spacing.xl) {
                        switch entity {
                        case .artist:
                            if let artist = artistDetail {
                                artistContent(artist)
                            }
                        case .album:
                            if let album = albumDetail {
                                albumContent(album)
                            }
                        }
                    }
                    .padding(DS.Spacing.xl)
                }
            }
        }
        .frame(width: 580, height: 640)
        .background(DS.Colors.background)
        .onAppear {
            loadEntityData()
        }
        .onChange(of: appState.statsManager.revision) { _ in loadEntityData() }
    }

    private var sheetTitle: String {
        switch entity {
        case .artist(let name): return "Artist Inspector · \(name)"
        case .album(_, let album): return "Album Inspector · \(album)"
        }
    }

    // MARK: - Artist View

    @ViewBuilder
    private func artistContent(_ artist: LocalArtistDetail) -> some View {
        HStack(spacing: DS.Spacing.lg) {
            ResolvedMediaImage(request: .artistImage(artist.name), placeholder: "person.fill", size: 100, cornerRadius: 50)
                .shadow(color: appState.accentColor.opacity(0.3), radius: 12)

            VStack(alignment: .leading, spacing: 4) {
                Text(artist.name)
                    .font(DS.Fonts.heading(22))
                    .foregroundStyle(DS.Colors.textPrimary)

                HStack(spacing: DS.Spacing.md) {
                    if artist.playcount > 0 {
                        metricBadge(label: "Your Scrobbles", value: "\(artist.playcount)", highlight: true)
                    }
                }
                .padding(.top, 4)
            }
        }

        // Action Buttons
        HStack(spacing: DS.Spacing.md) {
            if let url = LastFMLinks.artist(artist.name) {
                Link(destination: url) {
                    HStack(spacing: 5) {
                        Image(systemName: "safari")
                            .font(.system(size: 11))
                        Text("View on Last.fm")
                            .font(DS.Fonts.bodyMedium(12))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }

            Button {
                searchInAppleMusic(query: artist.name)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "music.note")
                        .font(.system(size: 11))
                    Text("Search in Apple Music")
                        .font(DS.Fonts.bodyMedium(12))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
        }

        // Top Tracks
        if !artist.topTracks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Top Tracks")
                    .font(DS.Fonts.subheading(13))
                    .foregroundStyle(DS.Colors.textPrimary)

                VStack(spacing: 4) {
                    ForEach(Array(artist.topTracks.enumerated()), id: \.offset) { idx, track in
                        HStack(spacing: 12) {
                            Text("\(idx + 1)")
                                .font(DS.Fonts.mono(11))
                                .foregroundStyle(DS.Colors.textMuted)
                                .frame(width: 20, alignment: .center)

                            Text(track.name)
                                .font(DS.Fonts.body(13))
                                .foregroundStyle(DS.Colors.textPrimary)
                                .lineLimit(1)

                            Spacer()

                            Text("\(formatCount(track.playcount)) plays")
                                .font(DS.Fonts.caption(11))
                                .foregroundStyle(DS.Colors.textTertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(idx % 2 == 0 ? Color.white.opacity(0.02) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .padding(14)
            .background(DS.Colors.cardBackground, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    // MARK: - Album View

    @ViewBuilder
    private func albumContent(_ album: LocalAlbumDetail) -> some View {
        HStack(spacing: DS.Spacing.lg) {
            ResolvedMediaImage(request: .albumCover(artist: album.artist, album: album.name, track: ""),
                               placeholder: "opticaldisc", size: 100, cornerRadius: 10)
                .shadow(color: appState.accentColor.opacity(0.3), radius: 12)

            VStack(alignment: .leading, spacing: 4) {
                Text(album.name)
                    .font(DS.Fonts.heading(20))
                    .foregroundStyle(DS.Colors.textPrimary)
                    .lineLimit(2)

                Text(album.artist)
                    .font(DS.Fonts.subheading(14))
                    .foregroundStyle(appState.accentColor)

                HStack(spacing: DS.Spacing.md) {
                    if album.playcount > 0 {
                        metricBadge(label: "Your Scrobbles", value: "\(album.playcount)", highlight: true)
                    }
                }
                .padding(.top, 4)
            }
        }

        // Action Buttons
        HStack(spacing: DS.Spacing.md) {
            if let url = LastFMLinks.album(artist: album.artist, album: album.name) {
                Link(destination: url) {
                    HStack(spacing: 5) {
                        Image(systemName: "safari")
                            .font(.system(size: 11))
                        Text("View on Last.fm")
                            .font(DS.Fonts.bodyMedium(12))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }

            Button {
                searchInAppleMusic(query: "\(album.artist) \(album.name)")
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "music.note")
                        .font(.system(size: 11))
                    Text("Search in Apple Music")
                        .font(DS.Fonts.bodyMedium(12))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
        }

        // Tracklist
        if !album.tracks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Tracklist")
                        .font(DS.Fonts.subheading(13))
                        .foregroundStyle(DS.Colors.textPrimary)
                    Spacer()
                    Text("\(album.tracks.count) tracks")
                        .font(DS.Fonts.caption(11))
                        .foregroundStyle(DS.Colors.textMuted)
                }

                VStack(spacing: 2) {
                    ForEach(Array(album.tracks.enumerated()), id: \.offset) { index, track in
                        let rank = index + 1
                        HStack(spacing: 12) {
                            Text("\(rank)")
                                .font(DS.Fonts.mono(11))
                                .foregroundStyle(DS.Colors.textMuted)
                                .frame(width: 22, alignment: .center)

                            Text(track.name)
                                .font(DS.Fonts.body(12))
                                .foregroundStyle(DS.Colors.textPrimary)
                                .lineLimit(1)

                            Spacer()

                            Text("\(formatCount(track.playcount)) plays")
                                .font(DS.Fonts.caption(11))
                                .foregroundStyle(DS.Colors.textTertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(rank % 2 == 0 ? Color.white.opacity(0.02) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .padding(14)
            .background(DS.Colors.cardBackground, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    // MARK: - Reusable Subviews & Helpers

    private func metricBadge(label: String, value: String, highlight: Bool = false) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(DS.Fonts.mono(12).weight(.semibold))
                .foregroundStyle(highlight ? appState.accentColor : DS.Colors.textPrimary)
            Text(label)
                .font(DS.Fonts.caption(9))
                .foregroundStyle(DS.Colors.textMuted)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    }

    private func loadEntityData() {
        let manager = appState.statsManager
        let entity = entity
        Task {
            switch entity {
            case .artist(let name):
                let detail = await Task.detached(priority: .userInitiated) { manager.artistDetail(name: name) }.value
                artistDetail = detail
            case .album(let artist, let album):
                let detail = await Task.detached(priority: .userInitiated) { manager.albumDetail(artist: artist, album: album) }.value
                albumDetail = detail
            }
            isLoading = false
        }
    }

    private func searchInAppleMusic(query: String) {
        if let url = AppleMusicLinks.search(query) { NSWorkspace.shared.open(url) }
    }

    private func formatCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        } else if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        } else {
            return "\(count)"
        }
    }
}

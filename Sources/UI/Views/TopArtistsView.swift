import SwiftUI

struct TopArtistsView: View {
    @EnvironmentObject var appState: AppState

    @State private var selectedPeriod: StatsPeriod = .overall
    @StateObject private var loader = ChartPeriodLoader<TopArtist>()

    var body: some View {
        VStack(spacing: DS.Spacing.lg) {
            // Period Filter Pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(StatsPeriod.allCases) { period in
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                selectedPeriod = period
                            }
                            loadPeriod()
                        } label: {
                            Text(period.label)
                                .font(DS.Fonts.caption(11).weight(selectedPeriod == period ? .semibold : .regular))
                                .foregroundStyle(selectedPeriod == period ? .white : DS.Colors.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    selectedPeriod == period ? appState.accentColor.opacity(0.3) : Color.white.opacity(0.04),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(selectedPeriod == period ? appState.accentColor : Color.clear, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(period.label)
                        .accessibilityAddTraits(selectedPeriod == period ? .isSelected : [])
                    }
                }
            }
            .padding(.horizontal, DS.Spacing.xxxl)

            // Content Grid
            if appState.accountName.isEmpty {
                VStack(spacing: DS.Spacing.xl) {
                    EmptyState(icon: "person.crop.circle", title: "Connect to Last.fm",
                               subtitle: "Connect your account to see your top artists.")
                    SecondaryButton(title: "Open Settings", icon: "gearshape") {
                        appState.showSettings = true
                    }
                }
                .frame(minHeight: 220)
            } else if loader.isLoading && loader.items.isEmpty {
                LazyVGrid(columns: DS.Layout.gridColumns, spacing: DS.Spacing.lg) {
                    ForEach(0..<6, id: \.self) { _ in
                        SkeletonGridCard()
                    }
                }
                .padding(.horizontal, DS.Spacing.xxxl)
                .padding(.bottom, DS.Spacing.xxxl)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Loading top artists")
            } else if loader.items.isEmpty {
                EmptyState(
                    icon: "person.2",
                    title: "No artists for this period",
                    subtitle: "No artist plays were found for \(selectedPeriod.label.lowercased()). Try another period or scrobble some music."
                )
                .frame(minHeight: 220)
                .padding(.horizontal, DS.Spacing.xxxl)
            } else {
                LazyVGrid(columns: DS.Layout.gridColumns, spacing: DS.Spacing.lg) {
                    ForEach(loader.items) { artist in
                        ArtistCard(artist: artist)
                    }
                }
                .padding(.horizontal, DS.Spacing.xxxl)
                .padding(.bottom, DS.Spacing.xxxl)
            }
        }
        .onAppear(perform: loadPeriod)
        // New or removed plays change the lists; the old list stays up until the new one is ready.
        .onChange(of: appState.statsManager.revision) { _ in loadPeriod() }
        .onChange(of: appState.refreshGeneration) { _ in loadPeriod() }
        .onChange(of: appState.accountName) { _ in loadPeriod() }
        .onDisappear { loader.cancel() }
    }

    private func loadPeriod() {
        guard !appState.accountName.isEmpty else { loader.cancel(); return }
        let manager = appState.statsManager
        loader.load(period: selectedPeriod) { period in
            manager.topArtists(for: period, limit: 12)
        }
    }
}

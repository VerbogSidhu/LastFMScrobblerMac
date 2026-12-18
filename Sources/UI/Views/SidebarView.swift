import SwiftUI

struct SidebarView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    // Logo
                    HStack {
                        Image(systemName: "waveform.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(appState.accentColor.gradient)
                        Text("Last.fm")
                            .font(DS.Fonts.heading(24))
                            .foregroundStyle(DS.Colors.textPrimary)
                    }
                    .padding(.top, 24)
                    .padding(.bottom, 8)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Last.fm Scrobbler")

                    // User info card
                    if appState.scrobbleMonitor.authStatus == .authenticated, !appState.accountName.isEmpty {
                        Card(padding: DS.Spacing.xl) {
                            VStack(spacing: DS.Spacing.md) {
                                ProfileAvatarView(store: appState.profilePictures)

                                Text(appState.accountName)
                                    .font(DS.Fonts.body(16).weight(.semibold))
                                    .foregroundStyle(DS.Colors.textPrimary)

                                Text("@\(appState.accountName)")
                                    .font(DS.Fonts.caption())
                                    .foregroundStyle(DS.Colors.textTertiary)

                                HStack(spacing: DS.Spacing.xl) {
                                    StatBadge(value: "\(appState.libraryTotals.plays)", label: "Scrobbles")
                                    StatBadge(value: "\(appState.libraryTotals.uniqueArtists)", label: "Artists")
                                    StatBadge(value: "\(appState.libraryTotals.uniqueAlbums)", label: "Albums")
                                }
                                .padding(.top, DS.Spacing.xs)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .padding(.horizontal, DS.Spacing.xl)
                        .padding(.bottom, DS.Spacing.xl)
                    }

                    // Scrobbler status
                    ScrobblerStatusCard()
                        .padding(.horizontal, DS.Spacing.xl)
                        .padding(.bottom, DS.Spacing.xl)

                    // Navigation
                    VStack(spacing: DS.Spacing.sm) {
                        ForEach(SidebarTab.allCases, id: \.self) { tab in
                            SidebarButton(
                                title: tab.rawValue,
                                icon: iconForTab(tab),
                                isSelected: appState.selectedTab == tab
                            ) {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    appState.selectedTab = tab
                                }
                            }
                        }
                    }
                    .padding(.horizontal, DS.Spacing.xl)
                }
                .padding(.bottom, DS.Spacing.lg)
            }
            .scrollIndicators(.hidden)

            // Bottom buttons
            HStack(spacing: DS.Spacing.md) {
                IconButton(icon: "gearshape.fill", label: "Settings") {
                    appState.showSettings = true
                }

                if appState.isLoading {
                    HStack(spacing: DS.Spacing.md) {
                        ProgressView().controlSize(.small)
                        Text("Refreshing…").font(DS.Fonts.caption(11))
                    }
                    .foregroundStyle(DS.Colors.textSecondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Refreshing library")
                } else {
                    SecondaryButton(title: "Refresh", icon: "arrow.clockwise") {
                        appState.loadAll()
                    }
                }
            }
            .padding(.top, DS.Spacing.md)
            .padding(.bottom, DS.Spacing.xl)
            .padding(.horizontal, DS.Spacing.xl)
        }
        .frame(width: DS.Layout.sidebarWidth)
        .background(.ultraThinMaterial)
        .onAppear { appState.profilePictures.setAccount(appState.accountName) }
        .onChange(of: appState.accountName) { appState.profilePictures.setAccount($0) }
        .sheet(isPresented: $appState.showSettings) {
            SettingsContainer()
                .environmentObject(appState)
        }
    }

    private func iconForTab(_ tab: SidebarTab) -> String {
        switch tab {
        case .recent: return "clock.fill"
        case .artists: return "person.2.fill"
        case .albums: return "square.stack.fill"
        case .stats: return "chart.bar.fill"
        case .reports: return "doc.text.fill"
        }
    }
}

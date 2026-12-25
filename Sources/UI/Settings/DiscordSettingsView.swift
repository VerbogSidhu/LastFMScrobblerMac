import SwiftUI

struct DiscordSettingsView: View {
    @ObservedObject var discord: DiscordPresenceController
    @State private var applicationID = ""

    private static let portal = URL(string: "https://discord.com/developers/applications")!

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.lg) {
            SectionHeader(title: "Discord", icon: "bubble.left.and.bubble.right")

            Card {
                if DiscordSDK.isIncluded {
                    controls
                } else {
                    Text("This build does not include the Discord Social SDK. See the README to add it.")
                        .font(DS.Fonts.caption(11))
                        .foregroundStyle(DS.Colors.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Spacer()
        }
        .onAppear { applicationID = discord.applicationID }
        .onDisappear { discord.setApplicationID(applicationID) }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.lg) {
            HStack {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Text("Show what I'm listening to")
                        .font(DS.Fonts.bodyMedium(12))
                        .foregroundStyle(DS.Colors.textPrimary)
                    Text("Shares the current track on your Discord profile. Discord must be open on this Mac.")
                        .font(DS.Fonts.caption(10))
                        .foregroundStyle(DS.Colors.textMuted)
                }
                Spacer()
                Toggle("Show what I'm listening to on Discord",
                       isOn: Binding(get: { discord.isEnabled }, set: { discord.setEnabled($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            Divider().background(DS.Colors.inputBorder)

            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                Text("Application ID")
                    .font(DS.Fonts.bodyMedium(12))
                    .foregroundStyle(DS.Colors.textPrimary)
                TextField("Application ID", text: $applicationID)
                    .textFieldStyle(.roundedBorder)
                    .font(DS.Fonts.mono(12))
                    .onSubmit { discord.setApplicationID(applicationID) }
                HStack(alignment: .firstTextBaseline) {
                    Text("Any application you own in Discord works. Press Return to save.")
                        .font(DS.Fonts.caption(10))
                        .foregroundStyle(DS.Colors.textMuted)
                    Spacer()
                    Link("Developer Portal", destination: Self.portal)
                        .font(DS.Fonts.caption(10))
                }
            }

            Divider().background(DS.Colors.inputBorder)

            Text(statusText)
                .font(DS.Fonts.caption(11))
                .foregroundStyle(DS.Colors.textSecondary)
        }
    }

    private var statusText: String {
        switch discord.status {
        case .off: return "Off"
        case .needsApplicationID: return "Enter your application ID and press Return."
        case .waiting: return "Waiting for a track to play."
        case .sent(let title): return "Sent to Discord: \(title)"
        case .failed(let message): return "Discord update failed: \(message)"
        }
    }
}

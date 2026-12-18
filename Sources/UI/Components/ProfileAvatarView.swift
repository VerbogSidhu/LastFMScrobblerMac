import SwiftUI
import UniformTypeIdentifiers

/// The sidebar's circular avatar. Without a chosen picture it looks exactly like the old placeholder;
/// clicking it, its context menu, or dropping an image file on it lets the user set a picture.
struct ProfileAvatarView: View {
    @ObservedObject var store: ProfilePictureStore

    var body: some View {
        avatar
            .overlay(Circle().stroke(Color.white.opacity(0.1), lineWidth: 2))
            .contentShape(Circle())
            .onTapGesture { choosePicture() }
            .help("Choose Profile Picture…")
            .accessibilityLabel("Choose Profile Picture…")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { choosePicture() }
            .contextMenu {
                Button("Choose Profile Picture…") { choosePicture() }
                if store.hasPicture {
                    Button("Remove Profile Picture") { store.remove() }
                }
            }
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else { return false }
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in await importPicture(from: url) }
                }
                return true
            }
    }

    @ViewBuilder
    private var avatar: some View {
        if let image = store.image {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: DS.Layout.avatarSize, height: DS.Layout.avatarSize)
                .clipShape(Circle())
        } else {
            MediaImage(url: nil, placeholder: "person.circle.fill", size: DS.Layout.avatarSize, cornerRadius: 40)
        }
    }

    private func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await importPicture(from: url) }
        }
    }

    @MainActor
    private func importPicture(from url: URL) async {
        if case .failed(let error) = await store.importImage(from: url).value {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "The profile picture couldn't be changed"
            alert.informativeText = (error.errorDescription ?? "") + (store.hasPicture ? " Your current picture was kept." : "")
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }
}

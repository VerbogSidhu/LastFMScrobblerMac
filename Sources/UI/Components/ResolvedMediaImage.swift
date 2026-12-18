import SwiftUI

/// A `MediaImage` for art that may not be known yet: it shows the placeholder at once and fills the
/// picture in when `ArtworkResolver` finds it. Only rows that are on screen ever ask.
struct ResolvedMediaImage: View {
    let request: ArtworkResolver.Request
    let placeholder: String
    var size: CGFloat = 48
    var cornerRadius: CGFloat = DS.Radius.sm

    @State private var resolved: (request: ArtworkResolver.Request, url: String)?

    var body: some View {
        MediaImage(url: resolved?.request == request ? resolved?.url : nil,
                   placeholder: placeholder, size: size, cornerRadius: cornerRadius)
            .task(id: request) {
                guard let url = await ArtworkResolver.shared.url(for: request), !Task.isCancelled else { return }
                resolved = (request, url)
            }
    }
}

import SwiftUI

/// Sharing a journey: the link is made first, then the system's sheet opens with it, or an alert says that there is none.
struct JourneySharing: ViewModifier {
    @Binding var share: Share?
    @State private var items: ShareItems?
    @State private var failed = false

    /// A link that is asked for.
    struct Share: Identifiable {
        let id = UUID()
        let link: () async -> (url: URL, text: String)?
    }

    func body(content: Content) -> some View {
        content
            .task(id: share?.id) {
                guard let asked = share else { return }
                let link = await asked.link()
                guard !Task.isCancelled, share?.id == asked.id else { return }
                if let link { items = ShareItems(items: [link.text, link.url]) } else { failed = true; Haptics.play(.failure) }
                share = nil
            }
            .sheet(item: $items) { ActivityView(items: $0.items).presentationDetents([.medium, .large]) }
            .alert(Text("Couldn't share the journey"), isPresented: $failed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The engine could not keep the journey for a link. Try again in a moment.")
            }
    }
}

extension View {
    /// Shares what is put in `share`, and empties it.
    func sharesJourney(_ share: Binding<JourneySharing.Share?>) -> some View { modifier(JourneySharing(share: share)) }
}

struct ShareItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let page = UIActivityViewController(activityItems: items, applicationActivities: nil)
        page.completionWithItemsHandler = { _, isDone, _, _ in if isDone { Haptics.play(.success) } }
        return page
    }
    func updateUIViewController(_ page: UIActivityViewController, context: Context) {}
}

import SwiftUI

extension View {
    /// Shares what is put in `items`, and empties it.
    func sharesJourney(_ items: Binding<ShareItems?>) -> some View {
        sheet(item: items) { ActivityView(items: $0.items).presentationDetents([.medium, .large]) }
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ page: UIActivityViewController, context: Context) {}
}

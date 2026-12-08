import SwiftUI

// Placeholder from the scaffold: the AR camera feature replaces this view.
struct ARScreen: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ContentUnavailableView("AR camera", systemImage: "camera.viewfinder", description: Text("Coming soon"))
                .toolbar { Button("Close") { dismiss() } }
        }
    }
}

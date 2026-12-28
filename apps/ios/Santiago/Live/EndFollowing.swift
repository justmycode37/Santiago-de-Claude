import SwiftUI

/// "End following this journey?": asked before the trip under way and its guidance go, by the strip's cross, by "Start" on another journey and by moving one of its pins. (Once they have arrived nothing is asked.)
struct EndFollowing: ViewModifier {
    @Binding var asks: Bool
    /// On another journey's page: which one ends. (There it stands in the middle: "Start" comes from the button, a menu or a notification.)
    var trip: String?
    /// "Keep following".
    var keep: () -> Void = {}
    let end: () -> Void

    func body(content: Content) -> some View {
        if let trip {
            content
                .alert(Text("End following this journey?"), isPresented: $asks) { answers } message: {
                    Text(verbatim: trip)
                }
        } else {
            content.confirmationDialog(
                Text("End following this journey?"),
                isPresented: $asks,
                titleVisibility: .visible
            ) { answers }
        }
    }

    @ViewBuilder private var answers: some View {
        Button("End following", role: .destructive, action: end)
        Button("Keep following", role: .cancel, action: keep)
    }
}

import SwiftUI

/// A list of cards on the app's page colour (settings, add-ons, forms). Use it for every grouped list in place of `List` and `Form`.
struct GroupedList<Content: View>: View {
    private let content: Content
    private let top: CGFloat
    @Environment(\.colorScheme) private var scheme

    /// - Parameter top: the room above the first card (more where buttons lie over the list).
    init(top: CGFloat = 8, @ViewBuilder content: () -> Content) {
        (self.top, self.content) = (top, content())
    }

    var body: some View {
        List {
            // In light mode a card is white as the system's own is, which also lights up under a finger.
            Group { content }
                .listRowBackground(scheme == .dark ? Palette.card : nil)
                .listRowSeparatorTint(Palette.line)
        }
        .listStyle(.insetGrouped)
        .toggleStyle(AccentSwitch()) // (a style set at the app's root does not reach its sheets)
        .scrollContentBackground(.hidden)
        .softEdges()
        .contentMargins(.top, top, for: .scrollContent)
        .environment(\.defaultMinListRowHeight, 52)
        .background(Palette.page.ignoresSafeArea())
    }
}

/// The system's switch, on in the accent.
struct AccentSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).tint(Palette.accent)
    }
}

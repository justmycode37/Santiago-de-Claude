import SwiftUI

/// A `List` in the web settings' colours, for rows that are put in order or swiped away; else a page of Settings is a `SetPage` with `SetGroup`s.
struct GroupedList<Content: View>: View {
    private let content: Content
    private let top: CGFloat

    /// - Parameter top: the room above the first card (more where buttons lie over the list).
    init(top: CGFloat = 8, @ViewBuilder content: () -> Content) { (self.top, self.content) = (top, content()) }

    var body: some View {
        List { Group { content }.listRowBackground(Palette.spCard).listRowSeparator(.hidden) }
            .listStyle(.insetGrouped)
            .toggleStyle(WebSwitch()) // (a style set at the app's root does not reach its sheets)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, top, for: .scrollContent)
            .environment(\.defaultMinListRowHeight, 60)
            .background(Palette.spBg.ignoresSafeArea())
    }
}

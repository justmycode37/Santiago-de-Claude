import SwiftUI

/// The timetable (docs/layout.md): "Where to?" from Now and Explore. The trip's two ends, when and by what, and under them the connections;
/// one opens as a page of its own.
struct TimetablePage: View {
    var body: some View { JourneysScreen(isPage: true) }
}

/// What stays at the top of a page that was opened: the round arrow back, and the way to the map. The page's name is the first thing under it.
struct PageBar: View {
    let onBack: () -> Void
    /// nil while there is nothing to show there.
    var onMap: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            RoundGlassButton("chevron.backward", label: "Back", action: onBack)
            Spacer(minLength: 0)
            if let onMap { RoundGlassButton("map", label: "Show on the map", action: onMap).transition(.opacity) }
        }
        .padding(.horizontal, ShellSize.side)
        .padding(.vertical, 6)
        .animation(.smooth(duration: 0.2), value: onMap == nil)
    }
}

/// The page's name, large; it scrolls away under the bar.
struct PageTitle: View {
    let title: Text
    init(_ title: Text) {
        self.title = title
    }

    var body: some View {
        title.font(.largeTitle.bold())
            .minimumScaleFactor(0.7)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .dynamicTypeSize(...DynamicTypeSize.accessibility3)
            .padding(.top, 2)
            .padding(.bottom, 12)
    }
}

/// While no destination is chosen: your saved places, what you searched last and the saved journeys, each a tap away. The time and the
/// options that are set above stay.
struct TimetableStart: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(JourneyStore.self) private var store

    var body: some View {
        let offers = TimetableOffers(saved: search.saved, history: search.history, start: app.from?.historyPlace)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(offers.saved) { s in
                row(s.title, s.detail, s.searchIcon) { search.fill(start: false, with: s.p.searchResult.appPlace) }
            }
            if !offers.recent.isEmpty {
                LargeHeading("Recent")
                ForEach(offers.recent) { e in
                    switch e.item {
                    case .place(let p): row(Text(verbatim: p.title), p.sub, p.searchResult.icon) { search.fill(
                            start: false,
                            with: p.searchResult.appPlace
                        ) }
                    case .trip(let from, let to):
                        row(Text(verbatim: e.item.title), "", SearchIcon(symbol: AppSymbol.directions)) { search.fill(
                            from: from.searchResult.appPlace,
                            to: to.searchResult.appPlace
                        ) }
                    case .category: EmptyView()
                    }
                }
            }
            if offers.isEmpty, store.saved.list().isEmpty {
                SheetNote("Where to?", detail: Text("Pick a destination above."), symbol: AppSymbol.directions)
            }
            SavedJourneysList()
        }
        .padding(.top, 10)
    }

    private func row(_ title: Text, _ detail: String, _ icon: SearchIcon, action: @escaping () -> Void) -> some View {
        Button(action: action) { RowLabel(title: title, subtitle: detail, icon: icon) }
            .buttonStyle(.row)
            .accessibilityInputLabels([title])
            .accessibilityHint("Finds the connections")
    }
}

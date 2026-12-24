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
            RoundGlassButton("arrow.backward", label: "Back", action: onBack)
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
    init(_ title: Text) { self.title = title }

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
                    case .place(let p): row(Text(verbatim: p.title), p.sub, p.searchResult.icon) { search.fill(start: false, with: p.searchResult.appPlace) }
                    case .trip(let from, let to):
                        row(Text(verbatim: e.item.title), "", SearchIcon(symbol: AppSymbol.directions)) { search.fill(from: from.searchResult.appPlace, to: to.searchResult.appPlace) }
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

/// A connection on the page: from when to when and how long, its lines and the platform, and in grey what else is worth knowing.
struct TimetableRow: View {
    let row: JourneyRowModel
    var isSelected = false
    /// Where the mark of the chosen one slides.
    var marks: Namespace.ID?
    /// The time scale of the ways to meet, shared by the rows.
    var scale: JoinScale?
    @Environment(\.dynamicTypeSize) private var size
    private var pale: Double { row.gone ? JourneyRowModel.pale : 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                JourneyRowPair {
                    Text(line: "\(row.leave) – \(row.arrive)")
                        .font(.title3.bold()).monospacedDigit()
                        .strikethrough(row.cancelled)
                        .foregroundStyle(row.cancelled ? .secondary : .primary)
                        .contentTransition(.numericText())
                } trailing: {
                    Text(verbatim: row.duration).foregroundStyle(.secondary)
                }
                JourneyRowPair {
                    JourneyChainView(chain: row.chain)
                } trailing: {
                    if let b = row.board, !b.platform.label.isEmpty { PlatformSign(platform: b.platform, full: true).font(.subheadline) }
                }
            }
            .opacity(pale)
            WrapLayout(spacing: 10, lineSpacing: 4) {
                // (the one word that must be read: never pale)
                if row.cancelled { Text(verbatim: row.title).fontWeight(.semibold).foregroundStyle(Palette.alert) }
                Group {
                    words
                    if let b = row.board { DelayText(minutes: b.late) }
                    JourneyRowFlags(row: row)
                }
                .opacity(pale)
            }
            .font(.subheadline)
            Group {
                if let m = row.meeting { MeetingLine(meeting: m, scale: scale) }
                JourneyRowNotes(row: row)
            }
            .opacity(pale)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .background { if isSelected { ChosenMark(marks: marks) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.spoken))
        .accessibilityInputLabels([row.leave, row.title])
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// "Leave in 5 min · Direct · Board 19:07": what is to be done first, strong once it is time.
    private var words: some View {
        var rest = [row.changes]
        if let clock = row.boards { rest.append(String(localized: "Board \(clock)")) }
        let grey = Text(line: (row.state == nil ? "" : " · ") + rest.joined(separator: " · ")).foregroundStyle(.secondary)
        let state = Text(verbatim: row.state ?? "").fontWeight(row.soon ? .semibold : .regular).foregroundStyle(row.soon ? .primary : .secondary)
        return Text("\(state)\(grey)").monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }
}

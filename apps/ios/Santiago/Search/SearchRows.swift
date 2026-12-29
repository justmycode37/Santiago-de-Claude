import SwiftUI

/// The symbol of a result, plain. It grows with the text, up to half as large again; at the accessibility sizes it goes and the words have the row (as `rowSymbol()`).
struct SearchIconView: View {
    let icon: SearchIcon
    var size: CGFloat = 30
    @ScaledMetric(relativeTo: .body) private var scale = 1.0
    @Environment(\.dynamicTypeSize) private var typeSize

    static func width(_ size: CGFloat, _ scale: CGFloat) -> CGFloat {
        size * min(max(scale, 1), 1.5)
    }

    var body: some View {
        let d = Self.width(size, scale)
        if !typeSize.isAccessibilitySize {
            Image(symbol: icon.symbol)
                .font(.system(size: d * 0.67))
                .foregroundStyle(.primary)
                .frame(width: d, height: d)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// A row of a list in the sheet: on the sheet's own glass, in line with its headings. Room holds the rows apart, not lines.
    func sheetRow(separator: Visibility = .hidden, top: CGFloat = 0, bottom: CGFloat = 0) -> some View {
        listRowInsets(EdgeInsets(top: top, leading: 20, bottom: bottom, trailing: 20))
            .listRowBackground(Color.clear)
            .listRowSeparator(separator)
    }

    /// A row of a grouped list: a `RowLabel` brings its own space above and below.
    func groupedRow() -> some View {
        listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
    }

    /// A list in the sheet: plain, on the sheet's own glass.
    func sheetList(hasHead: Bool = false) -> some View {
        listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 1).contentMargins(
            .bottom,
            24,
            for: .scrollContent
        ).cardEdges(head: hasHead)
    }
}

/// What a row says: icon, name, a grey line, whether it is open, and a photo at its end.
struct RowLabel: View {
    let title: Text
    var subtitle: String = ""
    let icon: SearchIcon
    /// How many the grey line may take.
    var lines = 1
    var open: (text: String, isOpen: Bool?)?
    var photo: URL?
    var photoIsLogo = false
    /// Something to do that ends the grey line ("Departures").
    var link: (title: LocalizedStringKey, action: () -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 14) {
            // (with a link the row's button lies behind this: a tap on anything but the link goes through to it)
            SearchIconView(icon: icon).allowsHitTesting(link == nil)
            VStack(alignment: .leading, spacing: 2) {
                title.font(.body.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2).allowsHitTesting(link == nil)
                if let link {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) {
                            Group { grey; if !subtitle.isEmpty { Text(verbatim: " · ").foregroundStyle(.secondary) } }
                                .allowsHitTesting(false)
                            button(link)
                        }
                        VStack(alignment: .leading, spacing: 2) { grey.allowsHitTesting(false); button(link) }
                    }
                    .font(.subheadline)
                } else if !subtitle.isEmpty {
                    grey.font(.subheadline)
                        .lineLimit(typeSize
                            .isAccessibilitySize ? 6 : photo == nil ? lines : 2) // (a photo leaves little room)
                }
                if let open {
                    OpenText.text(open.text, isOpen: open.isOpen, stacked: typeSize.isAccessibilitySize)
                        .font(.subheadline).foregroundStyle(.secondary).allowsHitTesting(link == nil)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if let photo,
               !typeSize
                   .isAccessibilitySize
            {
                PlaceThumbnail(url: photo, isLogo: photoIsLogo, size: 44).allowsHitTesting(link == nil)
            }
        }
        .padding(.vertical, 9)
        .frame(minHeight: 58)
        .accessibilityElement(children: .combine)
    }

    private var grey: some View {
        PartsText(SearchWords.line(subtitle, stacked: typeSize.isAccessibilitySize)).foregroundStyle(.secondary)
    }

    private func button(_ link: (title: LocalizedStringKey, action: () -> Void)) -> some View {
        Button(action: link.action) {
            Text(link.title).fontWeight(.medium).foregroundStyle(Palette.accentInk)
                .contentShape(Rectangle().inset(by: -12))
        }.buttonStyle(.words)
    }
}

extension RowLabel {
    init(_ r: SearchResult, link: (title: LocalizedStringKey, action: () -> Void)? = nil) {
        // (the grey line of some places says already whether they are open)
        let said = r.subtitle.contains("Open") || r.subtitle.contains("Closed")
        self.init(title: Text(verbatim: r.title), subtitle: r.subtitle, icon: r.icon,
                  open: said ? nil : r.openText.flatMap { $0.isEmpty ? nil : ($0, r.openNow) },
                  photo: r.photo.flatMap(URL.init(string:)), photoIsLogo: r.photoIsLogo, link: link)
    }
}

/// A small button at the end of a row: star, fill in.
struct RowIconButton: View {
    let symbol: String
    let label: Text
    var tint: AnyShapeStyle = AnyShapeStyle(.secondary)
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(symbol: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.feltPlain)
        .accessibilityLabel(label)
    }
}

/// A row the search found for the typed text: a tap takes it, its star keeps it, and a stop has its departures in its grey
/// line. The rest is in its menu, under a swipe and among VoiceOver's actions: also to put its name into the field.
struct FoundRow: View {
    let result: SearchResult
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize

    private var place: AppPlace { result.appPlace }
    /// While Home or Work is being set a row only sets it.
    private var isPlain: Bool { search.assigning != nil }

    var body: some View {
        let role = search.role(of: place), hasBoard = !isPlain && place.kind == .stop
        HStack(spacing: 0) {
            Group {
                if hasBoard {
                    // (the row's own button lies behind it, so that "Departures" is one beside it and not one inside another)
                    RowLabel(result, link: ("Departures", { search.openDepartures(place) }))
                        .accessibilityHidden(true)
                        .background {
                            Button { search.pick(result) } label: { Color.clear }.buttonStyle(.row)
                                .accessibilityLabel(Text(verbatim: spoken)).accessibilityInputLabels([result.title])
                                .modifier(said(role))
                        }
                } else {
                    Button { search.pick(result) } label: { RowLabel(result) }.buttonStyle(.row)
                        .accessibilityInputLabels([result.title]).modifier(said(role))
                }
            }
            if !isPlain, !typeSize.isAccessibilitySize {
                StarButton(place: place, role: role)
                    .accessibilityHidden(true) // (an action of the row; the menu fills its name in)
            }
        }
        .padding(.trailing, isPlain ? 0 : -10)
        .contextMenu { if !isPlain { PlaceActions(place: place, fill: { search.fill(result) }) } }
        .modifier(PlaceSwipes(place: place, isOn: !isPlain))
    }

    private var spoken: String {
        [result.title, SearchWords.line(result.subtitle)].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func said(_ role: SavedRole?) -> some ViewModifier {
        Said(
            role: role,
            actions: isPlain ? nil : PlaceActions(place: place, fill: { search.fill(result) })
        )
    }

    /// What VoiceOver says of the row beyond its words, and what it can do there.
    private struct Said: ViewModifier {
        let role: SavedRole?
        let actions: PlaceActions?

        func body(content: Content) -> some View {
            content.accessibilityValue(role.map { Text($0.word) } ?? Text(verbatim: ""))
                .accessibilityActions { if let actions { actions } }
        }
    }
}

/// The star of a row: filled when the place is saved; the house or the case of your home and work, which are changed elsewhere.
struct StarButton: View {
    let place: AppPlace
    let role: SavedRole?
    @Environment(SearchStore.self) private var search

    var body: some View {
        switch role {
        case .home, .work:
            RowIconButton(
                symbol: role == .home ? AppSymbol.houseFilled : "briefcase.fill",
                label: role == .home ? Text("Saved as Home") : Text("Saved as Work"),
                tint: AnyShapeStyle(Palette.accentInk)
            ) {}
                .disabled(true)
        case .fav, nil:
            RowIconButton(symbol: role == nil ? "star" : "star.fill",
                          label: role == nil ? Text("Save this place") : Text("Remove from saved places"),
                          tint: role == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Palette.accentInk))
            {
                search.toggleStar(place)
            }
        }
    }
}

/// What can be done with a place anywhere it is listed: a menu, or VoiceOver's actions.
struct PlaceActions: View {
    let place: AppPlace
    var fill: (() -> Void)?
    @Environment(SearchStore.self) private var search

    var body: some View {
        let role = search.role(of: place)
        Button("Directions", systemImage: AppSymbol.directions) { search.plan(to: place) }
        Button("Start here", systemImage: "location") { search.startHere(place) }
        if place.kind == .stop { Button("Departures", systemImage: "clock") { search.openDepartures(place) } }
        if role == nil {
            Button("Save", systemImage: "star") { search.toggleStar(place) }
        } else if role == .fav {
            Button("Remove from saved places", systemImage: "star.slash") { search.toggleStar(place) }
        }
        if role !=
            .home { Button { search.setRole(.home, place) } label: { Label("Set as Home", symbol: AppSymbol.house) } }
        if role != .work { Button("Set as Work", systemImage: "briefcase") { search.setRole(.work, place) } }
        if let fill { Button("Fill in the search box", systemImage: "arrow.up.left", action: fill) }
    }
}

/// The swipes of a listed place: to the right for directions, to the left for the star.
struct PlaceSwipes: ViewModifier {
    let place: AppPlace
    var isOn = true
    @Environment(SearchStore.self) private var search

    func body(content: Content) -> some View {
        let role = search.role(of: place)
        content
            .swipeActions(edge: .leading) {
                if isOn {
                    Button("Directions", systemImage: AppSymbol.directions) { search.plan(to: place) }
                        .tint(Palette.accentGround)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if isOn, role == nil || role == .fav {
                    Button(role == nil ? "Save" : "Remove",
                           systemImage: role == nil ? "star.fill" : "star.slash.fill")
                    {
                        search.toggleStar(place)
                    }
                    .tint(role == nil ? Palette.accentGround : Palette.alertGround)
                }
            }
    }
}

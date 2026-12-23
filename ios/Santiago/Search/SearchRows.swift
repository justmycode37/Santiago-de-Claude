import SwiftUI

extension SearchIcon.Tint {
    var color: Color {
        switch self {
        case .navy: return Palette.navy
        case .rose: return Palette.rose
        case .sun: return Palette.sun
        case .tang: return Palette.tang
        }
    }

    /// The glyph on it: white, but navy on sun, also in the dark.
    var ink: Color { self == .sun ? Color(hex: 0x344D77) : .white }
}

/// The round icon of a result: a glyph on a disc of the palette. It grows with the text, up to half as large again.
struct SearchIconView: View {
    let icon: SearchIcon
    var size: CGFloat = 36
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    static func width(_ size: CGFloat, _ scale: CGFloat) -> CGFloat { size * min(max(scale, 1), 1.5) }

    var body: some View {
        let d = Self.width(size, scale)
        Image(systemName: icon.symbol)
            .font(.system(size: d * 0.44, weight: .semibold))
            .foregroundStyle(icon.tint.ink)
            .frame(width: d, height: d)
            .background(icon.tint.color.gradient, in: Circle())
            .accessibilityHidden(true)
    }
}

extension View {
    /// A row of a list in the sheet: on the sheet's own glass, in line with its headings.
    func sheetRow(separator: Visibility = .automatic, top: CGFloat = 0, bottom: CGFloat = 0) -> some View {
        listRowInsets(EdgeInsets(top: top, leading: 20, bottom: bottom, trailing: 20))
            .listRowBackground(Color.clear)
            .listRowSeparator(separator)
    }

    /// A row of a grouped list: a `RowLabel` brings its own space above and below.
    func groupedRow() -> some View { listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16)) }

    /// A list in the sheet: plain, on the sheet's own glass.
    func sheetList() -> some View {
        listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 1).contentMargins(.bottom, 24, for: .scrollContent)
    }
}

/// What a row says: icon, name, a grey line, whether it is open, and a photo at its end.
struct RowLabel: View {
    let title: Text
    var subtitle: String = ""
    let icon: SearchIcon
    var open: (text: String, isOpen: Bool?)?
    var photo: URL?
    var photoIsLogo = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            SearchIconView(icon: icon)
            VStack(alignment: .leading, spacing: 2) {
                title.font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                if !subtitle.isEmpty {
                    Text(verbatim: SearchWords.line(subtitle)).font(.subheadline).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 5 : 3)
                }
                if let open { OpenText.text(open.text, isOpen: open.isOpen).font(.subheadline).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if let photo, !typeSize.isAccessibilitySize { PlaceThumbnail(url: photo, isLogo: photoIsLogo, size: 44) }
        }
        .padding(.vertical, 9)
        .frame(minHeight: 56)
        .accessibilityElement(children: .combine)
    }
}

extension RowLabel {
    init(_ r: SearchResult) {
        // (the grey line of some places says already whether they are open)
        let said = r.subtitle.contains("Open") || r.subtitle.contains("Closed")
        self.init(title: Text(verbatim: r.title), subtitle: r.subtitle, icon: r.icon,
                  open: said ? nil : r.openText.flatMap { $0.isEmpty ? nil : ($0, r.openNow) },
                  photo: r.photo.flatMap(URL.init(string:)), photoIsLogo: r.photoIsLogo)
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
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// A row the search found for the typed text: a tap takes it; its star keeps it, its arrow puts its name into the field, and a
/// stop has its departures. What the buttons do is also in its menu, under a swipe and among VoiceOver's actions.
struct FoundRow: View {
    let result: SearchResult
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize

    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    private var place: AppPlace { result.appPlace }
    private var isStop: Bool { place.kind == .stop }
    /// While Home or Work is being set a row only sets it.
    private var isPlain: Bool { search.assigning != nil }

    var body: some View {
        let role = search.role(of: place)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button { search.pick(result) } label: { RowLabel(result) }
                    .buttonStyle(.row)
                    .accessibilityValue(role.map { Text($0.word) } ?? Text(verbatim: ""))
                    .accessibilityActions { if !isPlain { PlaceActions(place: place, fill: { search.fill(result) }) } }
                if !isPlain, !typeSize.isAccessibilitySize {
                    Group {
                        StarButton(place: place, role: role)
                        // (a photo or a logo needs the room: its menu has it too)
                        if result.photo == nil { RowIconButton(symbol: "arrow.up.left", label: Text("Fill in the search box")) { search.fill(result) } }
                    }
                    .accessibilityHidden(true) // (they are actions of the row)
                }
            }
            if !isPlain, isStop {
                Button("Departures", systemImage: "clock") { search.openDepartures(place) }
                    .buttonStyle(.chip())
                    .padding(.leading, SearchIconView.width(36, scale) + 12) // (in line with the name, beside the icon)
                    .padding(.bottom, 10)
                    .accessibilityHidden(true)
            }
        }
        .contextMenu { if !isPlain { PlaceActions(place: place, fill: { search.fill(result) }) } }
        .modifier(PlaceSwipes(place: place, isOn: !isPlain))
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
            RowIconButton(symbol: role == .home ? "house.fill" : "briefcase.fill", label: role == .home ? Text("Saved as Home") : Text("Saved as Work"),
                          tint: AnyShapeStyle(Palette.accentInk)) {}
                .disabled(true)
        case .fav, nil:
            RowIconButton(symbol: role == nil ? "star" : "star.fill", label: role == nil ? Text("Save this place") : Text("Remove from saved places"),
                          tint: role == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Palette.accentInk)) { search.toggleStar(place) }
                .sensoryFeedback(.selection, trigger: role)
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
        Button("Directions", systemImage: "arrow.triangle.turn.up.right.diamond") { search.plan(to: place) }
        Button("Start here", systemImage: "location") { search.startHere(place) }
        if place.kind == .stop { Button("Departures", systemImage: "clock") { search.openDepartures(place) } }
        if role == nil {
            Button("Save", systemImage: "star") { search.toggleStar(place) }
        } else if role == .fav {
            Button("Remove from saved places", systemImage: "star.slash") { search.toggleStar(place) }
        }
        if role != .home { Button("Set as Home", systemImage: "house") { search.setRole(.home, place) } }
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
                if isOn { Button("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill") { search.plan(to: place) }.tint(Palette.accent) }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if isOn, role == nil || role == .fav {
                    Button(role == nil ? "Save" : "Remove", systemImage: role == nil ? "star.fill" : "star.slash.fill") { search.toggleStar(place) }
                        .tint(role == nil ? Palette.accent : Palette.rose)
                }
            }
    }
}

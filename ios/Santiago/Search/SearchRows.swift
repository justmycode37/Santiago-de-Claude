import SwiftUI

// The rows of the search's list (index.html `.results li`, src/app/search-pins.ts, search-history-ui.ts, saved-places-ui.ts).

extension SearchIcon {
    /// Its icon; nil for a symbol of the system's.
    var web: WebIcon? {
        switch self {
        case .kind(let kind): kind.pin
        case .glyph(let name, _): WebIcon.Glyph.named[name] ?? WebIcon.Kind.other
        case .home: WebIcon.Saved.home
        case .work: WebIcon.Saved.work
        case .star(let symbol): symbol == nil ? WebIcon.Saved.fav : nil
        case .journey: WebIcon.Saved.journey
        case .trip: WebIcon.Search.route
        case .recent: WebIcon.Search.clock
        case .departures: WebIcon.Search.board
        case .language: WebIcon.Event.language
        case .hiking: WebIcon.Addon.hiking
        case .skiing: WebIcon.Sport.ski
        case .symbol: nil
        }
    }
    var symbol: String? { switch self { case .star(let symbol): symbol; case .symbol(let symbol): symbol; default: nil } }

    /// Its disc, and what is drawn on it.
    var disc: (ground: Color, ink: Color) {
        switch self {
        case .glyph(_, let name):
            let ground = Self.disc(name) ?? Palette.navy
            return (ground, ground == Palette.sun ? Palette.onBrand : .white)
        case .star: return (Palette.sun, Palette.onBrand)
        case .language: return (Palette.navy, .white)
        case .symbol: return (.clear, Palette.barText)
        default: return (web?.tile ?? Palette.navy, web?.ink ?? .white)
        }
    }
    static func disc(_ name: String) -> Color? {
        ["navy": Palette.navy, "rose": Palette.rose, "sun": Palette.sun, "tang": Palette.tang][name] ?? MapGroup(rawValue: name)?.color
    }
}

/// The sign of a row, a chip or a card on its disc. It grows with the text, up to half as large again.
struct SearchIconView: View {
    let icon: SearchIcon
    var size: CGFloat = 36
    var glyph: CGFloat = 18
    var line: CGFloat = 2.2
    /// Other colours than its own.
    var disc: (ground: Color, ink: Color)?
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    var body: some View {
        let unit = min(max(scale, 1), 1.5), look = disc ?? icon.disc
        Group {
            if let web = icon.web { Icon(web, size: glyph * unit, line: line) } else { Image(symbol: icon.symbol ?? "mappin").font(.system(size: glyph * unit * 0.94, weight: .medium)) }
        }
        .foregroundStyle(look.ink)
        .frame(width: size * unit, height: size * unit)
        .background(look.ground, in: Circle())
        .accessibilityHidden(true)
    }
}

/// What a row says: its sign, a name, a grey line, and a photo.
struct RowLabel<Sign: View>: View {
    let title: Text
    var subtitle: Text?
    /// How far it is, of a stop with a `board`: the words before it give way first.
    var distance: Text?
    var photo: URL?
    var photoIsLogo = false
    /// "Departures" at the end of a stop's grey line. (The row's own button lies behind this: a tap on anything but it goes through.)
    var board: (() -> Void)?
    @ViewBuilder let sign: Sign
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    /// On a narrow phone the photo takes the sign's place and the name two lines, as on the web; also with larger text.
    private var isNarrow: Bool { app.screen.size.width <= 400 }
    private var isTall: Bool { isNarrow || typeSize > .large }

    var body: some View {
        let image = typeSize.isAccessibilitySize ? nil : photo
        HStack(spacing: 12) {
            if isNarrow, let image { thumb(image) { sign } } else { sign.allowsHitTesting(false) }
            VStack(alignment: .leading, spacing: 1) {
                title.type(16.5, 600).foregroundStyle(Palette.barText).lineLimit(typeSize.isAccessibilitySize ? 4 : isTall ? 2 : 1).allowsHitTesting(false)
                if subtitle != nil || board != nil { grey.type(13).foregroundStyle(Palette.barSecondary) }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !isNarrow, let image { thumb(image) { EmptyView() } }
        }
    }

    private var dot: some View { Text(verbatim: "·").allowsHitTesting(false) }

    private func thumb(_ url: URL, @ViewBuilder without: () -> some View) -> some View {
        PlaceThumbnail(url: url, isLogo: photoIsLogo, without: without).allowsHitTesting(false)
    }

    @ViewBuilder private var grey: some View {
        if let board {
            let layout = isTall ? AnyLayout(WrapLayout(spacing: 5, lineSpacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 5))
            layout {
                if let subtitle { subtitle.lineLimit(1).allowsHitTesting(false) }
                if let distance { dot; distance.fixedSize().allowsHitTesting(false) }
                if !isTall, subtitle != nil || distance != nil { dot }
                Button(action: board) {
                    Text("Departures").type(13, 650).foregroundStyle(Palette.accentInk).fixedSize().contentShape(Rectangle().inset(by: -14))
                }
                .buttonStyle(.words)
            }
        } else { subtitle?.lineLimit(typeSize.isAccessibilitySize ? 6 : 1).allowsHitTesting(false) }
    }
}

extension RowLabel where Sign == SearchIconView {
    /// - Parameter subtitle: parts as the search writes them ("Pharmacy · 120 m · Neuengasse 15")
    init(title: Text, subtitle: String, icon: SearchIcon, photo: URL? = nil, photoIsLogo: Bool = false, board: (() -> Void)? = nil) {
        var parts = SearchWords.parts(subtitle).filter { !$0.isEmpty }
        let distance = board != nil && parts.last?.first?.isNumber == true ? parts.removeLast() : nil
        self.init(title: title, subtitle: parts.isEmpty ? nil : Text(line: SearchWords.join(parts)), distance: distance.map { Text(verbatim: $0) },
                  photo: photo, photoIsLogo: photoIsLogo, board: board) { SearchIconView(icon: icon) }
    }
}

/// A row of the list: a tap anywhere on it takes it, but for the small buttons at its end.
struct ResultRow<Sign: View, Ends: View>: View {
    let label: RowLabel<Sign>
    /// What VoiceOver says of it: its name, and what stands beside that.
    let name: String
    var about: String = ""
    /// After its last button.
    var margin: CGFloat = 4
    let action: () -> Void
    @ViewBuilder var ends: Ends

    var body: some View {
        let hasEnds = Ends.self != EmptyView.self
        HStack(spacing: hasEnds ? 12 : 0) {
            label.accessibilityHidden(true)
            HStack(spacing: 0) { ends }
        }
        .padding(.leading, 16)
        .padding(.trailing, hasEnds ? margin : 16)
        .padding(.vertical, 10)
        .background {
            Button(action: action) { Color.clear }
                .buttonStyle(.row(bleed: 0))
                .accessibilityLabel(Text(verbatim: about.isEmpty ? name : "\(name), \(about)"))
                .accessibilityInputLabels([name])
        }
    }
}

/// A small button at the end of a row: star, fill in, remove. As high as the row.
struct RowButton: View {
    let icon: WebIcon
    var size: CGFloat = 18
    var line: CGFloat = 2.2
    let label: Text
    var tint = Palette.barSecondary
    let action: () -> Void

    var body: some View {
        Button(action: action) { Icon(icon, size: size, line: line).foregroundStyle(tint).frame(width: 44).frame(minHeight: 40, maxHeight: .infinity).contentShape(Rectangle()) }
            .buttonStyle(Pressed())
            .padding(.vertical, -10)
            .accessibilityLabel(label)
    }

    private struct Pressed: PrimitiveButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look()) }
    }
    private struct Look: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label.background(configuration.isPressed ? Palette.pressed : .clear) }
    }
}

extension ResultRow where Ends == EmptyView {
    init(label: RowLabel<Sign>, name: String, about: String = "", action: @escaping () -> Void) { self.init(label: label, name: name, about: about, action: action) { EmptyView() } }
}

/// The name of a row goes into the field, to type on.
struct FillButton: View {
    let action: () -> Void
    var body: some View { RowButton(icon: WebIcon.Search.fill, label: Text("Fill in the search box"), action: action) }
}

/// The star of a row: yellow when the place is saved; the house or the case of your home and work, which are changed elsewhere.
struct StarButton: View {
    let place: AppPlace
    let role: SavedRole?
    @Environment(SearchStore.self) private var search

    var body: some View {
        switch role {
        case .home, .work:
            RowButton(icon: role == .home ? WebIcon.Saved.home : WebIcon.Saved.work, size: 19, line: 2, label: role == .home ? Text("Saved as Home") : Text("Saved as Work"),
                      tint: Palette.accentInk) {}
                .disabled(true)
        case .fav: RowButton(icon: .starFilled, size: 19, line: 2, label: Text("Remove from saved places"), tint: Palette.sun) { search.toggleStar(place) }
        case nil: RowButton(icon: WebIcon.Saved.fav, size: 19, line: 2, label: Text("Save this place")) { search.toggleStar(place) }
        }
    }
}

extension WebIcon {
    /// The star of a saved place, filled.
    static let starFilled: WebIcon = {
        var star = Saved.fav
        for i in star.parts.indices { star.parts[i].kind = .both }
        return star
    }()
}

/// A row the search found for the typed text: a tap takes it, its star keeps it, the arrow puts its name into the field, and a stop has its
/// departures in its grey line. The rest is in its menu and among VoiceOver's actions.
struct FoundRow: View {
    let result: SearchResult
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let place = result.appPlace, role = search.role(of: place), isSetting = search.assigning != nil, isVia = search.field == .via
        let board: (() -> Void)? = result.kind == .station && !isSetting && !isVia ? { search.openDepartures(place) } : nil
        ResultRow(label: RowLabel(title: Text(verbatim: result.title), subtitle: result.subtitle, icon: result.icon, photo: result.photo.flatMap(URL.init(string:)),
                                  photoIsLogo: result.photoIsLogo, board: board),
                  name: result.title, about: SearchWords.line(result.subtitle)) { search.pick(result) } ends: {
            // (actions of the row for VoiceOver; the menu has them where large text needs the room)
            if !typeSize.isAccessibilitySize {
                Group {
                    if !isSetting, !isVia { StarButton(place: place, role: role) }
                    FillButton { search.fill(result) }
                }
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(role.map { Text($0.word) } ?? Text(verbatim: ""))
        .accessibilityActions { if !isSetting { PlaceActions(place: place, fill: { search.fill(result) }) } }
        .contextMenu { if !isSetting { PlaceActions(place: place, fill: { search.fill(result) }) } }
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
        if role != .home { Button { search.setRole(.home, place) } label: { Label("Set as Home", symbol: AppSymbol.house) } }
        if role != .work { Button("Set as Work", systemImage: "briefcase") { search.setRole(.work, place) } }
        if let fill { Button("Fill in the search box", systemImage: "arrow.up.left", action: fill) }
    }
}

// On its way out: rows of a `List`, for a screen that is not made anew yet.
extension View {
    func groupedRow() -> some View { listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)) }
    func sheetRow(separator: Visibility = .hidden, top: CGFloat = 0, bottom: CGFloat = 0) -> some View {
        listRowInsets(EdgeInsets(top: top, leading: 20, bottom: bottom, trailing: 20)).listRowBackground(Color.clear).listRowSeparator(separator)
    }
    func sheetList() -> some View {
        listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 1).contentMargins(.bottom, 24, for: .scrollContent)
    }
}

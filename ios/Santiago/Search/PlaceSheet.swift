import MapKit
import SwiftUI

/// A place's card in the sheet (`renderCard` in src/app/place-sheet.ts): its photo, its name, what it is and whether it is open, what can be
/// done with it, then its address, hours, phone, website and access.
struct PlaceSheet: View {
    let place: AppPlace
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var details: PlaceDetails

    init(place: AppPlace) {
        self.place = place
        _details = State(initialValue: PlaceDetails.from(info: place.info ?? [:]))
    }

    var body: some View {
        // (the list it was opened from is there again after it)
        let list = search.list.flatMap { l in l.places.contains { $0.id == place.id } ? l : nil }, photo = details.photo.flatMap(URL.init(string:))
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let photo { PlaceCardPhoto(url: photo, isLogo: details.photoIsLogo).padding(.horizontal, 12).padding(.bottom, 4) }
                head.padding(.trailing, list == nil && photo == nil ? 48 : 0)
                PlaceCardActions(place: place, details: details)
                PlaceCardInfo(place: place, details: details, address: address)
                PlaceAttribution(photo: details.photo.flatMap(PhotoCredit.init(photo:))).foregroundStyle(Palette.ink3).padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 18)
            }
            .foregroundStyle(Palette.ink)
        }
        .scrollIndicators(.hidden)
        .overlay(alignment: .topTrailing) {
            if list == nil { CloseButton(floats: true, action: close).padding(.top, 10).padding(.trailing, 22) }
        }
        .sheetHead {
            if let list {
                SheetHeader(Text(verbatim: SearchWords.string(list.title)), onBack: { app.back() }, onClose: { close(); search.closeList() })
            }
        }
        .accessibilityAction(.escape) { app.back() }
        .onAppear { search.cardOpened(SearchResult(place: place)) }
        .onDisappear { search.cardClosed(id: place.id) }
        .task(id: place.id) { await search.showDetails(of: place) { details = $0 } }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: place.name).type(22, 700, line: 28).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            Group {
                if let kindLine { kindLine }
                if let open = details.open { OpenText.text(open.text, isOpen: open.open, stacked: typeSize.isAccessibilitySize) }
            }
            .type(13.5, line: 18)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            if !details.summary.isEmpty { Text(verbatim: details.summary).type(14, line: 19).fixedSize(horizontal: false, vertical: true).padding(.top, 4) }
        }
        .foregroundStyle(Palette.ink2)
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 4, trailing: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What it is: "Restaurant", "Train, Bus", "3011 Bern".
    private var kind: String? {
        let c = place.category.flatMap { $0.isEmpty ? nil : $0 } ?? (details.category.isEmpty ? nil : details.category)
        let isNamedPin = place.kind == .pin && place.name != SearchStore.pinName
        let kind = (c ?? (isNamedPin ? SearchStore.pinName : place.subtitle.map(HistoryRules.stableSubtitle))).map { SearchWords.line($0) }
        return kind == place.name || kind?.isEmpty == true ? nil : kind
    }

    /// "Restaurant · 120 m"
    private var kindLine: Text? {
        let metres = app.location.location.map { LatLon($0.coordinate).metres(to: LatLon(place.coordinate)) }
        let parts = [kind, metres.map(Distance.shown)].compactMap(\.self)
        return parts.isEmpty ? nil : Text(line: SearchWords.join(parts, stacked: typeSize.isAccessibilitySize))
    }

    /// Where it is, unless the line under the name says just that.
    private var address: String? {
        let a = place.info?[PlaceInfo.address].flatMap { $0.isEmpty ? nil : $0 } ?? details.address
        return a.isEmpty || a == kind ? nil : a
    }

    private func close() { app.path.removeAll { $0 == .place(place) } }
}

extension SearchStore {
    /// "Directions" on a place's card.
    func directions(to place: AppPlace) {
        if let hp = place.historyPlace, place.kind != .pin { history.record(place: hp) }
        plan(to: place)
    }
}

/// The photo across the card (`.ps-photo`), or the brand's logo; nothing where it does not load.
private struct PlaceCardPhoto: View {
    let url: URL
    let isLogo: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14), height = min(max(120, app.screen.size.height * 0.195), 168)
        PlaceImage(url: url, points: 420) { image in
            Color.clear
                .frame(maxWidth: .infinity).frame(height: height)
                .overlay { image.resizable().aspectRatio(contentMode: isLogo ? .fit : .fill).padding(isLogo ? 18 : 0) }
                .background(isLogo ? .white : Palette.tonal)
                .clipShape(shape)
        } placeholder: { failed in
            if !failed { shape.fill(Palette.tonal).frame(height: height) }
        }
        .accessibilityHidden(true)
    }
}

/// What can be done with the place, in a row that scrolls (`.ps-actions`); after the web's what iOS has besides.
private struct PlaceCardActions: View {
    let place: AppPlace
    let details: PlaceDetails
    @Environment(SearchStore.self) private var search
    @Environment(PlaceAddons.self) private var placeAddons: PlaceAddons?
    @Environment(\.openURL) private var openURL

    var body: some View {
        FadingRow(spacing: 8, insets: EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)) {
            action("Directions", WebIcon.Card.go, isMain: true) { search.directions(to: place) }
            action("Start here", WebIcon.Card.start) { search.startHere(place) }
            SavePlaceMenu(place: place)
            ForEach(placeAddons?.actions(for: place) ?? []) { a in Button(action: a.run) { Label(a.title, systemImage: a.symbol) }.buttonStyle(PlaceActionStyle()) }
            if let tel = ContactText.telURL(details.phone) { action("Call", WebIcon.Card.phone) { openURL(tel) } }
            if let web = ContactText.webURL(details.website) { action("Website", WebIcon.Card.web) { openURL(web) } }
            if let url = PlaceLinks.share(place) {
                ShareLink(item: url, subject: Text(verbatim: place.name), message: Text(verbatim: place.name)) { Self.label("Share", WebIcon.K.share) }.buttonStyle(PlaceActionLook())
            }
            action("Open in Apple Maps", WebIcon.K.map) { PlaceLinks.openInMaps(place) }
        }
    }

    private func action(_ title: LocalizedStringKey, _ icon: WebIcon, isMain: Bool = false, run: @escaping () -> Void) -> some View {
        Button(action: run) { Self.label(title, icon) }.buttonStyle(PlaceActionStyle(isMain: isMain))
    }

    static func label(_ title: LocalizedStringKey, _ icon: WebIcon) -> some View { Label { Text(title) } icon: { Icon(icon, size: 17, line: 2.2) } }
}

/// "Save": a tap stars the place or takes the star away; held, it can become your home or work.
private struct SavePlaceMenu: View {
    let place: AppPlace
    @Environment(SearchStore.self) private var search

    var body: some View {
        let saved = place.historyPlace.flatMap { search.saved.find($0) }
        Group {
            switch saved?.role {
            case nil: Menu { choices(saved) } label: { PlaceCardActions.label("Save", WebIcon.Saved.fav) } primaryAction: { search.toggleStar(place) }
            case .fav:
                Menu { choices(saved) } label: {
                    Label { Text("Saved") } icon: { Icon(.starFilled, size: 17, line: 2.2).foregroundStyle(Palette.sun) }
                } primaryAction: { search.toggleStar(place) }
            // (Home and Work are changed in the menu: a tap opens it)
            case .home: Menu { choices(saved) } label: { PlaceCardActions.label("Home", WebIcon.Saved.home) }
            case .work: Menu { choices(saved) } label: { PlaceCardActions.label("Work", WebIcon.Saved.work) }
            }
        }
        .buttonStyle(PlaceActionLook())
        .accessibilityHint(saved == nil ? Text("Hold for Home and Work") : Text(verbatim: ""))
    }

    @ViewBuilder private func choices(_ saved: SavedPlace?) -> some View {
        switch saved?.role {
        case nil: Button("Save", systemImage: "star") { search.toggleStar(place) }
        case .fav: Button("Remove from saved places", systemImage: "star.slash", role: .destructive) { search.toggleStar(place) }
        case .home, .work: if let saved { Button("Remove", systemImage: "trash", role: .destructive) { search.removeSaved(saved) } }
        }
        if saved?.role != .home { Button { search.setRole(.home, place) } label: { Label("Set as Home", symbol: AppSymbol.house) } }
        if saved?.role != .work { Button("Set as Work", systemImage: "briefcase") { search.setRole(.work, place) } }
    }
}

/// Address, hours, phone, website and access (`.ps-info`), a line under each.
private struct PlaceCardInfo: View {
    let place: AppPlace
    let details: PlaceDetails
    let address: String?
    @State private var showsHours = false

    var body: some View {
        VStack(spacing: 0) {
            if let address { row(WebIcon.Card.pin) { Text(verbatim: address) }.copied(address) }
            if !details.weekLines.isEmpty {
                Button { showsHours.toggle() } label: {
                    row(WebIcon.Card.clock) {
                        VStack(alignment: .leading, spacing: 6) {
                            let said = details.open.map { OpenText.text($0.text, isOpen: $0.open) } ?? Text("Opening hours")
                            Text("\(said)\(HoursLines.mark(isOpen: showsHours, Palette.ink3))")
                            if showsHours { HoursLines(lines: details.weekLines, ink: Palette.ink).foregroundStyle(Palette.ink2) }
                        }
                    }
                }
                .buttonStyle(PressFade())
            } else if !details.hoursText.isEmpty { row(WebIcon.Card.clock) { Text(verbatim: details.hoursText) } }
            if let tel = ContactText.telURL(details.phone) {
                Link(destination: tel) { row(WebIcon.Card.phone) { Text(verbatim: details.phone).foregroundStyle(Palette.accentInk) } }.copied(details.phone)
            }
            if let web = ContactText.webURL(details.website) {
                Link(destination: web) { row(WebIcon.Card.web) { Text(verbatim: ContactText.host(web)).foregroundStyle(Palette.accentInk) } }.copied(web.absoluteString)
            }
            if !details.wheelchair.isEmpty { row(WebIcon.Card.wheel) { Text(verbatim: SearchWords.string(details.wheelchair)) } }
        }
        .buttonStyle(PressFadeLook())
        .overlay(alignment: .top) { Palette.line.frame(height: 1) }
        .padding(.top, 4)
    }

    private func row(_ icon: WebIcon, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Icon(icon, size: 20, line: 2).foregroundStyle(Palette.accentInk)
            content().type(14.5, line: 20).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 13)
        .overlay(alignment: .bottom) { Palette.line.frame(height: 1) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The hours of the week, today's strong (`.ps-hours`, `.pl-hours`): "Monday: 08:00–18:30".
struct HoursLines: View {
    let lines: [String]
    /// Of today's.
    let ink: Color

    var body: some View {
        let today = OpeningHours.todayLine(lines)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(lines.indices, id: \.self) { i in
                let line = Text(verbatim: Self.shown(lines[i])).monospacedDigit()
                if i == today { line.fontWeight(.semibold).foregroundStyle(ink) } else { line }
            }
        }
        .padding(.vertical, 1)
        .multilineTextAlignment(.leading)
    }

    private static func shown(_ line: String) -> String {
        let parts = line.split(separator: ": ", maxSplits: 1).map(String.init), day = SearchWords.string(parts[0])
        return parts.count < 2 ? day : "\(day): \(parts[1].components(separatedBy: ", ").map(SearchWords.string).joined(separator: ", "))"
    }

    /// After the words that open them.
    static func mark(isOpen: Bool, _ ink: Color) -> Text { Text(verbatim: isOpen ? " ▴" : " ▾").foregroundStyle(ink) }
}

extension View {
    /// Held, it can be copied.
    func copied(_ text: String) -> some View {
        contextMenu { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = text; Haptics.play(.success) } }
    }
}

extension PlaceLinks {
    static func openInMaps(_ p: AppPlace) {
        let item = MKMapItem(location: CLLocation(latitude: p.latitude, longitude: p.longitude), address: nil)
        item.name = p.name
        item.openInMaps(launchOptions: [MKLaunchOptionsMapCenterKey: NSValue(mkCoordinate: p.coordinate)])
    }
}

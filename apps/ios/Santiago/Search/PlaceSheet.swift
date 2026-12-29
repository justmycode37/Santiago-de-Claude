import MapKit
import SwiftUI
import Translation

/// A place's card in the sheet, laid out as Santiago's on the web (apps/web/src/app/place-sheet.ts `renderCard`, apps/web/src/app/platforms.ts): its
/// name, and its kind with a small symbol; a stop's neighbours and next departures, else hours, photo, address and the rest; at the bottom one filled
/// button, "Directions", and the other ways on as round ones beside it.
struct PlaceSheet: View {
    let place: AppPlace
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(PlaceAddons.self) private var placeAddons: PlaceAddons?
    @Environment(TrackingStore.self) private var tracking: TrackingStore?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var details: PlaceDetails
    @State private var isLoading = true

    init(place: AppPlace) {
        self.place = place
        _details = State(initialValue: PlaceDetails.from(info: place.info ?? [:]))
    }

    /// The place as it is now: a dropped pin gets the name of what stands there.
    private var current: AppPlace { search.latest(place) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if current.kind == .stop {
                    StopCardBoard(stop: current)
                } else {
                    if !details.facts.isEmpty { PartsText(SearchWords.facts(details.facts)) }
                    if !details.summary.isEmpty { Text(verbatim: details.summary) }
                    PlaceCardPhoto(details: details)
                }
                addonActions
                PlaceCardInfo(place: current, details: details)
                if isLoading, current.kind != .stop {
                    HStack(spacing: 10) { ProgressView(); Text("Loading details…").foregroundStyle(.secondary) }
                }
                attribution
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.smooth, value: details)
        }
        .cardEdges()
        .footBar(hasPhotos: true) { PlaceCardActions(place: current, details: details) }
        .cardHead { head }
        .ownHeader()
        .accessibilityAction(.escape, close)
        .onAppear { search.cardOpened(SearchResult(place: current)) }
        .onDisappear { search.cardClosed(id: place.id) }
        .task(id: place.id) {
            await search.showDetails(of: place) { details = $0; isLoading = false }
            isLoading = false
        }
    }

    /// In words: a dropped pin as a stop on the way, and what the add-ons have for the place ("Ski route").
    @ViewBuilder private var addonActions: some View {
        let actions = placeAddons?.actions(for: current) ?? [],
            via = current.kind == .pin ? tracking.flatMap { $0.takesVia(place) ? $0 : nil } : nil
        if !actions.isEmpty || via != nil {
            FlowRows(spacing: 8) {
                if let via { Button { via.goVia(current, search) } label: { DiscChipLabel(
                    symbol: "plus",
                    title: Text("Via here")
                ) }.buttonStyle(PressFade()) }
                ForEach(actions) { a in
                    Button(action: a.run) { DiscChipLabel(symbol: a.symbol, title: Text(a.title)) }
                        .buttonStyle(PressFade())
                }
            }
        }
    }

    private var head: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: current.name).font(.title2.bold()).tracking(-0.3).fixedSize(
                    horizontal: false,
                    vertical: true
                ).accessibilityAddTraits(.isHeader)
                if let kindLine {
                    // (small and plain in the grey line: on a disc or in a ring it would look like a button)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(symbol: current.searchIcon.symbol.replacingOccurrences(of: ".fill", with: ""))
                            .font(.footnote).accessibilityHidden(true)
                        kindLine.fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                }
                if let open = details.open { OpenText.text(
                    open.text,
                    isOpen: open.open,
                    stacked: typeSize.isAccessibilitySize
                ).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            PlaceShareButton(place: current)
            CloseButton(action: close)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    /// "Restaurant · 120 m", "Train, Bus", "3011 Bern": what it is; of a place without a name, whose title says it, only how far.
    private var kindLine: PartsText? {
        let c = current.category
            .flatMap { $0.isEmpty ? nil : $0 } ?? (details.category.isEmpty ? nil : details.category)
        let isNamedPin = current.kind == .pin && current.name != SearchStore.pinName
        let kind = c ?? (isNamedPin ? SearchStore.pinName : current.subtitle.map(HistoryRules.stableSubtitle))
        let metres = app.location.location.map { LatLon($0.coordinate).metres(to: LatLon(current.coordinate)) }
        let parts = [
            kind.map { SearchWords.line($0) }.flatMap { $0 == current.name ? nil : $0 },
            metres.map(Distance.shown)
        ].compactMap(\.self).filter { !$0.isEmpty }
        return parts.isEmpty ? nil : PartsText(SearchWords.join(parts, stacked: typeSize.isAccessibilitySize))
    }

    @ViewBuilder private var attribution: some View {
        let photo = details.photo.flatMap(PhotoCredit.init(photo:)) // (OpenStreetMap or Wikidata name it)
        if !details.source.isEmpty { Text("Source: \(details.source)").font(.caption).foregroundStyle(.secondary) }
        if photo != nil || current.info?[PlaceInfo.osmID] != nil || current.kanteID?
            .hasPrefix("poi:") == true { PlaceAttribution(photo: photo) }
    }

    private func close() {
        app.close(place, current)
    }
}

extension AppModel {
    /// Closes a place's card. (A dropped pin has got a name meanwhile: `SearchStore.latest`.)
    func close(_ place: AppPlace, _ now: AppPlace) {
        path.removeAll { $0 == .place(place) || $0 == .place(now) }
    }
}

extension SearchStore {
    /// "Directions" on a place's card.
    func directions(to place: AppPlace) {
        if let hp = place.historyPlace, place.kind != .pin { history.record(place: hp) }
        plan(to: place)
    }
}

/// The ways on, floating at the foot of the card as on every page (`FootBar`): "Directions" filled, the others round beside it.
private struct PlaceCardActions: View {
    let place: AppPlace
    let details: PlaceDetails
    @Environment(SearchStore.self) private var search
    @Environment(\.openURL) private var openURL

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button { search.directions(to: place) } label: {
                    Label("Directions", systemImage: AppSymbol.directions).fontWeight(.semibold).lineLimit(1)
                        .minimumScaleFactor(0.7).frame(maxWidth: .infinity)
                }
                .mainButton()
                RoundGlassButton("location", label: "Start here") { search.startHere(place) }
                SavePlaceMenu(place: place)
                if place.kind == .stop {
                    RoundGlassButton("clock", label: "Departures") { search.openDepartures(place) }
                    StationCardAction(
                        stationID: place.kanteID ?? place.id,
                        name: place.name,
                        platform: place.info?["platform"] ?? "",
                        coordinate: place.coordinate,
                        isRound: true
                    )
                }
                if let tel = ContactText
                    .telURL(details.phone) { RoundGlassButton("phone", label: "Call") { openURL(tel) } }
                // (the website is a row of the card)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge) // (it floats: the word has to fit beside the round ones)
    }
}

/// "Save": a tap stars the place or takes the star away; held, it can become your home or work.
private struct SavePlaceMenu: View {
    let place: AppPlace
    @Environment(SearchStore.self) private var search

    var body: some View {
        let saved = place.historyPlace.flatMap { search.saved.find($0) }
        Group {
            if saved == nil || saved?.role == .fav {
                Menu { choices(saved) } label: {
                    RoundGlassLabel(saved == nil ? "star" : "star.fill", isOn: saved != nil)
                } primaryAction: {
                    search.toggleStar(place)
                }
            } else {
                // (Home and Work are changed in the menu: a tap opens it)
                Menu { choices(saved) } label: { RoundGlassLabel(
                    saved?.role == .home ? AppSymbol.houseFilled : "briefcase.fill",
                    isOn: true
                ) }
            }
        }
        .buttonStyle(PressFadeLook())
        .accessibilityLabel(saved == nil ? Text("Save") : Text(saved!.role.word))
        .accessibilityHint(saved == nil ? Text("Hold for Home and Work") : Text(verbatim: ""))
    }

    @ViewBuilder private func choices(_ saved: SavedPlace?) -> some View {
        switch saved?.role {
        case nil: Button("Save", systemImage: "star") { search.toggleStar(place) }
        case .fav: Button("Remove from saved places", systemImage: "star.slash", role: .destructive) {
                search.toggleStar(place)
            }
        case .home,
             .work: if let saved
            {
                Button("Remove", systemImage: "trash", role: .destructive) { search.removeSaved(saved) }
            }
        }
        if saved?.role != .home { Button { search.setRole(.home, place) } label: { Label(
            "Set as Home",
            symbol: AppSymbol.house
        ) } }
        if saved?.role != .work { Button("Set as Work", systemImage: "briefcase") { search.setRole(.work, place) } }
    }
}

/// The photo across the card, or the brand's logo; nothing while there is none, and none that did not load.
private struct PlaceCardPhoto: View {
    let details: PlaceDetails

    var body: some View {
        if let url = details.photo.flatMap(URL.init(string:)) {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous), isLogo = details.photoIsLogo
            PlaceImage(url: url, points: 420) { image in
                Color.clear
                    .frame(maxWidth: .infinity).frame(height: isLogo ? 110 : 190)
                    .overlay {
                        image.resizable().aspectRatio(contentMode: isLogo ? .fit : .fill).padding(isLogo ? 24 : 0)
                    }
                    .background(isLogo ? AnyShapeStyle(Color.white) : AnyShapeStyle(.fill.tertiary))
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
            } placeholder: { failed in
                if !failed { shape.fill(.fill.quaternary).frame(height: isLogo ? 110 : 190) }
            }
            .accessibilityHidden(true)
        }
    }
}

/// Address, hours, what a place on the map says of itself, phone, website, access, and the place in Apple Maps.
private struct PlaceCardInfo: View {
    let place: AppPlace
    let details: PlaceDetails
    @State private var showsHours = false
    /// What a city or a mapper wrote of it in another language.
    @State private var foreign: String?
    @State private var isTranslating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let address {
                row("Address", symbol: "mappin.and.ellipse") { Text(verbatim: address) }
                    .contextMenu {
                        Button("Copy", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = address; Haptics.play(.success)
                        }
                    }
            }
            hours
            fact("Fee", PlaceNotes.shown(details.fee), symbol: "banknote")
            fact("Floor", details.floor, symbol: "stairs")
            fact("About", PlaceNotes.shown(details.about), symbol: "info.circle")
            if let foreign {
                // (iOS translates it when asked, as for an event)
                Button { isTranslating = true } label: {
                    rowLabel(symbol: "translate") { Text("Translate").foregroundStyle(Palette.accentInk) }
                }
                .buttonStyle(.row)
                .translationPresentation(isPresented: $isTranslating, text: foreign)
            }
            fact("Run by", details.runBy, symbol: "building.2")
            if let tel = ContactText.telURL(details.phone) {
                row("Phone", symbol: "phone") { Link(destination: tel) { Text(verbatim: details.phone).wordsReach() } }
                    .contextMenu {
                        Button("Copy", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = details.phone; Haptics.play(.success)
                        }
                    }
            }
            if let web = ContactText.webURL(details.website) {
                row("Website", symbol: "globe") {
                    Link(destination: web) { Text(verbatim: Self.host(web)).wordsReach() }
                }
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") {
                        UIPasteboard.general.url = web; Haptics.play(.success)
                    }
                    ShareLink(item: web)
                }
            }
            if !details.wheelchair
                .isEmpty
            {
                row("Access", symbol: "figure.roll") { Text(verbatim: SearchWords.string(details.wheelchair)) }
            }
            if place
                .kind ==
                .pin
            {
                row("Coordinates", symbol: "scope") {
                    Text(verbatim: coordinates).monospacedDigit().textSelection(.enabled)
                }
            }
            Button { PlaceLinks.openInMaps(place) } label: {
                rowLabel(symbol: "map") { Text("Open in Apple Maps").foregroundStyle(Palette.accentInk) }
            }
            .buttonStyle(.row)
        }
        .task(id: [details.fee, details.about, AppText.language.code]) {
            let found = await PlaceNotes.foreign([details.fee, details.about])
            if !Task.isCancelled { foreign = found }
        }
    }

    @ViewBuilder private func fact(_ label: LocalizedStringKey, _ value: String, symbol: String) -> some View {
        if !value.isEmpty { row(label, symbol: symbol) { PartsText(value) } }
    }

    private static func host(_ url: URL) -> String {
        let h = url.host() ?? url.absoluteString
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    private var coordinates: String { String(format: "%.5f, %.5f", place.latitude, place.longitude) }

    @ViewBuilder private var hours: some View {
        if !details.weekLines.isEmpty {
            DisclosureGroup(isExpanded: $showsHours) {
                let today = OpeningHours.todayLine(details.weekLines)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(details.weekLines.enumerated()), id: \.offset) { i, line in
                        HoursLine(line: line, isToday: i == today)
                    }
                }
                .padding(.leading, 44)
                .padding(.bottom, 12)
            } label: {
                // (whether it is open now stands under the name already)
                rowLabel(symbol: "clock") {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: today ?? SearchWords.line(details.open?.text ?? "")).foregroundStyle(Palette.ink)
                            .monospacedDigit()
                        Text("Opening hours").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 7)
                }
            }
            .disclosureGroupStyle(.quiet)
        } else if !details.hoursText.isEmpty {
            row("Opening hours", symbol: "clock") { Text(verbatim: details.hoursText) }
        }
    }

    /// Today's times: "08:00–18:30", "Closed".
    private var today: String? {
        let i = OpeningHours.todayLine(details.weekLines)
        guard details.weekLines.indices.contains(i) else { return nil }
        return details.weekLines[i].split(separator: ": ", maxSplits: 1).last
            .map { $0.components(separatedBy: ", ").map(SearchWords.string).joined(separator: ", ") }
    }

    /// Where it is, unless the line under the name says just that.
    private var address: String? {
        let a = place.info?[PlaceInfo.address].flatMap { $0.isEmpty ? nil : $0 } ?? details.address
        return a.isEmpty || place.subtitle.map(HistoryRules.stableSubtitle) == a || place.category == a ? nil : a
    }

    private func row(_ label: LocalizedStringKey, symbol: String,
                     @ViewBuilder _ content: () -> some View) -> some View
    {
        rowLabel(symbol: symbol) {
            VStack(alignment: .leading, spacing: 1) {
                content()
                Text(label).font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.vertical, 7)
        }
        .accessibilityElement(children: .combine)
    }

    private func rowLabel(symbol: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 14) {
            Image(symbol: symbol).font(.title3).foregroundStyle(.primary).rowSymbol(width: 30)
            content().tint(Palette.accentInk).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .font(.body)
        .frame(minHeight: 52)
    }
}

/// "Monday 08:00–18:30": the day before its times, below each other when the text is large.
private struct HoursLine: View {
    let line: String
    let isToday: Bool

    var body: some View {
        let parts = line.split(separator: ": ", maxSplits: 1).map(String.init)
        let day = Text(verbatim: SearchWords.string(parts[0]))
        let times = Text(verbatim: parts.count > 1 ? parts[1].components(separatedBy: ", ").map(SearchWords.string)
            .joined(separator: ", ") : "").monospacedDigit()
        ViewThatFits(in: .horizontal) {
            HStack { day; Spacer(minLength: 12); times }
            VStack(alignment: .leading) { day; times }
        }
        .font(.subheadline.weight(isToday ? .semibold : .regular))
        .foregroundStyle(isToday ? .primary : .secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The share button of a card.
struct PlaceShareButton: View {
    let place: AppPlace

    var body: some View {
        if let url = PlaceLinks.share(place) {
            ShareLink(item: url, subject: Text(verbatim: place.name), message: Text(verbatim: place.name)) {
                RoundButtonLabel("square.and.arrow.up")
            }
            .buttonStyle(.plain)
            .padding(-5)
            .accessibilityLabel("Share")
        }
    }
}

extension PlaceLinks {
    static func openInMaps(_ p: AppPlace) {
        let item = MKMapItem(location: CLLocation(latitude: p.latitude, longitude: p.longitude), address: nil)
        item.name = p.name
        item.openInMaps(launchOptions: [MKLaunchOptionsMapCenterKey: NSValue(mkCoordinate: p.coordinate)])
    }
}

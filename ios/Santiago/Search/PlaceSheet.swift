import MapKit
import SwiftUI

/// A place's card in the sheet, as Apple Maps shows one: name, kind, open now, the ways on (Directions, Start here, a stop's
/// Departures, Save, Call, Website), photo, the week's hours, address, phone, website (src/app/place-sheet.ts `renderCard`).
struct PlaceSheet: View {
    let place: AppPlace
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @State private var details: PlaceDetails
    @State private var isLoading = true

    init(place: AppPlace) {
        self.place = place
        _details = State(initialValue: PlaceDetails.from(info: place.info ?? [:]))
    }

    /// The place as it is now: a dropped pin gets the name of what stands there.
    private var current: AppPlace { search.latest(place) }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title, subtitle: kindLine, onClose: close) { PlaceShareButton(place: current) }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let open = details.open { OpenText.text(open.text, isOpen: open.open).font(.subheadline).foregroundStyle(.secondary).padding(.bottom, -4) }
                    if !details.summary.isEmpty { Text(verbatim: details.summary).font(.subheadline) }
                    PlaceCardActions(place: current, details: details)
                    PlaceCardPhoto(details: details)
                    PlaceCardInfo(place: current, details: details)
                    if isLoading {
                        HStack(spacing: 10) { ProgressView(); Text("Loading details…").font(.subheadline).foregroundStyle(.secondary) }
                    }
                    attribution
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.default, value: details)
            }
            .opacity(app.detent == .peek ? 0 : 1)
        }
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityAction(.escape, close)
        .onAppear { search.cardOpened(SearchResult(place: current)) }
        .onDisappear { search.cardClosed(id: place.id) }
        .task(id: place.id) {
            await search.showDetails(of: place) { details = $0; isLoading = false }
            isLoading = false
        }
    }

    private var title: Text { Text(verbatim: current.name) }

    /// "Restaurant · 120 m", "Train, Bus", "3011 Bern": what it is.
    private var kindLine: Text? {
        let c = current.category.flatMap { $0.isEmpty ? nil : $0 } ?? (details.category.isEmpty ? nil : details.category)
        let isNamedPin = current.kind == .pin && current.name != SearchStore.pinName
        let kind = c ?? (isNamedPin ? SearchStore.pinName : current.subtitle.map(HistoryRules.stableSubtitle))
        let metres = app.location.location.map { LatLon($0.coordinate).metres(to: LatLon(current.coordinate)) }
        let parts = [kind.map(SearchWords.line), metres.map(Distance.place)].compactMap(\.self).filter { !$0.isEmpty }
        return parts.isEmpty ? nil : Text(verbatim: SearchWords.join(parts))
    }

    @ViewBuilder private var attribution: some View {
        let commons = details.photo?.contains("wikimedia") == true
        if commons || current.info?[PlaceInfo.osmID] != nil || current.kanteID?.hasPrefix("poi:") == true { PlaceAttribution(commons: commons) }
    }

    private func close() { app.path.removeAll { $0 == .place(place) || $0 == .place(current) } }
}

/// The large buttons of the card: all beside each other where they fit, else in rows.
private struct PlaceCardActions: View {
    let place: AppPlace
    let details: PlaceDetails
    @Environment(SearchStore.self) private var search
    @Environment(PlaceAddons.self) private var placeAddons: PlaceAddons?
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .caption) private var width = 62.0

    var body: some View {
        ViewThatFits(in: .horizontal) {
            EqualRow(spacing: 8, minWidth: width) { actions }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: width * 1.25), spacing: 8)], spacing: 8) { actions }
        }
    }

    private var actions: some View {
        Group {
            CardAction("Directions", symbol: "arrow.triangle.turn.up.right.diamond.fill", prominent: true) {
                if let hp = place.historyPlace, place.kind != .pin { search.history.record(place: hp) }
                search.plan(to: place)
            }
            if place.kind == .stop { CardAction("Departures", symbol: "clock.fill") { search.openDepartures(place) } }
            if place.kind == .stop { StationCardAction(stationID: place.kanteID ?? place.id, name: place.name, platform: place.info?["platform"] ?? "", coordinate: place.coordinate) }
            CardAction("Start here", symbol: "location.fill") { search.startHere(place) }
            SavePlaceMenu(place: place)
            ForEach(placeAddons?.actions(for: place) ?? []) { CardAction($0.title, symbol: $0.symbol, action: $0.run) }
            if let tel = ContactText.telURL(details.phone) { CardAction("Call", symbol: "phone.fill") { openURL(tel) } }
            if let web = ContactText.webURL(details.website) { CardAction("Website", symbol: "safari.fill") { openURL(web) } }
        }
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
                Menu { choices(saved) } label: { label(saved?.role) } primaryAction: { search.toggleStar(place) }
            } else {
                Menu { choices(saved) } label: { label(saved?.role) } // (Home and Work are changed in the menu: a tap opens it)
            }
        }
        .buttonStyle(PressFade())
        .sensoryFeedback(.selection, trigger: saved?.role)
        .accessibilityHint(saved == nil ? Text("Hold for Home and Work") : Text(verbatim: ""))
    }

    @ViewBuilder private func choices(_ saved: SavedPlace?) -> some View {
        switch saved?.role {
        case nil: Button("Save", systemImage: "star") { search.toggleStar(place) }
        case .fav: Button("Remove from saved places", systemImage: "star.slash", role: .destructive) { search.toggleStar(place) }
        case .home, .work: if let saved { Button("Remove", systemImage: "trash", role: .destructive) { search.removeSaved(saved) } }
        }
        if saved?.role != .home { Button("Set as Home", systemImage: "house") { search.setRole(.home, place) } }
        if saved?.role != .work { Button("Set as Work", systemImage: "briefcase") { search.setRole(.work, place) } }
    }

    @ViewBuilder private func label(_ role: SavedRole?) -> some View {
        switch role {
        case .home: CardActionLabel("Home", symbol: "house.fill")
        case .work: CardActionLabel("Work", symbol: "briefcase.fill")
        case .fav: CardActionLabel("Saved", symbol: "star.fill")
        case nil: CardActionLabel("Save", symbol: "star")
        }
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
                    .overlay { image.resizable().aspectRatio(contentMode: isLogo ? .fit : .fill).padding(isLogo ? 24 : 0) }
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

/// Address, hours, phone, website, access, and the place in Apple Maps.
private struct PlaceCardInfo: View {
    let place: AppPlace
    let details: PlaceDetails
    @State private var showsHours = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let address {
                row("Address", symbol: "mappin.and.ellipse") { Text(verbatim: address) }
                    .contextMenu { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = address } }
            }
            hours
            if let tel = ContactText.telURL(details.phone) {
                row("Phone", symbol: "phone.fill") { Link(details.phone, destination: tel) }
                    .contextMenu { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = details.phone } }
            }
            if let web = ContactText.webURL(details.website) {
                row("Website", symbol: "globe") { Link(Self.host(web), destination: web) }
                    .contextMenu {
                        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.url = web }
                        ShareLink(item: web)
                    }
            }
            if !details.wheelchair.isEmpty { row("Access", symbol: "figure.roll") { Text(verbatim: SearchWords.string(details.wheelchair)) } }
            if place.kind == .pin { row("Coordinates", symbol: "scope") { Text(verbatim: coordinates).monospacedDigit().textSelection(.enabled) } }
            Button { PlaceLinks.openInMaps(place) } label: { rowLabel(symbol: "map.fill", divider: false) { Text("Open in Apple Maps").foregroundStyle(Palette.accentInk) } }
                .buttonStyle(.row)
        }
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
                .padding(.leading, 38)
                .padding(.bottom, 12)
            } label: {
                // (whether it is open now stands under the name already)
                rowLabel(symbol: "clock.fill", divider: false) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Opening hours").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: today ?? SearchWords.line(details.open?.text ?? "")).foregroundStyle(.primary).monospacedDigit()
                    }
                    .padding(.vertical, 7)
                }
            }
            .tint(.secondary)
            .overlay(alignment: .bottom) { Divider().padding(.leading, 38) }
        } else if !details.hoursText.isEmpty {
            row("Opening hours", symbol: "clock.fill") { Text(verbatim: details.hoursText) }
        }
    }

    /// Today's times: "08:00–18:30", "Closed".
    private var today: String? {
        let i = OpeningHours.todayLine(details.weekLines)
        guard details.weekLines.indices.contains(i) else { return nil }
        return details.weekLines[i].split(separator: ": ", maxSplits: 1).last.map { $0.components(separatedBy: ", ").map(SearchWords.string).joined(separator: ", ") }
    }

    /// Where it is, unless the line under the name says just that.
    private var address: String? {
        let a = place.info?[PlaceInfo.address].flatMap { $0.isEmpty ? nil : $0 } ?? details.address
        return a.isEmpty || place.subtitle.map(HistoryRules.stableSubtitle) == a || place.category == a ? nil : a
    }

    private func row(_ label: LocalizedStringKey, symbol: String, @ViewBuilder _ content: () -> some View) -> some View {
        rowLabel(symbol: symbol) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                content()
            }
            .padding(.vertical, 7)
        }
        .accessibilityElement(children: .combine)
    }

    private func rowLabel(symbol: String, divider: Bool = true, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.body).foregroundStyle(.secondary).frame(width: 24).accessibilityHidden(true)
            content().tint(Palette.accentInk).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .font(.body)
        .frame(minHeight: 50)
        .overlay(alignment: .bottom) { if divider { Divider().padding(.leading, 38) } }
    }
}

/// "Monday 08:00–18:30": the day before its times, below each other when the text is large.
private struct HoursLine: View {
    let line: String
    let isToday: Bool

    var body: some View {
        let parts = line.split(separator: ": ", maxSplits: 1).map(String.init)
        let day = Text(verbatim: SearchWords.string(parts[0]))
        let times = Text(verbatim: parts.count > 1 ? parts[1].components(separatedBy: ", ").map(SearchWords.string).joined(separator: ", ") : "").monospacedDigit()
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
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .background(.fill.tertiary, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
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

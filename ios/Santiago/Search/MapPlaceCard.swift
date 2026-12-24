import SwiftUI
import Translation

/// The card of a place the add-on "Places on the map" shows (`openPlace` in src/app/map-places.ts): a toilet, a fountain, a bench.
struct MapPlaceCard: View {
    let place: AppPlace
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(PlaceAddons.self) private var placeAddons: PlaceAddons?
    @State private var showsHours = false
    /// What a city or a mapper wrote of it in another language.
    @State private var foreign: String?
    @State private var isTranslating = false
    private let details: PlaceDetails

    init(place: AppPlace) {
        self.place = place
        details = PlaceDetails.from(info: place.info ?? [:])
    }

    var body: some View {
        MapCardScroll(most: min(app.screen.size.height * 0.52, 420)) {
            VStack(alignment: .leading, spacing: 0) {
                head
                if !details.facts.isEmpty {
                    WrapLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(details.facts, id: \.self) { fact in
                            Text(verbatim: SearchWords.facts([fact])).type(12, 600).padding(.horizontal, 9).padding(.vertical, 3)
                                .background(Palette.rowBg, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .padding(.top, 10)
                }
                rows.padding(.top, 8)
                Button("Directions") { search.directions(to: place) }.buttonStyle(CardButton(isMain: true))
                ForEach(placeAddons?.actions(for: place) ?? []) { a in Button(a.title, action: a.run).buttonStyle(CardButton(isMain: false)) }
                if !details.source.isEmpty { Text("Source: \(details.source)").type(11).foregroundStyle(Palette.barSecondary).padding(.top, 8) }
            }
        }
        .mapCardLook()
        .task(id: AppText.language.code) {
            let found = await PlaceNotes.foreign([details.fee, details.about])
            if !Task.isCancelled { foreign = found }
        }
    }

    private var head: some View {
        HStack(spacing: 10) {
            SearchIconView(icon: SearchResult(place: place).icon, size: 30, glyph: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: place.name).type(15, 600)
                if let c = place.category.map({ SearchWords.line($0) }), c != place.name { Text(verbatim: c).type(13).foregroundStyle(Palette.barSecondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .contentShape(Rectangle())
        .contextMenu { PlaceActions(place: place) }
    }

    // MARK: Its rows

    private var rows: some View {
        VStack(spacing: 0) {
            if let address = place.info?[PlaceInfo.address], !address.isEmpty { row("Address") { Text(verbatim: address) }.copied(address) }
            hours
            fact("Fee", PlaceNotes.shown(details.fee))
            fact("Floor", details.floor)
            fact("About", PlaceNotes.shown(details.about))
            if let foreign {
                // (iOS translates it when asked, as for an event)
                Button { isTranslating = true } label: { line { Text("Translate").foregroundStyle(Palette.accentInk) } }
                    .buttonStyle(PressFade())
                    .translationPresentation(isPresented: $isTranslating, text: foreign)
            }
            fact("Run by", details.runBy)
            if let tel = ContactText.telURL(details.phone) {
                Link(destination: tel) { row("Phone") { Text(verbatim: details.phone).foregroundStyle(Palette.accentInk) } }.copied(details.phone)
            }
            if let web = ContactText.webURL(details.website) {
                Link(destination: web) { row("Website") { Text(verbatim: ContactText.host(web)).foregroundStyle(Palette.accentInk) } }.copied(web.absoluteString)
            }
        }
        .buttonStyle(PressFadeLook())
    }

    @ViewBuilder private var hours: some View {
        if place.info?[PlaceInfo.openingHours] == "24/7" { row("Open") { Text("Day and night") } } else if !details.weekLines.isEmpty {
            Button { showsHours.toggle() } label: {
                row("Opening hours") {
                    let said = details.open.map { Text(verbatim: SearchWords.line($0.text)) } ?? Text(verbatim: "")
                    Text("\(said)\(HoursLines.mark(isOpen: showsHours, Palette.barSecondary))")
                    if showsHours { HoursLines(lines: details.weekLines, ink: Palette.barText).foregroundStyle(Palette.barSecondary).padding(.top, 6) }
                }
            }
            .buttonStyle(PressFade())
        } else { fact("Opening hours", details.hoursText) }
    }

    @ViewBuilder private func fact(_ label: LocalizedStringKey, _ value: String) -> some View {
        if !value.isEmpty { row(label) { PartsText(value) } }
    }

    private func row(_ label: LocalizedStringKey, @ViewBuilder _ content: () -> some View) -> some View {
        line {
            Text(label).type(11, line: 14.85, tracking: 0.33).textCase(.uppercase).foregroundStyle(Palette.barSecondary)
            content()
        }
        .accessibilityElement(children: .combine)
    }

    private func line(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .type(13, line: 17.55)
            .multilineTextAlignment(.leading)
            .padding(.top, 7)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Palette.hair.frame(height: 1) }
            .contentShape(Rectangle())
    }

    /// (`.pl-go`; `.ski-alt` and `.mtb-alt` for those of the add-ons)
    private struct CardButton: PrimitiveButtonStyle {
        let isMain: Bool
        func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look(isMain: isMain)) }

        private struct Look: ButtonStyle {
            let isMain: Bool
            func makeBody(configuration: Configuration) -> some View {
                configuration.label.type(15, 600).frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(isMain ? .white : Palette.barText)
                    .background(isMain ? Palette.userBlue : configuration.isPressed ? Palette.pressed : Palette.rowBg, in: RoundedRectangle(cornerRadius: 12))
                    .overlay { if isMain, configuration.isPressed { RoundedRectangle(cornerRadius: 12).fill(.black.opacity(0.18)) } }
                    .padding(.top, 10)
            }
        }
    }
}

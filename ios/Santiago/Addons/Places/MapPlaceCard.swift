import SwiftUI

/// The card of one of the places on the map, on the map (src/app/map-places.ts `openPlace`). Its name leads to the place's card in the sheet,
/// where it can be saved and shared.
struct MapPlaceCard: View {
    let place: MapPlace
    @Environment(AppModel.self) private var app
    @Environment(PlacesStore.self) private var places
    @Environment(PlaceAddons.self) private var addons
    @Environment(SearchStore.self) private var search

    var body: some View {
        let full = place.appPlace(sources: places.sources), about = PlaceDetails.from(info: full.info ?? [:])
        let kind = SearchWords.string(place.category.label), icon = (WebIcon.Glyph.named[place.category.glyph] ?? WebIcon.Bar.pin).on(place.group.color)
        VStack(alignment: .leading, spacing: 0) {
            Button { app.open(.place(full)) } label: { BubbleHead(icon: icon, name: Text(verbatim: full.name), line: place.row.name == nil ? nil : Text(verbatim: kind)) }
                .buttonStyle(PressFade())
                .accessibilityHint("Shows the whole card")
            if !about.facts.isEmpty { tags(about.facts) }
            rows(full, about).padding(.top, 8)
            Button("Directions") { search.directions(to: full) }.buttonStyle(.bubble())
            ForEach(addons.actions(for: full)) { a in Button(a.title, action: a.run).buttonStyle(.bubble(isMain: false)) }
            if !about.source.isEmpty { Text("Source: \(about.source)").type(11).foregroundStyle(Palette.barSecondary).padding(.top, 8) }
        }
    }

    private func tags(_ facts: [String]) -> some View {
        FlowRows(spacing: 6) {
            ForEach(facts, id: \.self) { f in
                Text(verbatim: SearchWords.facts([f])).type(12, 600).foregroundStyle(Palette.barText).padding(.horizontal, 9).padding(.vertical, 3)
                    .background(Palette.rowBg, in: RoundedRectangle(cornerRadius: 10, style: .circular))
            }
        }
        .padding(.top, 10)
    }

    private func rows(_ place: AppPlace, _ about: PlaceDetails) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            fact("Address", place.info?[PlaceInfo.address] ?? "")
            if !about.weekLines.isEmpty { MapPlaceHours(now: about.open?.text ?? "", lines: about.weekLines) } else if self.place.row.details?.h == "24/7" {
                fact("Open", String(localized: "Day and night"))
            } else { fact("Opening hours", about.hoursText) }
            fact("Fee", PlaceNotes.shown(about.fee))
            fact("Floor", about.floor)
            fact("About", PlaceNotes.shown(about.about))
            fact("Run by", about.runBy)
            if let url = ContactText.telURL(about.phone) { MapPlaceRow("Phone") { link(about.phone, url) } }
            if let url = ContactText.webURL(about.website) { MapPlaceRow("Website") { link(ContactText.host(url), url) } }
        }
    }

    @ViewBuilder private func fact(_ label: LocalizedStringKey, _ value: String) -> some View {
        if !value.isEmpty { MapPlaceRow(label) { PartsText(value) } }
    }

    /// (the whole row is the link)
    private func link(_ words: String, _ url: URL) -> some View {
        Link(destination: url) { Text(verbatim: words).foregroundStyle(Palette.accentInk).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle().inset(by: -6)) }
    }
}

/// A row of it (`.pl-rows li`).
private struct MapPlaceRow<Content: View>: View {
    let label: LocalizedStringKey, content: Content

    init(_ label: LocalizedStringKey, @ViewBuilder content: () -> Content) { (self.label, self.content) = (label, content()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).textCase(.uppercase).type(11, line: 14.85, tracking: 0.33).foregroundStyle(Palette.barSecondary)
            content.type(13, line: 17.55).foregroundStyle(Palette.barText).multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .overlay(alignment: .top) { Palette.hair.frame(height: 1) }
        .accessibilityElement(children: .combine)
    }
}

/// The opening hours (`.pl-hours`): whether it is open now, the week under it once it is tapped.
private struct MapPlaceHours: View {
    /// "Closes 18:30"
    let now: String
    let lines: [String]
    @State private var isOpen = false

    var body: some View {
        let today = OpeningHours.todayLine(lines)
        VStack(alignment: .leading, spacing: 0) {
            Button { isOpen.toggle() } label: {
                MapPlaceRow("Opening hours") {
                    Text("\(Text(verbatim: SearchWords.line(now))) \(Text(verbatim: isOpen ? "▴" : "▾").foregroundStyle(Palette.barSecondary))")
                }
            }
            .buttonStyle(PressFade())
            .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
            if isOpen {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                    let words = SearchWords.hours(line)
                    Text(verbatim: "\(words.day): \(words.times)").type(13, i == today ? 600 : 400, line: 17.55).foregroundStyle(i == today ? Palette.barText : Palette.barSecondary).padding(.vertical, 1)
                }
                .padding(.bottom, 6)
            }
        }
    }
}

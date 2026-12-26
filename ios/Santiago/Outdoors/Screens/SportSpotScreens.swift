import SwiftUI

/// The card of a lift, on the map: what it is, whether it is open and the wait, and the ways there and from its top
/// (src/extensions/sport-area.ts `showCard`).
struct SportLiftCard: View {
    let sport: Sport
    let areaID: String
    let index: Int
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @Environment(SearchStore.self) private var search

    var body: some View {
        let store = outdoors.store(sport)
        if let area = store.loaded[areaID], area.lifts.indices.contains(index) {
            let lift = area.lifts[index], kind = sport.liftName(lift.kind)
            SportCard(name: lift.name ?? kind, line: store.kindLine(lift.name == nil ? nil : kind, in: areaID), area: { app.openArea(sport, areaID) }) {
                if store.lifts?.isOn == true { state(store, area).padding(.top, 6) }
                if lift.unconfirmed { Text("Bikes: check with the operator").type(15).foregroundStyle(Palette.barText).padding(.top, 6) }
                if let end = store.lift(index, in: areaID) { store.wayThere(end, sport == .ski ? "Ski to this lift" : "Ride to this lift", app, search) }
                Button("Start at its top") { app.startWay(store, at: SportText.liftTop(lift, sport), lift.top) }.buttonStyle(.mapCardWide(isMain: false))
            }
        }
    }

    /// "Open · about 6 min wait (estimate)", and where that is from.
    private func state(_ store: SportStore, _ area: SportArea) -> some View {
        let line = store.lifts?.answered.contains(area.id) == true ? store.lifts?.line(area, index) : (LiftStates.checking, nil)
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: line?.text ?? "").type(15).foregroundStyle(Palette.barText)
            if let source = line?.source { Text(verbatim: source).type(12).foregroundStyle(Palette.barSecondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .task { await store.lifts?.status(of: area) }
    }
}

/// The card of a restaurant or bike shop of an area, on the map.
struct SportPlaceCard: View {
    let sport: Sport
    let areaID: String
    let index: Int
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @Environment(SearchStore.self) private var search

    var body: some View {
        let store = outdoors.store(sport)
        if let area = store.loaded[areaID], area.places.indices.contains(index) {
            let place = area.places[index]
            SportCard(name: place.name, line: store.kindLine(sport.placeName(place.kind), in: areaID), area: { app.openArea(sport, areaID) }) {
                if let end = store.place(index, in: areaID) { store.wayThere(end, sport == .ski ? "Ski here" : "Ride here", app, search) }
                Button("Start here") { app.startWay(store, at: place.name, place.point) }.buttonStyle(.mapCardWide(isMain: false))
            }
        }
    }
}

/// What both look like.
private struct SportCard<Content: View>: View {
    let name: String
    let line: Text?
    /// To the card of its area, whose name the line has. (The web has no such card, so nothing shows it.)
    let area: () -> Void
    @ViewBuilder let content: Content
    @Environment(AppModel.self) private var app

    var body: some View {
        FittedScroll(most: min(app.screen.size.height * 0.52, 420)) {
            VStack(alignment: .leading, spacing: 0) {
                Button(action: area) { MapCardHead(name: Text(verbatim: name), line: line) {}.contentShape(Rectangle()) }.buttonStyle(PressFade())
                content
            }
        }
        .mapCardLook()
    }
}

extension SportStore {
    /// "Gondola · Zermatt"
    func kindLine(_ kind: String?, in area: String) -> Text? {
        let parts = [kind, areas.first { $0.id == area }?.shortName].compactMap(\.self)
        return parts.isEmpty ? nil : Text(line: parts.joined(separator: " · "))
    }

    /// A lift's foot, and a place, as where a way goes to; nil while the area is on its way.
    func lift(_ i: Int, in area: String) -> End? {
        guard let a = loaded[area], a.lifts.indices.contains(i) else { return nil }
        return End(title: a.lifts[i].name ?? sport.liftName(a.lifts[i].kind), point: a.lifts[i].bottom, area: area)
    }
    func place(_ i: Int, in area: String) -> End? {
        guard let a = loaded[area], a.places.indices.contains(i) else { return nil }
        return End(title: a.places[i].name, point: a.places[i].point, area: area)
    }

    /// The button for the way there. Where no way can start from where you are, "Go there" plans a journey instead.
    @ViewBuilder
    func wayThere(_ end: End, _ title: LocalizedStringKey, _ app: AppModel, _ search: SearchStore) -> some View {
        if canStart(for: end, tripStart: app.from.map { SportPoint($0.coordinate) }) {
            Button(title) { app.openWay(self, to: end) }.buttonStyle(.mapCardWide())
        } else {
            Button("Go there") { [sport] in
                search.plan(to: AppPlace(id: "\(sport.rawValue):\(end.point.lat),\(end.point.lon)", name: end.title, coordinate: end.point.coordinate, kind: .pin))
            }
            .buttonStyle(.mapCardWide())
        }
    }
}

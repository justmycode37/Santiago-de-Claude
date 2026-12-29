import SwiftUI

/// A lift that was tapped: what it is, whether it is open and the wait, and the ways there and from its top.
struct SportLiftScreen: View {
    let sport: Sport
    let areaID: String
    let index: Int
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @Environment(SearchStore.self) private var search

    var body: some View {
        let store = outdoors.store(sport),
            lift = store.loaded[areaID].flatMap { $0.lifts.indices.contains(index) ? $0.lifts[index] : nil }
        let kind = lift.map { sport.liftName($0.kind) }
        OutdoorCard(
            title: Text(verbatim: lift?.name ?? kind ?? ""),
            subtitle: store.kindLine(lift?.name == nil ? nil : kind, in: areaID),
            main: store.lift(index, in: areaID).map { store.wayThere(
                $0,
                sport == .ski ? "Ski to this lift" : "Ride to this lift",
                app,
                search
            ) },
            onClose: { app.close(.lift(sport, areaID, index)) }
        ) {
            SportAreaLoader(store: store, id: areaID) { area in
                if let lift {
                    if store.lifts?.isOn == true { state(store, area) }
                    if lift
                        .unconfirmed
                    {
                        Label("Bikes: check with the operator", systemImage: "questionmark.circle").font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Button("Start at its top") { app.startWay(store, at: SportText.liftTop(lift, sport), lift.top) }
                        .buttonStyle(.chip())
                    SportAreaLink(sport: sport, area: area)
                }
            }
        }
    }

    /// "Open · about 6 min wait (estimate)", and where that is from.
    private func state(_ store: SportStore, _ area: SportArea) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if store.lifts?.answered.contains(area.id) != true {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(verbatim: LiftStates.checking) }
                    .foregroundStyle(.secondary)
            } else if let line = store.lifts?.line(area, index) {
                Text(verbatim: line.text)
                if let source = line.source { Text(verbatim: source).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
        .task { await store.lifts?.status(of: area) }
    }
}

/// A restaurant or bike shop of an area that was tapped.
struct SportPlaceScreen: View {
    let sport: Sport
    let areaID: String
    let index: Int
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @Environment(SearchStore.self) private var search

    var body: some View {
        let store = outdoors.store(sport),
            place = store.loaded[areaID].flatMap { $0.places.indices.contains(index) ? $0.places[index] : nil }
        OutdoorCard(
            title: Text(verbatim: place?.name ?? ""),
            subtitle: store.kindLine(place.map { sport.placeName($0.kind) }, in: areaID),
            main: store.place(index, in: areaID).map { store.wayThere(
                $0,
                sport == .ski ? "Ski here" : "Ride here",
                app,
                search
            ) },
            onClose: { app.close(.place(sport, areaID, index)) }
        ) {
            SportAreaLoader(store: store, id: areaID) { area in
                if let place {
                    Button("Start here") { app.startWay(store, at: place.name, place.point) }.buttonStyle(.chip())
                    SportAreaLink(sport: sport, area: area)
                    OutdoorAttribution(text: "© OpenStreetMap contributors")
                }
            }
        }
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

    /// The way there. Where no way can start from where you are, "Go there" plans a journey instead.
    func wayThere(_ end: End, _ title: LocalizedStringKey, _ app: AppModel, _ search: SearchStore) -> OutdoorMain {
        if canStart(for: end, tripStart: app.from.map { SportPoint($0.coordinate) }) {
            return OutdoorMain(title) { app.openWay(
                self,
                to: end
            ) }
        }
        return OutdoorMain("Go there") { [sport] in
            search.plan(to: AppPlace(
                id: "\(sport.rawValue):\(end.point.lat),\(end.point.lon)",
                name: end.title,
                coordinate: end.point.coordinate,
                kind: .pin,
                symbol: sport.symbol
            ))
        }
    }
}

/// The area it is in, a tap away.
private struct SportAreaLink: View {
    let sport: Sport
    let area: SportArea
    @Environment(AppModel.self) private var app

    var body: some View {
        // (opened from the area's card, that is one step back)
        if !app.path.contains(.outdoor(.area(sport, area.id))) {
            Button { app.open(.outdoor(.area(sport, area.id))) } label: {
                OutdoorRow(title: area.shortName, detail: sport.areaTitle) {
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.row)
        }
    }
}

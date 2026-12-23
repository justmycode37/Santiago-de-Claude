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
        let store = outdoors.store(sport), lift = store.loaded[areaID].flatMap { $0.lifts.indices.contains(index) ? $0.lifts[index] : nil }
        let kind = lift.map { sport.liftName($0.kind) }
        let end = lift.map { SportStore.End(title: $0.name ?? sport.liftName($0.kind), point: $0.bottom, area: areaID) }
        OutdoorCard(title: Text(verbatim: lift?.name ?? kind ?? ""), subtitle: store.kindLine(lift?.name == nil ? nil : kind, in: areaID),
                    main: end.map { wayThere(store, $0, sport == .ski ? "Ski to this lift" : "Ride to this lift", app, search) },
                    onClose: { app.close(.lift(sport, areaID, index)) }) {
            SportAreaLoader(store: store, id: areaID) { area in
                if let lift {
                    if store.lifts?.isOn == true { state(store, area) }
                    if lift.unconfirmed { Label("Bikes: check with the operator", systemImage: "questionmark.circle").font(.subheadline).foregroundStyle(.secondary) }
                    Button("Start at its top") { app.startWay(store, at: SportText.liftTop(lift, sport), lift.top) }.buttonStyle(.chip())
                    SportAreaLink(sport: sport, area: area)
                }
            }
        }
    }

    /// "Open · about 6 min wait (estimate)", and where that is from.
    private func state(_ store: SportStore, _ area: SportArea) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if store.lifts?.answered.contains(area.id) != true {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(verbatim: LiftStates.checking) }.foregroundStyle(.secondary)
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
        let store = outdoors.store(sport), place = store.loaded[areaID].flatMap { $0.places.indices.contains(index) ? $0.places[index] : nil }
        OutdoorCard(title: Text(verbatim: place?.name ?? ""), subtitle: store.kindLine(place.map { sport.placeName($0.kind) }, in: areaID),
                    main: place.map { wayThere(store, .init(title: $0.name, point: $0.point, area: areaID), sport == .ski ? "Ski here" : "Ride here", app, search) },
                    onClose: { app.close(.place(sport, areaID, index)) }) {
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
        return parts.isEmpty ? nil : Text(verbatim: parts.joined(separator: " · "))
    }
}

/// The way there. Where no way can start from where you are, "Go there" plans a journey instead.
private func wayThere(_ store: SportStore, _ end: SportStore.End, _ title: LocalizedStringKey, _ app: AppModel, _ search: SearchStore) -> OutdoorMain {
    if store.canStart(for: end, tripStart: app.from.map { SportPoint($0.coordinate) }) { return OutdoorMain(title) { app.openWay(store, to: end) } }
    return OutdoorMain("Go there") {
        search.plan(to: AppPlace(id: "\(store.sport.rawValue):\(end.point.lat),\(end.point.lon)", name: end.title, coordinate: end.point.coordinate, kind: .pin,
                                 symbol: store.sport.symbol))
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

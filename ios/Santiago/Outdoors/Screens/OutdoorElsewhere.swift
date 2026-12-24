import SwiftUI

// What the outdoor add-ons put on the app's other screens: a place's card, what is said over everything.

/// "Ski route" / "Bike route" on the card of a place in an area; for a spot pressed on the slopes a start and an end there. Nothing elsewhere,
/// or while the add-on is off.
final class SportPlaceActions: PlaceAddon {
    private unowned let app: AppModel
    private let store: SportStore

    init(app: AppModel, store: SportStore) {
        self.app = app
        self.store = store
    }

    func actions(for place: AppPlace) -> [PlaceAction] {
        let at = SportPoint(place.coordinate), sport = store.sport, app = app, store = store
        guard store.isOn, !store.areas(at: at).isEmpty else { return [] }
        return [PlaceAction(id: "\(sport.rawValue)-route", title: sport == .ski ? "Ski route" : "Bike route", icon: sport.icon) { app.openWay(store, to: .init(title: place.name, point: at)) }]
    }

    func actions(pressedAt spot: AppPlace) -> [PlaceAction] {
        let at = SportPoint(spot.coordinate), isSki = store.sport == .ski, id = store.sport.rawValue, app = app, store = store
        guard store.isOn, let area = store.press(at, tripStart: app.from.map { SportPoint($0.coordinate) }), !area.outside else { return [] }
        return [
            PlaceAction(id: "\(id)-from", title: isSki ? "Start here" : "Ride from here", icon: .pin(.from)) { app.startWay(store, at: spot.name, at) },
            PlaceAction(id: "\(id)-here", title: isSki ? "Ski here" : "Ride here", icon: .pin(.to)) { app.openWay(store, to: .init(title: spot.name, point: at, area: area.area)) },
        ]
    }
}

extension View {
    /// What the outdoor add-ons say and open over the sheet: a hike that could not be kept, "Zermatt: runs and lifts are on the
    /// map.", the piste map.
    func outdoorNotices() -> some View { modifier(OutdoorNotices()) }
}

private struct OutdoorNotices: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons

    func body(content: Content) -> some View {
        let hikes = outdoors.hikes
        content
            #if DEBUG
            .onAppear { (OutdoorScenes.outdoors, OutdoorScenes.addons) = (outdoors, addons) }
            #endif
            .onChange(of: hikes.message) { _, text in
                guard let text else { return }
                hikes.message = nil
                search.flash(text)
            }
            .onChange(of: addons.isEnabled(.hiking), initial: true) { _, on in search.offersHikes = on }
            .onChange(of: addons.isEnabled(.ski), initial: true) { _, on in
                search.openSkiDay = on ? { [outdoors, app] from in
                    outdoors.skiDay.open(from: from.map { SportTripPlace($0) })
                    app.open(.outdoor(.skiDay(nil)))
                } : nil
            }
            .onChange(of: outdoors.ski.welcome) { _, _ in welcome(outdoors.ski) }
            .onChange(of: outdoors.bike.welcome) { _, _ in welcome(outdoors.bike) }
            .onChange(of: outdoors.ski.picked) { _, start in picked(outdoors.ski, start) }
            .onChange(of: outdoors.bike.picked) { _, start in picked(outdoors.bike, start) }
    }

    private func welcome(_ store: SportStore) {
        guard let text = store.welcome else { return }
        store.welcome = nil
        search.flash(text, .hint)
    }

    private func picked(_ store: SportStore, _ start: SportStart?) { if let start { search.flash(store.sport.startPicked(start.title), .done) } }
}

import SwiftUI

// What the outdoor add-ons put on the app's other screens: a place's card, what is said over everything.

/// "Ski route" / "Bike route" on the card of a place in an area; on the slopes themselves also a start there. Nothing elsewhere, or
/// while the add-on is off.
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
        let name = place.name == SearchStore.pinName ? String(localized: "Dropped pin") : place.name
        func go(_ area: String?) {
            app.openWay(store, to: .init(title: name, point: at, area: area))
        }
        if place.kind == .pin, let spot = store.press(at, tripStart: app.from.map { SportPoint($0.coordinate) }),
           !spot.outside
        {
            return [
                PlaceAction(
                    id: "\(sport.rawValue)-here",
                    title: sport == .ski ? "Ski here" : "Ride here",
                    symbol: sport.symbol
                ) { go(spot.area) },
                PlaceAction(
                    id: "\(sport.rawValue)-from",
                    title: sport == .ski ? "Ski from here" : "Ride from here",
                    symbol: "flag"
                ) { app.startWay(store, at: name, at) },
            ]
        }
        return [PlaceAction(
            id: "\(sport.rawValue)-route",
            title: sport == .ski ? "Ski route" : "Bike route",
            symbol: sport.symbol
        ) { go(nil) }]
    }
}

extension View {
    /// What the outdoor add-ons say and open over the sheet: a hike that could not be kept, "Zermatt: runs and lifts are on the
    /// map.", the piste map.
    func outdoorNotices() -> some View {
        modifier(OutdoorNotices())
    }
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
            .alert(
                Text(verbatim: hikes.message ?? ""),
                isPresented: Binding { hikes.message != nil } set: { if !$0 { hikes.message = nil } }
            ) { Button("OK") {} }
            .haptic(.warning, trigger: hikes.message, always: true) { $1 != nil }
            .onChange(of: addons.isEnabled(.hiking), initial: true) { _, on in search.offersHikes = on }
            .onChange(of: addons.isEnabled(.ski), initial: true) { _, on in search.offersSkiDay = on }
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

    private func picked(_ store: SportStore, _ start: SportStart?) {
        if let start
        { search.flash(
            store.sport.startPicked(start.title),
            .done
        ) }
    }
}

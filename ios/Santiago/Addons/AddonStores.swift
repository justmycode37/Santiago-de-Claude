import MapKit
import SwiftUI

/// Puts the add-on stores into the environment, feeds the walking-pace measuring and keeps what they draw on the map in step with the camera, the settings
/// and which add-ons are on. One line in SantiagoApp: `.addonStores(app)`.
struct AddonStores: ViewModifier {
    let app: AppModel
    @State private var addons = Addons()
    @State private var events = EventsStore()
    @State private var places = PlacesStore()
    @State private var fares = FareStore()
    @State private var pace = WalkPace()

    func body(content: Content) -> some View {
        content
            .environment(addons)
            .environment(events)
            .environment(places)
            .environment(fares)
            .environment(pace)
            .background {
                AddonObservers(app: app, addons: addons, events: events, places: places, fares: fares, pace: pace)
            }
    }
}

/// Isolated observer view so 1 Hz GPS fixes and map settles do not re-evaluate `RootView`.
private struct AddonObservers: View {
    let app: AppModel
    let addons: Addons
    let events: EventsStore
    let places: PlacesStore
    let fares: FareStore
    let pace: WalkPace
    @Environment(\.scenePhase) private var scenePhase

    /// What the map's icons depend on; a change restarts the loading.
    private struct MapState: Equatable {
        var region: RegionKey?
        var hidden: [String]
        var tags: [String]
        var newcomer: Bool
        var placesOn: Bool
        var eventsOn: Bool
        var topic: EventTopic?
        /// The listings are there (they are read beside the main thread).
        var events: Int
        var clock: Int
    }

    /// The whole screen, also under the sheet; of a tilted map, which shows as far as the horizon, what lies round the middle.
    private var view: MKCoordinateRegion? {
        guard let r = app.map.region, let seen = app.map.visibleBounds else { return nil }
        let near = GeoBox(center: r.center, latitudeDelta: r.span.latitudeDelta, longitudeDelta: r.span.longitudeDelta, margin: 1)
        let box = GeoBox(west: max(seen.west, near.west), south: max(seen.south, near.south), east: min(seen.east, near.east), north: min(seen.north, near.north))
        return MKCoordinateRegion(center: box.center, span: MKCoordinateSpan(latitudeDelta: box.north - box.south, longitudeDelta: box.east - box.west))
    }

    /// The search's "Language courses" are open: the map shows those.
    private var topic: EventTopic? { app.path.contains(.languageCourses) && !app.path.contains(.journeys) ? .language : nil }

    /// Shown while the ••• menu has them on, and not over a trip; the courses the search asked for always.
    private var overlays: Bool { app.overlaysOn && !app.showsJourney }
    private var placesOn: Bool { overlays && addons.isEnabled(.places) }
    private var eventsOn: Bool { (overlays || topic != nil) && addons.isEnabled(.events) }

    private var mapState: MapState {
        let s = app.settings.settings
        return MapState(region: view.map { RegionKey($0) }, hidden: s.mapHidden, tags: s.eventTags, newcomer: s.newcomer,
                        placesOn: placesOn, eventsOn: eventsOn,
                        topic: topic, events: events.all.count, clock: app.clockEra)
    }

    private var wantsEventsLoaded: Bool {
        PerfFlags.useOld ? addons.isEnabled(.events) : eventsOn
    }

    var body: some View {
        Color.clear
            .onChange(of: mapState) { _, _ in refreshMap() }
            // "Adjust to how I walk": the location fixes measure the pace while the app is open
            .onChange(of: app.location.location) { _, fix in
                if let fix, app.settings.settings.autoSpeed { pace.feed(fix) }
            }
            .onChange(of: app.settings.settings) { old, new in pace.settingsChanged(from: old, to: new) }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { pace.pause() }
            }
            .task(id: wantsEventsLoaded) { if wantsEventsLoaded { await events.load() } }
            .task {
                #if DEBUG
                DebugScene.stores = (fares, pace)
                #endif
                fares.keeping = { [addons, app] in addons.isEnabled(.fares) && app.settings.settings.fareTracking }
                refreshMap()
                // the check made at every start: does the usual pace fit another stop of the speed slider?
                pace.dropStaleNotice(on: app.settings.settings.autoSpeed, current: app.settings.settings.walkKmh)
                if app.settings.settings.autoSpeed, let kmh = pace.check(current: app.settings.settings.walkKmh) {
                    app.settings.settings.walkKmh = kmh
                }
            }
    }

    private func refreshMap() {
        let s = app.settings.settings
        places.update(region: view, zoom: app.map.zoom, hidden: s.mapHidden, enabled: placesOn)
        // (the listings are read beside the main thread first: `mapState` changes when they are there)
        events.update(region: view, zoom: app.map.zoom, settings: s, enabled: eventsOn && !events.all.isEmpty,
                      topic: topic)
    }
}

extension View {
    /// The add-on stores, and the map layers' loading (see `AddonStores`).
    func addonStores(_ app: AppModel) -> some View { modifier(AddonStores(app: app)) }
}

/// A map region as a value to compare (MKCoordinateRegion is not Equatable); rounded so a hairline move does not count.
nonisolated struct RegionKey: Equatable {
    var lat: Int, lon: Int, dLat: Int, dLon: Int

    init(_ r: MKCoordinateRegion) {
        func q(_ v: Double) -> Int { Int((v * 100_000).rounded()) }
        lat = q(r.center.latitude); lon = q(r.center.longitude); dLat = q(r.span.latitudeDelta); dLon = q(r.span.longitudeDelta)
    }
}

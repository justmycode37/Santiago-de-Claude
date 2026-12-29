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
    @Environment(\.scenePhase) private var scenePhase

    /// What the map's icons depend on; a change restarts the loading.
    private struct MapState: Equatable {
        var region: RegionKey?
        var hidden: [String]
        var tags: [String]
        var newcomer: Bool
        var placesOn: Bool
        var publicPlaceMap: Bool
        var eventsOn: Bool
        var topic: EventTopic?
        /// The listings are there (they are read beside the main thread).
        var events: Int
        var clock: Int
    }

    /// The whole screen, also under the sheet; of a tilted map, which shows as far as the horizon, what lies round the middle.
    private var view: MKCoordinateRegion? {
        guard let r = app.map.region, let seen = app.map.visibleBounds else { return nil }
        let near = GeoBox(
            center: r.center,
            latitudeDelta: r.span.latitudeDelta,
            longitudeDelta: r.span.longitudeDelta,
            margin: 1
        )
        let box = GeoBox(
            west: max(seen.west, near.west),
            south: max(seen.south, near.south),
            east: min(seen.east, near.east),
            north: min(seen.north, near.north)
        )
        return MKCoordinateRegion(
            center: box.center,
            span: MKCoordinateSpan(latitudeDelta: box.north - box.south, longitudeDelta: box.east - box.west)
        )
    }

    /// The search's "Language courses" are open: the map shows those.
    private var topic: EventTopic? {
        app.mapPath.contains(.languageCourses) && !app.mapPath.contains(.journeys) ? .language : nil
    }

    /// Shown while the layers button has them on, and not over a trip; the courses the search asked for always.
    private var overlays: Bool { app.overlaysOn && !app.showsJourney }
    private var placesOn: Bool { overlays && addons.isEnabled(.places) }
    private var eventsOn: Bool { (overlays || topic != nil) && addons.isEnabled(.events) }

    private var mapState: MapState {
        let s = app.settings.settings
        return MapState(
            region: view.map { RegionKey($0) },
            hidden: s.mapHidden,
            tags: s.eventTags,
            newcomer: s.newcomer,
            placesOn: placesOn,
            publicPlaceMap: app.publicPlaceMap,
            eventsOn: eventsOn,
            topic: topic,
            events: events.all.count,
            clock: app.clockEra
        )
    }

    /// Something that is open shows them: their file is large, and Now has none. (Explore and the events' own page also ask for it themselves.)
    private var needsEvents: Bool {
        addons
            .isEnabled(.events) && (eventsOn || app.page == .explore || app.searching || app.paths.everywhere.contains {
                switch $0 { case .events, .languageCourses, .event: true; default: false }
            })
    }

    func body(content: Content) -> some View {
        content
            .environment(addons)
            .environment(events)
            .environment(places)
            .environment(fares)
            .environment(pace)
            .onChange(of: mapState) { _, _ in refreshMap() }
            // (places that could not be loaded without a network)
            .onChange(of: app.journeys.isOnline) { _, isOnline in if isOnline { refreshMap() } }
            .task { await places.lookOnDevice() }
            .task(id: loadsPlaces) { if loadsPlaces { await loadPlaces() } }
            // "Adjust to how I walk": the location fixes measure the pace while the app is open
            .onChange(of: app.settings.settings.autoSpeed && scenePhase == .active, initial: true) { _, on in
                measurePace(on)
            }
            .onChange(of: app.settings.settings) { old, new in pace.settingsChanged(from: old, to: new) }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { pace.pause() }
            }
            .task(id: needsEvents) { if needsEvents { await events.load() } }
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

    /// The whole set of places is loaded while the app is in front.
    private var loadsPlaces: Bool { scenePhase == .active && app.journeys.isOnline }
    /// After the timetable and the lines, which journeys need: not before the engine on this device has had what it asks for, or cannot be had.
    private func loadPlaces() async {
        #if DEBUG
            if DebugScene.requested != nil { return }
        #endif
        let local = app.kante.sides?.local
        // (at most so long: a slow line is not to keep them away for good)
        for _ in 0 ..< 60 {
            if (try? await Task.sleep(for: .seconds(5))) == nil { return }
            guard let local, app.engine.stand.isComing || app.engine.stand == .ready else { break }
            if app.engine.stand == .ready, await local.isSettled { break }
        }
        await places.loadSet()
        guard !Task.isCancelled else { return }
        refreshMap()
    }

    /// (not by watching `location` in `body`, which would run with every fix, measuring or not)
    private func measurePace(_ on: Bool) {
        guard on else { return app.location.stopListening("pace") }
        let since = Date() // (`listen` tells the last minutes first, which were measured already, or not meant to be)
        app.location.listen("pace") { [pace] fix in if fix.timestamp >= since { pace.feed(fix) } }
    }

    private func refreshMap() {
        let s = app.settings.settings
        places.update(
            region: view,
            zoom: app.map.zoom,
            hidden: s.mapHidden,
            enabled: placesOn,
            publicMap: app.publicPlaceMap
        )
        // (the listings are read beside the main thread first: `mapState` changes when they are there)
        events.update(region: view, zoom: app.map.zoom, settings: s, enabled: eventsOn && !events.all.isEmpty,
                      topic: topic)
    }
}

extension View {
    /// The add-on stores, and the map layers' loading (see `AddonStores`).
    func addonStores(_ app: AppModel) -> some View {
        modifier(AddonStores(app: app))
    }
}

/// A map region as a value to compare (MKCoordinateRegion is not Equatable); rounded so a hairline move does not count.
nonisolated struct RegionKey: Equatable {
    var lat: Int, lon: Int, dLat: Int, dLon: Int

    init(_ r: MKCoordinateRegion) {
        func q(_ v: Double) -> Int {
            Int((v * 100_000).rounded())
        }
        lat = q(r.center.latitude); lon = q(r.center.longitude); dLat = q(r.span.latitudeDelta); dLon = q(r.span
            .longitudeDelta)
    }
}
